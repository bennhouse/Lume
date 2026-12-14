import Foundation
import Metal
import MetalKit
import ImageIO
import CoreGraphics
import CoreText

/// Deve combaciare byte per byte con `struct U` negli shader (8 × float4 = 128 byte).
struct ShaderUniforms {
    var resTime: SIMD4<Float>
    var audio: SIMD4<Float>
    var p0: SIMD4<Float> = .zero
    var p1: SIMD4<Float> = .zero
    var extra: SIMD4<Float> = .zero
    /// x = fase della velocità, y = angolo di rotazione (per Flash: inviluppo/conteggio/forza; per Glitch: fase+scatti/inviluppo).
    var phase: SIMD4<Float> = .zero
    /// Parametri 9-12 dei generatori.
    var p2: SIMD4<Float> = .zero
    /// Parametri 13-16 dei generatori.
    var p3: SIMD4<Float> = .zero
}

struct FrameInput {
    var time: Double
    /// Durata del fotogramma in secondi: le Scie la usano per comportarsi uguale a 24, 30 o 60 fps.
    var dt: Double = 1.0 / 60.0
    var audio: AudioFeatures
    /// Velocità di riproduzione 0...1 (pausa morbida). Flash e Glitch si spengono in tempo reale e non scattano sotto metà velocità.
    var speed: Double = 1
    var realDt: Double? = nil
}

enum RendererError: LocalizedError {
    case shaderCompile(String)
    case missingFunction(String)
    var errorDescription: String? {
        switch self {
        case .shaderCompile(let m): return "Errore di compilazione degli shader:\n\(m)"
        case .missingFunction(let n): return "Funzione shader mancante: \(n)"
        }
    }
}

/// Motore di rendering: livelli (con fusione hardware diretta in tile memory per Normale/Somma)
/// → catena di effetti (.rg11b10Float HDR a 32 bit/pixel) → texture finale.
/// Una istanza per il dal vivo (main thread) e una separata per ogni esportazione.
final class Renderer {
    /// HDR a 32 bit/pixel: dimezza RAM e bandwidth rispetto a rgba16Float (i buffer di lavoro non usano alpha).
    static let workFormat: MTLPixelFormat = .rg11b10Float
    /// Usato solo per `layerTex` quando serve il canale alpha (Scolora, Moltiplica, Differenza, Paesaggio in Normale).
    static let layerFormat: MTLPixelFormat = .rgba16Float

    private enum BlendPipeline: Int {
        case none = 0
        case normal = 1
        case add = 2
        case terrainAdd = 3
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let library: MTLLibrary
    private var pipelines: [String: MTLRenderPipelineState] = [:]

    private var width = 0
    private var height = 0
    private var layerTex: MTLTexture?
    private var accA: MTLTexture?
    private var accB: MTLTexture?
    private var fxA: MTLTexture?
    private var fxB: MTLTexture?
    private var prevFrame: MTLTexture?
    private var motionPrev: MTLTexture?
    private var motionPrevValid = false
    private var glowA: MTLTexture?
    private var glowB: MTLTexture?
    private var glow2A: MTLTexture?
    private var glow2B: MTLTexture?
    private var needsClear = true

    /// Texture di rumore 512×512 deterministica (stesso seme dal vivo e in export) per `vnoise` hardware.
    private let noiseTexture: MTLTexture?
    /// Atlante glifi ASCII (12 livelli di densità, Menlo Bold) per `fx_dither` in modalità ASCII.
    private let asciiAtlas: MTLTexture?

    /// Stato ping-pong FP32 per ogni livello Reazione-Diffusione (allocato solo quando serve).
    private struct RDState {
        var texA: MTLTexture
        var texB: MTLTexture
        var seeded = false
        var seedCounter: Float = 0
        var width: Int
        var height: Int
        var stepAccum: Double = 0
    }
    private var rdStates: [UUID: RDState] = [:]

    /// Ring buffer 3D (`texture2d_array`) a mezza risoluzione per Slit-Scan temporale (allocato solo se attivo).
    private static let slitCapacity = 48
    private var slitArray: MTLTexture?
    private var slitWriteIdx = 0
    private var slitValidCount = 0
    private var slitWidth = 0
    private var slitHeight = 0

    /// Fasi di velocità e rotazione per livello/effetto. Avanzano di (velocità × dt) a ogni fotogramma.
    private var phases: [UUID: SIMD2<Double>] = [:]
    /// Velocità già passate per l'Inerzia: il livello ci arriva piano invece che di colpo.
    private var smoothedRates: [UUID: SIMD2<Double>] = [:]

    private(set) var lastOutput: MTLTexture?

    /// Stato dei Flash: inviluppo che si accende al superamento della soglia e poi si spegne.
    private struct FlashState { var env = 0.0; var count = 0.0; var strength = 0.0; var armed = true }
    private var flashes: [UUID: FlashState] = [:]

    /// Stato dei Glitch: inviluppo attivato dai transienti audio e conteggio dei colpi per cambiare pattern.
    private struct GlitchState { var env = 0.0; var count = 0.0; var armed = true }
    private var glitches: [UUID: GlitchState] = [:]

    /// Stato dei master Oneshot (comandati da tastiera, sempre sopra a tutto il resto).
    private struct OneshotState {
        enum Phase { case idle, rising, sustaining, releasing }
        var env = 0.0
        var progress = 0.0
        var elapsed = 0.0
        var count = 0.0
        var held = false
        var toggled = false
        var phase: Phase = .idle
        var justTriggered = false
    }
    private var oneshotStates: [UUID: OneshotState] = [:]

    /// Buffer riutilizzati a ogni fotogramma (zero allocazioni nel hot loop).
    private var paramBuf = [Float](repeating: 0, count: 16)
    private var activeIds = Set<UUID>(minimumCapacity: 32)
    private var frameCounter = 0

    /// Immagini caricate per percorso; un file illeggibile si segna per non riprovarlo a ogni fotogramma.
    private var images: [String: MTLTexture] = [:]
    private var badImages: Set<String> = []
    private lazy var blankTexture: MTLTexture? = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let t = device.makeTexture(descriptor: d)
        var px: [UInt8] = [0, 0, 0, 255]
        t?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        return t
    }()

    private static func makeNoiseTexture(device: MTLDevice) -> MTLTexture? {
        let size = 512
        var bytes = [UInt8](repeating: 0, count: size * size)
        // Stessa hash deterministica usata negli shader: anteprima ed export sono identici.
        for y in 0..<size {
            let fy = Double(y)
            for x in 0..<size {
                var px = Double(x) * 123.34
                var py = fy * 456.21
                px -= floor(px); py -= floor(py)
                let d = px * (px + 45.32) + py * (py + 45.32)
                px += d; py += d
                let h = (px * py) - floor(px * py)
                bytes[y * size + x] = UInt8(min(255, max(0, Int((h * 255.0).rounded()))))
            }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: size, height: size, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: &bytes, bytesPerRow: size)
        return tex
    }

