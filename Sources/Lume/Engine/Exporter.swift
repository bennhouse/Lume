import Foundation
import Metal
import AVFoundation
import Accelerate
import CoreVideo

struct ResolutionPreset: Identifiable, Hashable {
    let name: String
    let w: Int
    let h: Int
    var id: String { name }

    static let hd = ResolutionPreset(name: "HD 1280×720", w: 1280, h: 720)
    static let fullHD = ResolutionPreset(name: "Full HD 1920×1080", w: 1920, h: 1080)
    static let qhd = ResolutionPreset(name: "QHD 2560×1440", w: 2560, h: 1440)
    static let uhd = ResolutionPreset(name: "4K 3840×2160", w: 3840, h: 2160)
    static let vertical = ResolutionPreset(name: "Verticale 1080×1920", w: 1080, h: 1920)
    static let feed = ResolutionPreset(name: "Feed 4:5 1080×1350", w: 1080, h: 1350)
    static let square = ResolutionPreset(name: "Quadrato 1080×1080", w: 1080, h: 1080)

    static let live: [ResolutionPreset] = [.hd, .fullHD, .qhd, .uhd]
    static let studio: [ResolutionPreset] = [.fullHD, .qhd, .uhd, .vertical, .feed, .square]
}

enum ExportCodec: String, CaseIterable, Identifiable {
    case prores = "ProRes 422"
    case proresHQ = "ProRes 422 HQ"
    case hevc = "HEVC (H.265)"
    case h264 = "H.264"
    var id: String { rawValue }
    var avCodec: AVVideoCodecType {
        switch self {
        case .prores: return .proRes422
        case .proresHQ: return .proRes422HQ
        case .hevc: return .hevc
        case .h264: return .h264
        }
    }
    var isProRes: Bool { self == .prores || self == .proresHQ }
}

struct ExportSettings {
    var resolution: ResolutionPreset = .fullHD
    var fps: Int = 30
    var codec: ExportCodec = .prores
    /// Durata in secondi quando non si usa un file audio.
    var duration: Double = 30
    var includeAudio = true
}

enum ExportError: LocalizedError {
    case audio, writer(String), metal, mux(String)
    var errorDescription: String? {
        switch self {
        case .audio: return "Non riesco a leggere il file audio."
        case .writer(let m): return "Errore durante la scrittura del video: \(m)"
        case .metal: return "Errore Metal durante il rendering."
        case .mux(let m): return "Video creato, ma non sono riuscito ad aggiungere l'audio: \(m)"
        }
    }
}

/// Esportazione fotogramma per fotogramma:
/// - Double buffering GPU/CPU: mentre la CPU copia e comprime il fotogramma i-1, la GPU calcola già il fotogramma i.
/// - Audio letto a blocchi in streaming (pochi KB di RAM anche su mix lunghi).
enum Exporter {
    static func run(project: Project, settings: ExportSettings, audioURL: URL?,
                    scenes: [SceneItem] = [], keyframes: [SceneKeyframe] = [], initialSceneID: UUID? = nil,
                    outputURL: URL, device: MTLDevice, progress: @escaping (Double) -> Void) async throws {
        let renderer = try Renderer(device: device)
        let sortedKeyframes = keyframes.sorted { $0.time < $1.time }
        let subsceneByID = Dictionary(scenes.flatMap(\.subscenes).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let firstSubBySceneID = Dictionary(scenes.compactMap { s in
            s.subscenes.first.map { (s.id, $0.id) }
        }, uniquingKeysWith: { first, _ in first })
        var activeProject = project
        var activeSubsceneID: UUID? = nil
        func applyScene(at time: Double) {
            guard !sortedKeyframes.isEmpty || initialSceneID != nil else { return }
            let target = sortedKeyframes.last(where: { $0.time <= time + 0.0001 })?.sceneID
                ?? initialSceneID.flatMap { firstSubBySceneID[$0] }
            guard let target, target != activeSubsceneID, let sub = subsceneByID[target] else { return }
            activeProject.layers = sub.layers
            activeProject.effects = sub.effects
            activeSubsceneID = target
            renderer.resetFeedback()
        }

        // 1. Audio in streaming (a blocchi da 16384 campioni invece di caricare tutto il file in RAM)
        var audioFile: AVAudioFile?
        var pcmBuf: AVAudioPCMBuffer?
        var monoBuf: [Float] = []
        var sampleRate: Double = 48000
        var totalAudioFrames: AVAudioFramePosition = 0
        var duration = settings.duration
        let useAudio = settings.includeAudio && audioURL != nil
        if useAudio, let audioURL {
            let file = try AVAudioFile(forReading: audioURL)
            sampleRate = file.processingFormat.sampleRate
            totalAudioFrames = file.length
            guard totalAudioFrames > 0, file.processingFormat.channelCount > 0 else { throw ExportError.audio }
            let chunkCap: AVAudioFrameCount = 16384
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkCap) else {
                throw ExportError.audio
            }
            audioFile = file
            pcmBuf = buf
            monoBuf = [Float](repeating: 0, count: Int(chunkCap))
            duration = Double(totalAudioFrames) / sampleRate
        }

        let fps = settings.fps
        let totalFrames = max(1, Int((duration * Double(fps)).rounded()))
        let w = settings.resolution.w
        let h = settings.resolution.h

        // 2. Writer video
        let fm = FileManager.default
        let videoURL = useAudio
            ? fm.temporaryDirectory.appendingPathComponent("lume-\(UUID().uuidString).mov")
            : outputURL
        try? fm.removeItem(at: outputURL)
        try? fm.removeItem(at: videoURL)

        let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: settings.codec.avCodec,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
        if !settings.codec.isProRes {
            let cap = settings.codec == .hevc ? 60_000_000.0 : 80_000_000.0
            let bitrate = min(Double(w * h * fps) * 0.25, cap)
            videoSettings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: Int(bitrate)]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h
            ])
        guard writer.canAdd(input) else { throw ExportError.writer("formato non supportato") }
        writer.add(input)
        guard writer.startWriting() else { throw ExportError.writer(writer.error?.localizedDescription ?? "avvio fallito") }
        writer.startSession(atSourceTime: .zero)

        // 3. Due texture di lettura alternate (double buffering GPU ↔ CPU)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let rb0 = device.makeTexture(descriptor: td),
              let rb1 = device.makeTexture(descriptor: td) else { throw ExportError.metal }
        let readbacks = [rb0, rb1]

        let analyzer = SpectrumAnalyzer()
        analyzer.tuning = project.audioTuning
        var fed: AVAudioFramePosition = 0
        let dt = 1.0 / Double(fps)
        let audioShare = useAudio ? 0.95 : 1.0

        func feedAudioUpTo(_ targetSample: AVAudioFramePosition) throws {
            guard let audioFile, let pcmBuf else { return }
            let clamped = min(totalAudioFrames, targetSample)
            while fed < clamped {
                let want = AVAudioFrameCount(min(AVAudioFramePosition(pcmBuf.frameCapacity), clamped - fed))
                pcmBuf.frameLength = 0
                try audioFile.read(into: pcmBuf, frameCount: want)
                let n = Int(pcmBuf.frameLength)
                guard n > 0, let data = pcmBuf.floatChannelData else { break }
                let ch = Int(pcmBuf.format.channelCount)
                monoBuf.withUnsafeMutableBufferPointer { sp in
                    guard let out = sp.baseAddress else { return }
                    if ch == 1 {
                        out.update(from: data[0], count: n)
                    } else {
                        vDSP_vclr(out, 1, vDSP_Length(n))
                        for c in 0..<ch { vDSP_vadd(out, 1, data[c], 1, out, 1, vDSP_Length(n)) }
                        var scale = 1 / Float(ch)
                        vDSP_vsmul(out, 1, &scale, out, 1, vDSP_Length(n))
                    }
                    analyzer.feed(UnsafeBufferPointer(rebasing: sp[0..<n]), sampleRate: sampleRate)
                }
                fed += AVAudioFramePosition(n)
            }
        }

        func writeCompleted(cb: MTLCommandBuffer, tex: MTLTexture, frameIndex: Int) async throws {
            cb.waitUntilCompleted()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { throw ExportError.writer("pool non disponibile") }
            var pbOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
            guard let pb = pbOut else { throw ExportError.writer("buffer non disponibile") }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                tex.getBytes(base, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                             from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            let time = CMTime(value: CMTimeValue(frameIndex), timescale: CMTimeScale(fps))
            guard adaptor.append(pb, withPresentationTime: time) else {
                throw ExportError.writer(writer.error?.localizedDescription ?? "append fallito")
            }
            if frameIndex % 4 == 0 { progress(Double(frameIndex) / Double(totalFrames) * audioShare) }
        }

        // 4. Fotogrammi (GPU frame i in parallelo a readback + compressione frame i-1)
        var pending: (cb: MTLCommandBuffer, tex: MTLTexture, index: Int)? = nil
        for i in 0..<totalFrames {
            if Task.isCancelled {
                pending?.cb.waitUntilCompleted()
                input.markAsFinished()
                writer.cancelWriting()
                throw CancellationError()
            }
            let t = Double(i) * dt
            applyScene(at: t)
            let features: AudioFeatures
            if useAudio && activeProject.audioSync {
                try feedAudioUpTo(AVAudioFramePosition(t * sampleRate))
                features = analyzer.read()
            } else {
                features = SyntheticAudio.features(time: t, bpm: activeProject.bpm)
            }

            let tex = readbacks[i & 1]
            guard let cb = renderer.queue.makeCommandBuffer(),
                  let out = renderer.encode(project: activeProject,
                                            input: FrameInput(time: t, dt: dt, audio: features),
                                            width: w, height: h, into: cb) else { throw ExportError.metal }
            renderer.present(out, toTexture: tex, cb: cb)
            if tex.storageMode == .managed, let blit = cb.makeBlitCommandEncoder() {
                blit.synchronize(resource: tex)
                blit.endEncoding()
            }
            cb.commit()

            if let prev = pending {
                try await writeCompleted(cb: prev.cb, tex: prev.tex, frameIndex: prev.index)
            }
            pending = (cb, tex, i)
        }
        if let last = pending {
            try await writeCompleted(cb: last.cb, tex: last.tex, frameIndex: last.index)
        }

        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ExportError.writer(writer.error?.localizedDescription ?? "chiusura fallita")
        }

        // 5. Audio
        if useAudio, let audioURL {
            defer { try? fm.removeItem(at: videoURL) }
            try await mux(video: videoURL, audio: audioURL, to: outputURL)
        }
        progress(1)
    }

    private static func mux(video: URL, audio: URL, to out: URL) async throws {
        let comp = AVMutableComposition()
        let vAsset = AVURLAsset(url: video)
        let aAsset = AVURLAsset(url: audio)
        guard let vt = try await vAsset.loadTracks(withMediaType: .video).first,
              let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ExportError.mux("traccia video mancante") }
        let vDur = try await vAsset.load(.duration)
        try cv.insertTimeRange(CMTimeRange(start: .zero, duration: vDur), of: vt, at: .zero)

        if let at = try await aAsset.loadTracks(withMediaType: .audio).first,
           let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let aDur = try await aAsset.load(.duration)
            try ca.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(vDur, aDur)), of: at, at: .zero)
        }

        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            throw ExportError.mux("sessione non disponibile")
        }
        session.outputURL = out
        session.outputFileType = .mov
        await session.export()
        guard session.status == .completed else {
            try? FileManager.default.copyItem(at: video, to: out)
            throw ExportError.mux(session.error?.localizedDescription ?? "formato audio non compatibile")
        }
    }
}