    private static func makeAsciiAtlas(device: MTLDevice) -> MTLTexture? {
        let glyphs = [" ", ".", ",", ":", ";", "-", "=", "+", "*", "#", "%", "@"]
        let cellW = 32
        let cellH = 48
        let totalW = glyphs.count * cellW
        let totalH = cellH
        var bytes = [UInt8](repeating: 0, count: totalW * totalH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: &bytes, width: totalW, height: totalH,
                                  bitsPerComponent: 8, bytesPerRow: totalW,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return nil
        }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        let font = CTFontCreateWithName("Menlo-Bold" as CFString, 32.0, nil)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let baselineY = (CGFloat(cellH) - (ascent + descent)) * 0.5 + descent
        let white = CGColor(gray: 1.0, alpha: 1.0)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
        ]
        for (i, ch) in glyphs.enumerated() {
            guard ch != " " else { continue }
            ctx.saveGState()
            ctx.clip(to: CGRect(x: i * cellW, y: 0, width: cellW, height: cellH))
            ctx.textMatrix = .identity
            let attrStr = NSAttributedString(string: ch, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            let typWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let x = CGFloat(i * cellW) + (CGFloat(cellW) - typWidth) * 0.5
            ctx.textPosition = CGPoint(x: x, y: baselineY)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: totalW, height: totalH, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, totalW, totalH), mipmapLevel: 0, withBytes: &bytes, bytesPerRow: totalW)
        return tex
    }

    private static func rgba8(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private func image(_ path: String?) -> MTLTexture? {
        guard let path, !badImages.contains(path) else { return nil }
        if let t = images[path] { return t }
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        let thumbOpts = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                         kCGImageSourceCreateThumbnailWithTransform: true,
                         kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary
        if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, srcOpts),
           let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts),
           let rgba = Self.rgba8(cg) {
            let loader = MTKTextureLoader(device: device)
            let opts: [MTKTextureLoader.Option: Any] = [.SRGB: false, .generateMipmaps: true,
                                                        .textureStorageMode: MTLStorageMode.private.rawValue]
            if let t = try? loader.newTexture(cgImage: rgba, options: opts) {
                images[path] = t
                return t
            }
        }
        badImages.insert(path)
        return nil
    }

    init(device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw RendererError.shaderCompile("Coda Metal non disponibile") }
        queue = q
        noiseTexture = Self.makeNoiseTexture(device: device)
        asciiAtlas = Self.makeAsciiAtlas(device: device)
        do {
            let opts = MTLCompileOptions()
            if #available(macOS 15.0, *) {
                opts.mathMode = .fast
            } else {
                opts.fastMathEnabled = true
            }
            library = try device.makeLibrary(source: lumeShaderSource, options: opts)
        } catch {
            throw RendererError.shaderCompile(error.localizedDescription)
        }
        // Precompila tutto subito: un errore salta fuori all'avvio, non a metà serata.
        for g in GeneratorKind.allCases {
            if g == .terrain {
                _ = try pipeline(g.shader, vertex: "vterrain", format: Self.workFormat, blend: .terrainAdd)
                _ = try pipeline(g.shader, vertex: "vterrain", format: Self.layerFormat, blend: .terrainAdd)
            } else if g == .orbsphere {
                _ = try pipeline(g.shader, vertex: "vsphere", format: Self.workFormat, blend: .terrainAdd)
                _ = try pipeline(g.shader, vertex: "vsphere", format: Self.layerFormat, blend: .terrainAdd)
            } else if g == .tide {
                _ = try pipeline("gen_tide_points", vertex: "vtide_points", format: Self.workFormat, blend: .terrainAdd)
                _ = try pipeline("gen_tide_points", vertex: "vtide_points", format: Self.layerFormat, blend: .terrainAdd)
                _ = try pipeline("gen_tide_strands", vertex: "vtide_strands", format: Self.workFormat, blend: .terrainAdd)
                _ = try pipeline("gen_tide_strands", vertex: "vtide_strands", format: Self.layerFormat, blend: .terrainAdd)
            } else if g == .plexus {
                _ = try pipeline("gen_plexus_lines", vertex: "vplexus_lines", format: Self.workFormat, blend: .terrainAdd)
                _ = try pipeline("gen_plexus_lines", vertex: "vplexus_lines", format: Self.layerFormat, blend: .terrainAdd)
                _ = try pipeline("gen_plexus_nodes", vertex: "vplexus_nodes", format: Self.workFormat, blend: .terrainAdd)
                _ = try pipeline("gen_plexus_nodes", vertex: "vplexus_nodes", format: Self.layerFormat, blend: .terrainAdd)
            } else {
                if g == .reactionDiffusion {
                    _ = try pipeline("rd_seed", format: .rg32Float, blend: .none)
                    _ = try pipeline("rd_step", format: .rg32Float, blend: .none)
                }
                _ = try pipeline(g.shader, format: Self.workFormat, blend: .none)
                _ = try pipeline(g.shader, format: Self.workFormat, blend: .normal)
                _ = try pipeline(g.shader, format: Self.workFormat, blend: .add)
                _ = try pipeline(g.shader, format: Self.layerFormat, blend: .none)
            }
        }
        for e in EffectKind.allCases {
            if e == .glow {
                _ = try pipeline("fx_glow_extract", format: Self.workFormat)
                _ = try pipeline("fx_glow_blur_h", format: Self.workFormat)
                _ = try pipeline("fx_glow_blur_v", format: Self.workFormat)
                _ = try pipeline("fx_glow_down", format: Self.workFormat)
                _ = try pipeline("fx_glow_wide_h", format: Self.workFormat)
                _ = try pipeline("fx_glow_wide_v", format: Self.workFormat)
                _ = try pipeline("fx_glow_combine", format: Self.workFormat)
            } else if e == .slitscan {
                _ = try pipeline("fx_slitscan_copy", format: Self.workFormat)
                _ = try pipeline("fx_slitscan", format: Self.workFormat)
            } else {
                _ = try pipeline(e.shader, format: Self.workFormat)
            }
        }
        for o in OneshotKind.allCases {
            _ = try pipeline(o.shader, format: Self.workFormat)
        }
        _ = try pipeline("blend_layer", format: Self.workFormat)
        _ = try pipeline("present", format: .bgra8Unorm)
    }

    private func pipeline(_ name: String, vertex: String = "vmain",
                          format: MTLPixelFormat, blend: BlendPipeline = .none) throws -> MTLRenderPipelineState {
        let key = "\(vertex)#\(name)#\(format.rawValue)#\(blend.rawValue)"
        if let p = pipelines[key] { return p }
        guard let v = library.makeFunction(name: vertex) else { throw RendererError.missingFunction(vertex) }
        guard let f = library.makeFunction(name: name) else { throw RendererError.missingFunction(name) }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = v
        d.fragmentFunction = f
        let att = d.colorAttachments[0]!
        att.pixelFormat = format
        switch blend {
        case .none:
            att.isBlendingEnabled = false
        case .normal:
            att.isBlendingEnabled = true
            att.rgbBlendOperation = .add
            att.sourceRGBBlendFactor = .one
            att.destinationRGBBlendFactor = .oneMinusSourceAlpha
            att.alphaBlendOperation = .add
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .add:
            att.isBlendingEnabled = true
            att.rgbBlendOperation = .add
            att.sourceRGBBlendFactor = .one
            att.destinationRGBBlendFactor = .one
            att.alphaBlendOperation = .add
            att.sourceAlphaBlendFactor = .zero
            att.destinationAlphaBlendFactor = .one
        case .terrainAdd:
            att.isBlendingEnabled = true
            att.rgbBlendOperation = .add
            att.sourceRGBBlendFactor = .one
            att.destinationRGBBlendFactor = .one
            att.alphaBlendOperation = .add
            att.sourceAlphaBlendFactor = .zero
            att.destinationAlphaBlendFactor = .one
        }
        let p = try device.makeRenderPipelineState(descriptor: d)
        pipelines[key] = p
        return p
    }

    private func makeTexture(_ w: Int, _ h: Int, format: MTLPixelFormat = Renderer.workFormat) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    private func ensureTextures(_ w: Int, _ h: Int) {
        guard w != width || h != height || accA == nil else { return }
        width = w
        height = h
        layerTex = makeTexture(w, h, format: Self.layerFormat)
        accA = makeTexture(w, h)
        accB = makeTexture(w, h)
        fxA = makeTexture(w, h)
        fxB = makeTexture(w, h)
        prevFrame = makeTexture(w, h)
        motionPrev = makeTexture(w, h)
        motionPrevValid = false
        let gw = max(1, w / 4)
        let gh = max(1, h / 4)
        glowA = makeTexture(gw, gh)
        glowB = makeTexture(gw, gh)
        let gw2 = max(1, w / 16)
        let gh2 = max(1, h / 16)
        glow2A = makeTexture(gw2, gh2)
        glow2B = makeTexture(gw2, gh2)
        slitArray = nil
        slitValidCount = 0
        slitWriteIdx = 0
        needsClear = true
    }

    private func ensureSlitArray(_ w: Int, _ h: Int) -> MTLTexture? {
        let sw = max(1, w / 2)
        let sh = max(1, h / 2)
        if let sa = slitArray, slitWidth == sw, slitHeight == sh { return sa }
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = Self.workFormat
        d.width = sw
        d.height = sh
        d.arrayLength = Self.slitCapacity
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        slitArray = device.makeTexture(descriptor: d)
        slitWidth = sw
        slitHeight = sh
        slitValidCount = 0
        slitWriteIdx = 0
        return slitArray
    }

    private func ensureRDState(_ id: UUID, targetW w: Int, targetH h: Int) -> RDState? {
        let scale = min(0.5, 768.0 / Double(max(w, h, 1)))
        let rw = max(64, Int((Double(w) * scale).rounded()))
        let rh = max(64, Int((Double(h) * scale).rounded()))
        if let st = rdStates[id], st.width == rw, st.height == rh { return st }
        guard let tA = makeTexture(rw, rh, format: .rg32Float),
              let tB = makeTexture(rw, rh, format: .rg32Float) else { return nil }
        let seedCount = rdStates[id]?.seedCounter ?? Float(abs(id.hashValue % 97))
        let st = RDState(texA: tA, texB: tB, seeded: false, seedCounter: seedCount, width: rw, height: rh)
        rdStates[id] = st
        return st
    }

    /// Azzera le scie, la storia del motion blur e dello slit-scan (es. al cambio scena).
    func resetFeedback() {
        needsClear = true
        motionPrevValid = false
        slitValidCount = 0
        slitWriteIdx = 0
    }

    /// Riporta le animazioni all'inizio (Riparti da zero).
    func resetPhases() {
        phases.removeAll(keepingCapacity: true)
        smoothedRates.removeAll(keepingCapacity: true)
        flashes.removeAll(keepingCapacity: true)
        glitches.removeAll(keepingCapacity: true)
        oneshotStates.removeAll(keepingCapacity: true)
        for id in rdStates.keys { rdStates[id]?.seeded = false }
    }

    /// Risemina la simulazione Gray-Scott del livello indicato.
    func resetReactionDiffusion(_ id: UUID) {
        if var st = rdStates[id] {
            st.seeded = false
            st.seedCounter += 1
            st.stepAccum = 0
            rdStates[id] = st
        }
    }

    /// Riporta a 0 l'angolo accumulato da un livello o effetto (l'immagine torna dritta).
    func resetRotation(_ id: UUID) {
        phases[id]?.y = 0
        smoothedRates[id]?.y = 0
    }

    // MARK: - Controllo master Oneshot

    func pressOneshot(_ item: OneshotEffect) {
        guard item.enabled else { return }
        var st = oneshotStates[item.id] ?? OneshotState()
        switch item.trigger {
        case .impulse:
            st.held = false
            st.toggled = false
            startOneshot(&st, kind: item.kind, isImpulse: true)
        case .hold:
            st.held = true
            st.toggled = false
            startOneshot(&st, kind: item.kind, isImpulse: false)
        case .toggle:
            st.held = false
            st.toggled.toggle()
            if st.toggled {
                startOneshot(&st, kind: item.kind, isImpulse: false)
            } else {
                releaseOneshotState(&st, kind: item.kind)
            }
        }
        oneshotStates[item.id] = st
    }

    func releaseOneshot(_ id: UUID, kind: OneshotKind, trigger: OneshotTrigger) {
        guard trigger == .hold, var st = oneshotStates[id] else { return }
        st.held = false
        releaseOneshotState(&st, kind: kind)
        oneshotStates[id] = st
    }

    func releaseAllHeldOneshots(kinds: [UUID: OneshotKind]) {
        for (id, var st) in oneshotStates where st.held {
            st.held = false
            if let kind = kinds[id] {
                releaseOneshotState(&st, kind: kind)
            } else {
                st.phase = .releasing
            }
            oneshotStates[id] = st
        }
    }

    func stopOneshot(_ id: UUID) {
        oneshotStates.removeValue(forKey: id)
    }

    var activeOneshotIDs: Set<UUID> {
        var res = Set<UUID>()
        for (id, st) in oneshotStates where st.env >= 0.002 || st.held || st.toggled || st.phase != .idle {
            res.insert(id)
        }
        return res
    }

    private func startOneshot(_ st: inout OneshotState, kind: OneshotKind, isImpulse: Bool) {
        st.count = (st.count + 1).truncatingRemainder(dividingBy: 1000)
        st.elapsed = 0
        switch kind {
        case .flash, .shockwave, .glitchHit:
            st.env = 1.0
            st.progress = 0.0
            st.phase = isImpulse ? .releasing : .sustaining
            st.justTriggered = true
        case .strobe:
            st.env = 1.0
            st.progress = 0.0
            st.phase = isImpulse ? .releasing : .sustaining
            st.justTriggered = true
        case .riser, .blackout:
            st.progress = isImpulse ? 0.0 : st.env
            st.env = st.progress
            st.phase = .rising
            st.justTriggered = false
        }
    }

    private func releaseOneshotState(_ st: inout OneshotState, kind: OneshotKind) {
        switch kind {
        case .strobe:
            st.env = 0
            st.progress = 0
            st.phase = .idle
        default:
            if st.phase != .idle {
                st.phase = .releasing
                st.elapsed = 0
            }
        }
    }

    private func advanceOneshot(_ st: inout OneshotState, kind: OneshotKind, trigger: OneshotTrigger, dt: Double) {
        if trigger != .hold { st.held = false }
        if trigger != .toggle { st.toggled = false }
        let active = (trigger == .hold && st.held) || (trigger == .toggle && st.toggled)
        if st.justTriggered {
            st.justTriggered = false
            return
        }
        switch kind {
        case .flash, .glitchHit:
            let dur = kind == .flash
                ? (0.03 + Double(paramBuf[0] * paramBuf[0]) * 1.97)
                : (0.05 + Double(paramBuf[0] * paramBuf[0]) * 1.45)
            if active {
                st.phase = .sustaining
                st.env = 1.0
                st.progress = 1.0
                st.elapsed += dt
            } else if st.phase != .idle {
                if st.phase == .sustaining {
                    st.phase = .releasing
                    st.elapsed = 0
                }
                st.elapsed += dt
                let decay = trigger == .impulse ? max(dur, 0.02) : max(dur * 0.45, 0.04)
                st.env *= exp(-dt / decay * 3.5)
                st.progress = min(1.0, st.elapsed / max(dur, 0.02))
                if st.env < 0.002 {
                    st.env = 0
                    st.phase = .idle
                }
            }
        case .shockwave:
            let dur = 0.15 + Double(paramBuf[0] * paramBuf[0]) * 2.35
            if active {
                st.phase = .sustaining
                st.elapsed += dt
                st.progress = (st.elapsed / max(dur, 0.1)).truncatingRemainder(dividingBy: 1.0)
                st.env = pow(max(0, 1.0 - st.progress), 1.25)
            } else if st.phase != .idle {
                st.phase = .releasing
                st.elapsed += dt
                st.progress += dt / max(dur, 0.1)
                if st.progress >= 1.0 {
                    st.progress = 1.0
                    st.env = 0
                    st.phase = .idle
                } else {
                    st.env = pow(max(0, 1.0 - st.progress), 1.35)
                }
            }
        case .strobe:
            let dur = 0.2 + Double(paramBuf[1] * paramBuf[1]) * 2.8
            if active {
                st.phase = .sustaining
                st.env = 1.0
                st.progress = 0.5
                st.elapsed += dt
            } else if st.phase == .releasing {
                st.elapsed += dt
                st.progress = min(1.0, st.elapsed / max(dur, 0.05))
                st.env = 1.0 - st.progress * 0.2
                if st.elapsed >= dur {
                    st.env = 0
                    st.phase = .idle
                }
            } else {
                st.env = 0
                st.phase = .idle
            }
        case .riser:
            let riseDur = 0.3 + Double(paramBuf[0] * paramBuf[0]) * 7.7
            let relDur = 0.05 + Double(paramBuf[1] * paramBuf[1]) * 1.95
            if active {
                st.phase = .rising
                st.elapsed += dt
                st.progress = min(1.0, st.progress + dt / max(riseDur, 0.05))
                st.env = st.progress
            } else if st.phase == .rising {
                st.elapsed += dt
                st.progress = min(1.0, st.progress + dt / max(riseDur, 0.05))
                st.env = st.progress
                if st.progress >= 1.0 {
                    st.phase = .releasing
                }
            } else if st.phase == .releasing {
                st.elapsed += dt
                st.env *= exp(-dt / max(relDur, 0.03) * 3.5)
                if st.env < 0.002 {
                    st.env = 0
                    st.progress = 0
                    st.phase = .idle
                }
            }
        case .blackout:
            let riseDur = Double(paramBuf[0] * paramBuf[0]) * 1.5
            let relDur = Double(paramBuf[1] * paramBuf[1]) * 2.0
            if active {
                st.phase = .rising
                st.elapsed += dt
                st.progress = riseDur < 0.005 ? 1.0 : min(1.0, st.progress + dt / riseDur)
                st.env = st.progress
            } else if st.phase == .rising {
                st.elapsed += dt
                st.progress = riseDur < 0.005 ? 1.0 : min(1.0, st.progress + dt / riseDur)
                st.env = st.progress
                if st.progress >= 1.0 && st.elapsed >= riseDur + 0.12 {
                    st.phase = .releasing
                }
            } else if st.phase == .releasing {
                st.elapsed += dt
                if relDur < 0.005 {
                    st.env = 0
                    st.progress = 0
                    st.phase = .idle
                } else {
                    st.env = max(0, st.env - dt / relDur)
                    st.progress = st.env
                    if st.env < 0.002 {
                        st.env = 0
                        st.progress = 0
                        st.phase = .idle
                    }
                }
            }
        }
    }

    // MARK: - Fotogramma

    /// Codifica un fotogramma completo nel command buffer e restituisce la texture finale.
    @discardableResult
    func encode(project: Project, oneshots: [OneshotEffect] = [], input: FrameInput, width w: Int, height h: Int,
                into cb: MTLCommandBuffer) -> MTLTexture? {
        ensureTextures(w, h)
        guard let layerTex, var a = accA, var b = accB, let fx1 = fxA, let fx2 = fxB,
              let prev = prevFrame, let glow1 = glowA, let glow2 = glowB,
              let glow2a = glow2A, let glow2b = glow2B else {
            return nil
        }

        let au = input.audio
        let ctx = ModContext(time: input.time, bass: au.bass, mid: au.mid, high: au.high,
                             level: au.level, beat: au.beat, transient: au.transient)
        let base = ShaderUniforms(
            resTime: SIMD4(Float(w), Float(h), Float(input.time), au.beat),
            audio: SIMD4(au.bass, au.mid, au.high, au.level))

        let stepDt = min(max(input.dt, 0), 0.25)
        frameCounter &+= 1
        let shouldPrune = (frameCounter & 63) == 0
        if shouldPrune { activeIds.removeAll(keepingCapacity: true) }

        func advance(_ id: UUID, _ rates: SIMD2<Double>, motion m: SIMD3<Double> = .zero) -> SIMD4<Float> {
            if shouldPrune { activeIds.insert(id) }
            var r = rates
            if m != .zero {
                let push = 1 + m.x * 5 * Double(au.beat)
                let seed = Double(abs(id.hashValue % 997))
                let wobble = 1 + m.z * 1.6 * (Self.smoothNoise(input.time * (0.6 + m.z * 2.4) + seed) * 2 - 1)
                r *= max(push * wobble, 0)
                let tau = m.y * 2
                if tau > 0.001, let prevR = smoothedRates[id] {
                    r = prevR + (r - prevR) * (1 - exp(-stepDt / tau))
                }
                smoothedRates[id] = r
            }
            var ph = phases[id] ?? .zero
            ph += r * stepDt
            ph.y = ph.y.truncatingRemainder(dividingBy: 2 * .pi)
            if ph.x > 40_000 { ph.x -= 40_000 }
            phases[id] = ph
            return SIMD4(Float(ph.x), Float(ph.y), 0, 0)
        }

        if needsClear {
            clear(prev, cb)
            needsClear = false
        }

        // Fusione diretta in tile memory (un solo render pass per tutti i livelli consecutivi in Normale / Somma).
        var aInitialized = false
        var directEnc: MTLRenderCommandEncoder? = nil

        func openDirect(clearFirst: Bool) -> MTLRenderCommandEncoder? {
            if let enc = directEnc { return enc }
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = a
            if clearFirst {
                rp.colorAttachments[0].loadAction = .clear
                rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            } else {
                rp.colorAttachments[0].loadAction = aInitialized ? .load : .dontCare
            }
            rp.colorAttachments[0].storeAction = .store
            let enc = cb.makeRenderCommandEncoder(descriptor: rp)
            directEnc = enc
            aInitialized = true
            return enc
        }

        func closeDirect() {
            directEnc?.endEncoding()
            directEnc = nil
        }

        for layer in project.layers where layer.enabled {
            var u = base
            fillValues(layer.params, ctx)
            u.p0 = SIMD4(paramBuf[0], paramBuf[1], paramBuf[2], paramBuf[3])
            u.p1 = SIMD4(paramBuf[4], paramBuf[5], paramBuf[6], paramBuf[7])
            u.p2 = SIMD4(paramBuf[8], paramBuf[9], paramBuf[10], paramBuf[11])
            u.p3 = SIMD4(paramBuf[12], paramBuf[13], paramBuf[14], paramBuf[15])
            let hue = Modulator.evaluate(layer.hue, ctx, wrap: true)
            let opacity = Modulator.evaluate(layer.opacity, ctx)
            u.extra = SIMD4(hue, opacity, Float(layer.blend.rawValue), 0)

            let motion: SIMD3<Double>
            if layer.motion.count >= 3 && layer.kind.usesMotion {
                motion = SIMD3(Double(Modulator.evaluate(layer.motion[0], ctx)),
                               Double(Modulator.evaluate(layer.motion[1], ctx)),
                               Double(Modulator.evaluate(layer.motion[2], ctx)))
            } else {
                motion = .zero
            }
            u.phase = advance(layer.id, layer.kind.phaseRates(paramBuf), motion: motion)

            var imgTex: MTLTexture? = nil
            switch layer.kind {
            case .flash:
                let sources = (au.beat, au.bass, au.mid, au.high, au.level)
                let si = min(4, max(0, Int((paramBuf[0] * 4).rounded())))
                let level: Double
                switch si {
                case 0: level = Double(sources.0)
                case 1: level = Double(sources.1)
                case 2: level = Double(sources.2)
                case 3: level = Double(sources.3)
                default: level = Double(sources.4)
                }
                let threshold = Double(paramBuf[1])
                let decay = 0.03 + Double(paramBuf[2] * paramBuf[2]) * 1.47
                var f = flashes[layer.id] ?? FlashState()
                let flashDt = min(max(input.realDt ?? input.dt, 0), 0.25)
                f.env *= exp(-flashDt / max(decay, 0.01) * 3)
                if f.armed, input.speed > 0.5, level >= max(threshold, 0.01) {
                    f.env = 1
                    f.count += 1
                    f.strength = min(1, level)
                    f.armed = false
                } else if !f.armed, level < threshold * 0.7 {
                    f.armed = true
                }
                flashes[layer.id] = f
                u.phase = SIMD4(Float(f.env), Float(f.count.truncatingRemainder(dividingBy: 1000)), Float(f.strength), 0)
            case .image:
                if let t = image(layer.imagePath) {
                    imgTex = t
                    u.extra.w = Float(t.width) / Float(max(t.height, 1))
                } else if let blank = blankTexture {
                    imgTex = blank
                    u.extra.w = 0
                }
            case .reactionDiffusion:
                closeDirect()
                if var rd = ensureRDState(layer.id, targetW: w, targetH: h) {
                    var uRD = u
                    if !rd.seeded {
                        uRD.extra.z = rd.seedCounter
                        uRD.extra.w = 0
                        draw("rd_seed", target: rd.texA, uniforms: &uRD, tex0: nil, tex1: noiseTexture, cb)
                        // Warmup iniziale (120 passi ~3,5 ms una tantum): subito coralli/labirinti maturi al fotogramma 1.
                        for _ in 0..<120 {
                            draw("rd_step", target: rd.texB, uniforms: &uRD, tex0: rd.texA, tex1: noiseTexture, cb)
                            swap(&rd.texA, &rd.texB)
                        }
                        rd.seeded = true
                        rd.stepAccum = 0
                    } else if stepDt > 0 {
                        let beatBoost = 1.0 + motion.x * 3.0 * Double(au.beat)
                        let stepsPerSec = (90.0 + Double(paramBuf[1]) * 630.0) * beatBoost
                        rd.stepAccum += stepsPerSec * stepDt
                        let steps = min(16, max(0, Int(rd.stepAccum)))
                        rd.stepAccum -= Double(steps)
                        let audioTrig = (au.beat * 0.85 + au.transient * 0.65 + au.bass * 0.35) * paramBuf[5]
                        for s in 0..<steps {
                            uRD.extra.w = (s == 0 && audioTrig > 0.32) ? min(1.0, audioTrig) : 0.0
                            draw("rd_step", target: rd.texB, uniforms: &uRD, tex0: rd.texA, tex1: noiseTexture, cb)
                            swap(&rd.texA, &rd.texB)
                        }
                    }
                    rdStates[layer.id] = rd
                    imgTex = rd.texA
                }
            default:
                break
            }

            let isFirst = !aInitialized
            if layer.kind == .terrain {
                let rows = max(1, 20 + Int(paramBuf[0] * 80.0))
                let canDirect = (isFirst && layer.blend != .multiply) || layer.blend == .add
                if canDirect {
                    if let enc = openDirect(clearFirst: isFirst),
                       let pso = try? pipeline(layer.kind.shader, vertex: "vterrain", format: a.pixelFormat, blend: .terrainAdd) {
                        enc.setRenderPipelineState(pso)
                        enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                        enc.setFragmentBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                        if let nt = noiseTexture { enc.setVertexTexture(nt, index: 1) }
                        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 1026, instanceCount: rows)
                    }
                } else {
                    closeDirect()
                    if !aInitialized { clear(a, cb); aInitialized = true }
                    drawTerrain(target: layerTex, uniforms: &u, rows: rows, cb)
                    u.extra.y = opacity
                    draw("blend_layer", target: b, uniforms: &u, tex0: a, tex1: layerTex, cb)
                    swap(&a, &b)
                }
                continue
            }

            if layer.kind == .orbsphere {
                let count = max(1000, 10000 + Int(paramBuf[0] * 110000.0))
                let canDirect = (isFirst && layer.blend != .multiply) || layer.blend == .add
                if canDirect {
                    if let enc = openDirect(clearFirst: isFirst),
                       let pso = try? pipeline(layer.kind.shader, vertex: "vsphere", format: a.pixelFormat, blend: .terrainAdd) {
                        enc.setRenderPipelineState(pso)
                        enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                        enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
                    }
                } else {
                    closeDirect()
                    if !aInitialized { clear(a, cb); aInitialized = true }
                    drawParticlePass(vertex: "vsphere", fragment: "gen_orbsphere", primitive: .point,
                                     target: layerTex, uniforms: &u, vertexCount: count, cb)
                    u.extra.y = opacity
                    draw("blend_layer", target: b, uniforms: &u, tex0: a, tex1: layerTex, cb)
                    swap(&a, &b)
                }
                continue
            }

            if layer.kind == .tide {
                let isStrands = paramBuf[0] >= 0.5
                let vFn = isStrands ? "vtide_strands" : "vtide_points"
                let fFn = isStrands ? "gen_tide_strands" : "gen_tide_points"
                let prim: MTLPrimitiveType = isStrands ? .line : .point
                let count = isStrands
                    ? (35000 + Int(paramBuf[2] * 75000.0)) * 2
                    : (75000 + Int(paramBuf[2] * 145000.0))
                let canDirect = (isFirst && layer.blend != .multiply) || layer.blend == .add
                if canDirect {
                    if let enc = openDirect(clearFirst: isFirst),
                       let pso = try? pipeline(fFn, vertex: vFn, format: a.pixelFormat, blend: .terrainAdd) {
                        enc.setRenderPipelineState(pso)
                        enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                        if let nt = noiseTexture { enc.setVertexTexture(nt, index: 1) }
                        enc.drawPrimitives(type: prim, vertexStart: 0, vertexCount: count)
                    }
                } else {
                    closeDirect()
                    if !aInitialized { clear(a, cb); aInitialized = true }
                    drawParticlePass(vertex: vFn, fragment: fFn, primitive: prim,
                                     target: layerTex, uniforms: &u, vertexCount: count, bindNoise: true, cb)
                    u.extra.y = opacity
                    draw("blend_layer", target: b, uniforms: &u, tex0: a, tex1: layerTex, cb)
                    swap(&a, &b)
                }
                continue
            }

            if layer.kind == .plexus {
                let nodeCount = max(40, 40 + Int((paramBuf[0] * 200.0).rounded()))
                let lineVerts = nodeCount * (nodeCount - 1)
                let drawLines = paramBuf[12] >= 0.005
                let canDirect = (isFirst && layer.blend != .multiply) || layer.blend == .add
                if canDirect {
                    if let enc = openDirect(clearFirst: isFirst) {
                        if drawLines,
                           let psoL = try? pipeline("gen_plexus_lines", vertex: "vplexus_lines", format: a.pixelFormat, blend: .terrainAdd) {
                            enc.setRenderPipelineState(psoL)
                            enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: lineVerts)
                        }
                        if let psoN = try? pipeline("gen_plexus_nodes", vertex: "vplexus_nodes", format: a.pixelFormat, blend: .terrainAdd) {
                            enc.setRenderPipelineState(psoN)
                            enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                            enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: nodeCount)
                        }
                    }
                } else {
                    closeDirect()
                    if !aInitialized { clear(a, cb); aInitialized = true }
                    drawPlexus(target: layerTex, uniforms: &u, nodeCount: nodeCount, lineVerts: lineVerts, drawLines: drawLines, cb)
                    u.extra.y = opacity
                    draw("blend_layer", target: b, uniforms: &u, tex0: a, tex1: layerTex, cb)
                    swap(&a, &b)
                }
                continue
            }

            let isOpaque = (layer.kind != .flash && layer.kind != .image)
            let canDirect = (layer.blend == .normal || layer.blend == .add)
                || (isFirst && layer.blend != .multiply)

            if canDirect {
                let needsClearFirst = isFirst && !isOpaque
                let blendMode: BlendPipeline
                if isFirst && isOpaque {
                    blendMode = .none
                } else if layer.blend == .add {
                    blendMode = .add
                } else {
                    blendMode = .normal
                }
                if let enc = openDirect(clearFirst: needsClearFirst),
                   let pso = try? pipeline(layer.kind.shader, format: a.pixelFormat, blend: blendMode) {
                    enc.setRenderPipelineState(pso)
                    enc.setFragmentBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                    if let imgTex { enc.setFragmentTexture(imgTex, index: 0) }
                    if let nt = noiseTexture { enc.setFragmentTexture(nt, index: 1) }
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
            } else {
                closeDirect()
                if !aInitialized { clear(a, cb); aInitialized = true }
                u.extra.y = 1.0
                draw(layer.kind.shader, target: layerTex, uniforms: &u, tex0: imgTex, tex1: noiseTexture, cb)
                u.extra.y = opacity
                draw("blend_layer", target: b, uniforms: &u, tex0: a, tex1: layerTex, cb)
                swap(&a, &b)
            }
        }
        closeDirect()
        if !aInitialized { clear(a, cb) }

        var src: MTLTexture = a
        var dst = fx1
        var other = fx2
        let frameDt = Float(min(max(input.dt, 1.0 / 240.0), 0.25))
        var usedTemporalMotionBlur = false
        var usedSlitScan = false
        for effect in project.effects where effect.enabled {
            var u = base
            fillValues(effect.params, ctx)
            u.p0 = SIMD4(paramBuf[0], paramBuf[1], paramBuf[2], paramBuf[3])
            u.p1 = SIMD4(paramBuf[4], paramBuf[5], paramBuf[6], paramBuf[7])
            u.extra = SIMD4(0, 0, 0, frameDt)
            u.phase = advance(effect.id, effect.kind.phaseRates(paramBuf))
            if effect.kind == .glitch {
                let band = min(2, max(0, Int((paramBuf[6] * 2).rounded())))
                let hit: Float
                let sig: Float
                switch band {
                case 1: hit = au.transientLowHit; sig = au.transientLow
                case 2: hit = au.transientHighHit; sig = au.transientHigh
                default: hit = au.transientHit; sig = au.transient
                }
                let threshold = 0.68 - Double(paramBuf[4]) * 0.62
                let decay = 0.03 + Double(paramBuf[5] * paramBuf[5]) * 0.57
                var g = glitches[effect.id] ?? GlitchState()
                let gDt = min(max(input.realDt ?? input.dt, 0), 0.25)
                g.env *= exp(-gDt / max(decay, 0.01) * 3)
                if input.speed > 0.5 {
                    if hit >= 0 {
                        if Double(hit) >= threshold {
                            let norm = min(1.0, (Double(hit) - threshold) / max(1.0 - threshold, 0.2))
                            g.env = max(g.env, 0.45 + 0.55 * norm)
                            g.count = (g.count + 1).truncatingRemainder(dividingBy: 1000)
                        }
                    } else {
                        let level = Double(sig)
                        if g.armed, level >= threshold {
                            let norm = min(1.0, (level - threshold) / max(1.0 - threshold, 0.2))
                            g.env = max(g.env, 0.45 + 0.55 * norm)
                            g.count = (g.count + 1).truncatingRemainder(dividingBy: 1000)
                            g.armed = false
                        } else if !g.armed, level < threshold * 0.65 {
                            g.armed = true
                        }
                    }
                }
                glitches[effect.id] = g
                u.phase = SIMD4(u.phase.x + Float(g.count) * 13.0, Float(g.env), 0, 0)
            }

            if effect.kind == .glow {
                // Bagliore multi-scala (1/4 res + 1/16 res): alta intensità e diffusione ampia senza bande.
                draw("fx_glow_extract", target: glow1, uniforms: &u, tex0: src, tex1: nil, cb)
                draw("fx_glow_blur_h", target: glow2, uniforms: &u, tex0: glow1, tex1: nil, cb)
                draw("fx_glow_blur_v", target: glow1, uniforms: &u, tex0: glow2, tex1: nil, cb)
                draw("fx_glow_down", target: glow2a, uniforms: &u, tex0: glow1, tex1: nil, cb)
                draw("fx_glow_wide_h", target: glow2b, uniforms: &u, tex0: glow2a, tex1: nil, cb)
                draw("fx_glow_wide_v", target: glow2a, uniforms: &u, tex0: glow2b, tex1: nil, cb)
                draw("fx_glow_combine", target: dst, uniforms: &u, tex0: src, tex1: glow1, tex2: glow2a, cb)
            } else if effect.kind == .motionBlur {
                let mbMode = Int((paramBuf[1] * 2).rounded())
                if mbMode == 0, let mp = motionPrev {
                    u.extra.x = motionPrevValid ? 1.0 : 0.0
                    draw(effect.kind.shader, target: dst, uniforms: &u, tex0: src, tex1: mp, cb)
                    if let blit = cb.makeBlitCommandEncoder() {
                        blit.copy(from: dst, to: mp)
                        blit.endEncoding()
                    }
                    motionPrevValid = true
                    usedTemporalMotionBlur = true
                } else {
                    draw(effect.kind.shader, target: dst, uniforms: &u, tex0: src, tex1: nil, cb)
                }
            } else if effect.kind == .slitscan {
                if let sa = ensureSlitArray(w, h) {
                    usedSlitScan = true
                    if stepDt > 0 || slitValidCount == 0 {
                        slitWriteIdx = slitValidCount == 0 ? 0 : (slitWriteIdx + 1) % Self.slitCapacity
                        drawSlice("fx_slitscan_copy", target: sa, slice: slitWriteIdx, uniforms: &u, tex0: src, cb)
                        slitValidCount = min(slitValidCount + 1, Self.slitCapacity)
                    }
                    u.extra = SIMD4(Float(slitWriteIdx), Float(Self.slitCapacity), Float(slitValidCount), frameDt)
                    draw("fx_slitscan", target: dst, uniforms: &u, tex0: sa, tex1: noiseTexture, tex2: src, cb)
                } else {
                    draw(effect.kind.shader, target: dst, uniforms: &u, tex0: src, tex1: nil, cb)
                }
            } else if effect.kind == .dither {
                draw(effect.kind.shader, target: dst, uniforms: &u, tex0: src, tex1: asciiAtlas, cb)
            } else {
                draw(effect.kind.shader, target: dst, uniforms: &u,
                     tex0: src, tex1: effect.kind == .feedback ? prev : nil, cb)
                if effect.kind == .feedback, let blit = cb.makeBlitCommandEncoder() {
                    blit.copy(from: dst, to: prev)
                    blit.endEncoding()
                }
            }
            src = dst
            swap(&dst, &other)
        }
        if !usedTemporalMotionBlur { motionPrevValid = false }
        if !usedSlitScan && slitArray != nil {
            slitArray = nil
            slitValidCount = 0
            slitWriteIdx = 0
        }

        // Master Oneshot: sempre sopra a tutti i livelli e a tutti gli effetti di scena (0 costo GPU se inattivi).
        let osDt = min(max(input.realDt ?? input.dt, 0), 0.25)
        for oneshot in oneshots {
            if shouldPrune { activeIds.insert(oneshot.id) }
            if !oneshot.enabled {
                if oneshotStates[oneshot.id] != nil { oneshotStates.removeValue(forKey: oneshot.id) }
                continue
            }
            guard var st = oneshotStates[oneshot.id] else { continue }
            fillValues(oneshot.params, ctx)
            advanceOneshot(&st, kind: oneshot.kind, trigger: oneshot.trigger, dt: osDt)
            oneshotStates[oneshot.id] = st
            if st.env < 0.001 { continue }

            var u = base
            u.p0 = SIMD4(paramBuf[0], paramBuf[1], paramBuf[2], paramBuf[3])
            u.p1 = SIMD4(paramBuf[4], paramBuf[5], paramBuf[6], paramBuf[7])
            let hue = Modulator.evaluate(oneshot.hue, ctx, wrap: true)
            let opacity = Modulator.evaluate(oneshot.opacity, ctx)
            u.extra = SIMD4(hue, opacity, Float(oneshot.blend.rawValue), Float(st.env))
            u.phase = SIMD4(Float(st.env), Float(st.progress),
                            Float(st.count.truncatingRemainder(dividingBy: 1000)), Float(st.elapsed))
            draw(oneshot.kind.shader, target: dst, uniforms: &u,
                 tex0: src, tex1: oneshot.kind == .riser ? noiseTexture : nil, cb)
            src = dst
            swap(&dst, &other)
        }

        if shouldPrune {
            phases = phases.filter { activeIds.contains($0.key) }
            smoothedRates = smoothedRates.filter { activeIds.contains($0.key) }
            flashes = flashes.filter { activeIds.contains($0.key) }
            glitches = glitches.filter { activeIds.contains($0.key) }
            oneshotStates = oneshotStates.filter { activeIds.contains($0.key) }
            rdStates = rdStates.filter { activeIds.contains($0.key) }
        }

        lastOutput = src
        return src
    }

    /// Rumore 1D morbido in 0...1 (per l'Irregolarità del movimento).
    static func smoothNoise(_ x: Double) -> Double {
        func h(_ n: Double) -> Double {
            let s = sin(n * 127.1) * 43758.5453
            return s - s.rounded(.down)
        }
        let i = x.rounded(.down), f = x - i
        let w = f * f * (3 - 2 * f)
        return h(i) + (h(i + 1) - h(i)) * w
    }

    private func fillValues(_ params: [Param], _ ctx: ModContext) {
        let n = min(params.count, 16)
        for i in 0..<n { paramBuf[i] = Modulator.evaluate(params[i], ctx) }
        for i in n..<16 { paramBuf[i] = 0 }
    }

    private func clear(_ t: MTLTexture, _ cb: MTLCommandBuffer) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = t
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .store
        cb.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
    }

    private func drawTerrain(target: MTLTexture, uniforms: inout ShaderUniforms, rows: Int, _ cb: MTLCommandBuffer) {
        guard let pso = try? pipeline("gen_terrain", vertex: "vterrain", format: target.pixelFormat, blend: .terrainAdd) else { return }
        var u = uniforms
        u.extra.y = 1.0
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(pso)
        enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        if let nt = noiseTexture { enc.setVertexTexture(nt, index: 1) }
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 1026, instanceCount: rows)
        enc.endEncoding()
    }

    private func drawParticlePass(vertex: String, fragment: String, primitive: MTLPrimitiveType,
                                  target: MTLTexture, uniforms: inout ShaderUniforms, vertexCount: Int,
                                  bindNoise: Bool = false, _ cb: MTLCommandBuffer) {
        guard let pso = try? pipeline(fragment, vertex: vertex, format: target.pixelFormat, blend: .terrainAdd) else { return }
        var u = uniforms
        u.extra.y = 1.0
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(pso)
        enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        if bindNoise, let nt = noiseTexture { enc.setVertexTexture(nt, index: 1) }
        enc.drawPrimitives(type: primitive, vertexStart: 0, vertexCount: vertexCount)
        enc.endEncoding()
    }

    private func drawPlexus(target: MTLTexture, uniforms: inout ShaderUniforms,
                            nodeCount: Int, lineVerts: Int, drawLines: Bool, _ cb: MTLCommandBuffer) {
        var u = uniforms
        u.extra.y = 1.0
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        if drawLines,
           let psoL = try? pipeline("gen_plexus_lines", vertex: "vplexus_lines", format: target.pixelFormat, blend: .terrainAdd) {
            enc.setRenderPipelineState(psoL)
            enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: lineVerts)
        }
        if let psoN = try? pipeline("gen_plexus_nodes", vertex: "vplexus_nodes", format: target.pixelFormat, blend: .terrainAdd) {
            enc.setRenderPipelineState(psoN)
            enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: nodeCount)
        }
        enc.endEncoding()
    }

    private func drawSlice(_ name: String, target: MTLTexture, slice: Int, uniforms: inout ShaderUniforms,
                           tex0: MTLTexture?, _ cb: MTLCommandBuffer) {
        guard let pso = try? pipeline(name, format: target.pixelFormat) else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].slice = slice
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(pso)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        if let tex0 { enc.setFragmentTexture(tex0, index: 0) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    private func draw(_ name: String, target: MTLTexture, uniforms: inout ShaderUniforms,
                      tex0: MTLTexture?, tex1: MTLTexture?, tex2: MTLTexture? = nil, _ cb: MTLCommandBuffer) {
        guard let pso = try? pipeline(name, format: target.pixelFormat) else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(pso)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        if let tex0 { enc.setFragmentTexture(tex0, index: 0) }
        if let tex1 { enc.setFragmentTexture(tex1, index: 1) }
        if let tex2 { enc.setFragmentTexture(tex2, index: 2) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    // MARK: - Uscita

    /// Disegna la texture in una vista, adattando le proporzioni (bande nere se servono).
    func present(_ tex: MTLTexture?, in view: MTKView, cb: MTLCommandBuffer) {
        guard let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }
        if let tex, let pso = try? pipeline("present", format: view.colorPixelFormat) {
            var fit = SIMD4<Float>(Float(view.drawableSize.width), Float(view.drawableSize.height),
                                   Float(tex.width), Float(tex.height))
            enc.setRenderPipelineState(pso)
            enc.setFragmentBytes(&fit, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
        cb.present(drawable)
    }

    /// Converte la texture HDR in una texture BGRA 8 bit (per l'esportazione).
    func present(_ tex: MTLTexture, toTexture target: MTLTexture, cb: MTLCommandBuffer) {
        guard let pso = try? pipeline("present", format: target.pixelFormat) else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var fit = SIMD4<Float>(Float(target.width), Float(target.height), Float(tex.width), Float(tex.height))
        enc.setRenderPipelineState(pso)
        enc.setFragmentBytes(&fit, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.setFragmentTexture(tex, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }
}

// MARK: - Velocità delle animazioni

extension GeneratorKind {
    /// Quanto avanzano al secondo (fase, rotazione) con questi valori dei parametri.
    func phaseRates(_ v: [Float]) -> SIMD2<Double> {
        switch self {
        case .plasma: return [0.1 + Double(v[1]) * 2.0, 0]
        case .flow: return [0.02 + Double(v[1]) * 0.6, 0]
        case .stars: return [0.03 + Double(v[1]) * 0.6, (Double(v[3]) - 0.5) * 0.5]
        case .waves: return [0.2 + Double(v[1]) * 4.0, 0]
        case .grain: return [0.3 + Double(v[1]) * 6.0, 0]
        case .chrome: return [0.02 + Double(v[1]) * 0.6, 0]
        case .fibers: return [0.1 + Double(v[1]) * Double(v[1]) * 4.0, 0]
        case .contours: return [0.02 + Double(v[1]) * 0.6, 0]
        case .terrain: return [0.2 + Double(v[1]) * 5.0, 0]
        case .mist: return [0.04 + Double(v[1]) * 0.7, 0]
        case .tide: return [0.08 + Double(v[1]) * 1.4, 0]
        case .orbsphere: return [0.05 + Double(v[1]) * 1.2, 0]
        case .reactionDiffusion: return [0.1 + Double(v[1]) * 2.0, 0]
        case .plexus: return [0.08 + Double(v[1]) * 1.6, (Double(v[11]) - 0.5) * 1.1]
        case .flash: return .zero
        case .image: return [0, (Double(v[9]) - 0.5) * 1.5]
        }
    }
}

extension EffectKind {
    func phaseRates(_ v: [Float]) -> SIMD2<Double> {
        switch self {
        case .slitscan: return [Double(v[3]) * 2.4, 0]
        case .mosaic: return [Double(v[4]) * 3.5, 0]
        case .kaleido: return [0, (Double(v[1]) - 0.5) * 0.6]
        case .glitch: return [Double(v[2]) * 22.0, 0]
        default: return .zero
        }
    }
}
