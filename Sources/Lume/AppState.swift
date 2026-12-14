import Foundation
import SwiftUI
import AppKit
import Metal
import MetalKit
import AVFoundation
import UniformTypeIdentifiers
import Observation
import os

enum AppMode: String, CaseIterable, Identifiable {
    case live = "Live"
    case studio = "Studio"
    var id: String { rawValue }
}

enum WindowLayout: String, CaseIterable, Identifiable {
    case single = "Finestra unica"
    case split = "Controller + Output"
    var id: String { rawValue }
}

enum Selection: Equatable {
    case layer(UUID)
    case effect(UUID)
    case oneshot(UUID)
}

enum HotkeyTarget: Equatable {
    case subscene(UUID)
    case oneshot(UUID)
}

/// Valori per i misuratori, aggiornati ~20 volte al secondo.
@Observable
final class MeterModel {
    var bass: Float = 0
    var mid: Float = 0
    var high: Float = 0
    var level: Float = 0
    var beat: Float = 0
    var transient: Float = 0
    var bpm: Float = 0
    var levelDB: [Float] = [-120, -120, -120, -120]
    var rangeLo: [Float] = [-60, -60, -60, -60]
    var rangeHi: [Float] = [-12, -12, -12, -12]
    var tempoConfidence: Float = 0
    var learnProgress: Float?
    var time: Double = 0

    func update(_ f: AudioFeatures, time t: Double) {
        time = t
        bass = f.bass; mid = f.mid; high = f.high; level = f.level; beat = f.beat; transient = f.transient; bpm = f.bpm
        levelDB = f.levelDB; rangeLo = f.rangeLo; rangeHi = f.rangeHi
        tempoConfidence = f.tempoConfidence; learnProgress = f.learnProgress
    }
}

/// Contatore fps del visore: cambia una volta al secondo.
@Observable
final class FrameStats {
    private(set) var fps: Int = 0
    private(set) var fpsTarget: Int = 60
    private(set) var droppedFrames: Int = 0
    private(set) var fpsOK = true

    func setFrameStats(fps: Int, dropped: Int, ok: Bool) {
        if fps != self.fps { self.fps = fps }
        if dropped != droppedFrames { droppedFrames = dropped }
        if ok != fpsOK { fpsOK = ok }
    }

    func setTarget(_ fps: Int) {
        if fps != fpsTarget { fpsTarget = fps }
    }
}

@MainActor
@Observable
final class AppState {
    // Progetto separato per sezione: con @Observable muovere uno slider aggiorna solo i pannelli coinvolti.
    var layers: [Layer] = [] { didSet { projectChanged() } }
    var effects: [Effect] = [] { didSet { projectChanged() } }
    var bpm: Float = 120 { didSet { projectChanged() } }
    var audioSync: Bool = true { didSet { projectChanged() } }
    var audioTuning = AudioTuning() { didSet { projectChanged() } }

    var project: Project {
        get {
            Project(layers: layers, effects: effects,
                    bpm: bpm, audioSync: audioSync, audioTuning: audioTuning)
        }
        set {
            suppressChangeHooks = true
            layers = newValue.layers
            effects = newValue.effects
            bpm = newValue.bpm
            audioSync = newValue.audioSync
            audioTuning = newValue.audioTuning
            suppressChangeHooks = false
            projectChanged()
        }
    }

    // Interfaccia
    var mode: AppMode = .live { didSet { updateKeepAwake() } }
    var layout: WindowLayout = .single { didSet { updateKeepAwake() } }
    var selection: Selection?
    var errorMessage: String?

    // Live: Scene e Tracklist
    var viewer = ViewerSettings.load() {
        didSet { viewer.save(); frameStats.setTarget(viewer.fps) }
    }
    var scenes: [SceneItem] = [] { didSet { scheduleAutosave() } }
    /// Scena (contenitore) attualmente aperta e attiva per i tasti tastiera.
    var activeSceneID: UUID?
    /// Sottoscena attualmente richiamata.
    var activeSubsceneID: UUID?
    /// Master Oneshot: effetti comandati da tastiera, indipendenti dalle scene e sempre sopra a tutto.
    var oneshots: [OneshotEffect] = OneshotEffect.defaults() { didSet { scheduleAutosave() } }
    /// ID degli Oneshot attualmente in esecuzione (aggiornato solo quando cambia, zero overhead UI).
    var activeOneshotIDs: Set<UUID> = []
    /// Elemento (scena o oneshot) in attesa di assegnazione tasto tastiera (attivabile solo col mouse).
    var capturingHotkey: HotkeyTarget?
    var tracklist: [TrackItem] = [] { didSet { scheduleAutosave() } }
    var activeTrackID: UUID? { didSet { scheduleAutosave() } }
    /// Registrazione live dei keyframe di cambio scena lungo la traccia.
    var recordingKeyframes: Bool = false
    /// Comportamento a fine traccia (quando Cycle è spento): Prossima / Ferma.
    var trackEndBehavior: TrackEndBehavior = .next { didSet { scheduleAutosave() } }
    /// Cycle su segmento del brano: indipendente da `trackEndBehavior`, attivabile con tasto C o pulsante.
    var cycleEnabled: Bool = false {
        didSet {
            syncCycleToAudio()
            scheduleAutosave()
        }
    }
    private var fallbackCycleStart: Double = 0.0
    private var fallbackCycleEnd: Double = 1.0

    /// Pausa (barra spaziatrice): il visore rallenta morbido fino a fermarsi su un fotogramma.
    private(set) var paused = false

    // Audio
    var audioSource: AudioInput.Source = .none
    var audioFileURL: URL?
    var audioFileDuration: Double?
    var isPlaying = false

    // Studio
    var export = ExportSettings()
    var exportProgress: Double? { didSet { updateKeepAwake() } }

    @ObservationIgnored let meters = MeterModel()
    @ObservationIgnored let frameStats = FrameStats()
    @ObservationIgnored private(set) var renderer: Renderer?
    @ObservationIgnored private let audio = AudioInput()
    @ObservationIgnored weak var outputWindow: NSWindow?

    @ObservationIgnored private var suppressChangeHooks = false
    @ObservationIgnored private var autosaveWork: DispatchWorkItem?
    @ObservationIgnored private var stillRefreshPending = false
    @ObservationIgnored private let inFlightLock = OSAllocatedUnfairLock(initialState: 0)
    @ObservationIgnored private var lastTrackPos: Double?
    @ObservationIgnored private var justCancelledCapture: HotkeyTarget?
    @ObservationIgnored private var heldOneshotKeyCodes: [UInt16: UUID] = [:]

    @ObservationIgnored private var clock: Double = 0
    @ObservationIgnored private var ramp: Double = 1
    @ObservationIgnored private(set) var frozen = false
    @ObservationIgnored private var pausedAudioFile = false
    @ObservationIgnored private var stillFrames = 0
    @ObservationIgnored private var lastFeatures = AudioFeatures()
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var keyUpMonitor: Any?
    @ObservationIgnored private var clickMonitor: Any?
    @ObservationIgnored private var lastRender: CFTimeInterval = 0
    @ObservationIgnored private var lastMeterPush: CFTimeInterval = 0
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var fpsCount = 0
    @ObservationIgnored private var fpsWindowStart: CFTimeInterval = 0
    @ObservationIgnored private var droppedInWindow = 0
    @ObservationIgnored private var lastDropAt: CFTimeInterval = -10
    @ObservationIgnored private var keepAwake: NSObjectProtocol?
    @ObservationIgnored private var keepAwakeSignature = -1
    @ObservationIgnored private var lastAudioRestart: CFTimeInterval = 0

    init() {
        let demo = Project.demo()
        suppressChangeHooks = true
        layers = demo.layers
        effects = demo.effects
        bpm = demo.bpm
        audioSync = demo.audioSync
        audioTuning = demo.audioTuning
        suppressChangeHooks = false

        guard let device = MTLCreateSystemDefaultDevice() else {
            errorMessage = "Metal non è disponibile su questo Mac."
            return
        }
        do {
            renderer = try Renderer(device: device)
        } catch {
            errorMessage = error.localizedDescription
        }
        restoreSession()
        frameStats.setTarget(viewer.fps)
        if let first = layers.first { selection = .layer(first.id) }

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseAllHeldOneshots() }
        }

        audio.onConfigurationChange = { [weak self] in
            Task { @MainActor in self?.audioConfigurationChanged() }
        }
        audio.onTrackEnded = { [weak self] in
            Task { @MainActor in self?.handleTrackEnded() }
        }
        updateKeepAwake()

        // Scorciatoie globali:
        // - Se è attiva la cattura col mouse per assegnare un tasto (scena o oneshot), la tastiera imposta quel tasto.
        // - Altrimenti (fuori dai campi di testo): Esc chiude il testo, Spazio = pausa, C = Cycle,
        //   oppure comanda un master Oneshot o richiama la scena collegata al tasto premuto.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let keyCode = e.keyCode
            let isRepeat = e.isARepeat
            if let self, let target = MainActor.assumeIsolated({ self.capturingHotkey }) {
                let hasMods = !e.modifierFlags.intersection([.command, .option, .control]).isEmpty
                let ch = Self.normalizedHotkey(from: e)
                MainActor.assumeIsolated {
                    self.handleHotkeyCapture(keyCode: keyCode, hasMods: hasMods, char: ch, for: target)
                }
                return nil
            }
            if keyCode == 53, let w = e.window, w.firstResponder is NSText {
                w.makeFirstResponder(nil)
                return nil
            }
            guard e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  !(e.window?.firstResponder is NSText) else { return e }
            if keyCode == 49 {
                if !isRepeat { MainActor.assumeIsolated { self?.togglePause() } }
                return nil
            }
            if keyCode == 8 {
                if !isRepeat { MainActor.assumeIsolated { self?.toggleCycle() } }
                return nil
            }
            if let ch = Self.normalizedHotkey(from: e) {
                let matched = MainActor.assumeIsolated { () -> Bool in
                    guard let self else { return false }
                    if let o = self.oneshots.first(where: { $0.enabled && $0.hotkey == ch }) {
                        if !isRepeat {
                            self.pressOneshot(o.id)
                            if o.trigger == .hold { self.heldOneshotKeyCodes[keyCode] = o.id }
                        }
                        return true
                    }
                    if let sub = self.activeSubscenes.first(where: { $0.hotkey == ch }) {
                        if !isRepeat { self.recallSubscene(sub.id, record: true) }
                        return true
                    }
                    return false
                }
                if matched { return nil }
            }
            return e
        }
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] e in
            let keyCode = e.keyCode
            let ch = Self.normalizedHotkey(from: e)
            MainActor.assumeIsolated {
                guard let self else { return }
                if let oid = self.heldOneshotKeyCodes.removeValue(forKey: keyCode) {
                    self.releaseOneshot(oid)
                } else if let ch, let o = self.oneshots.first(where: { $0.hotkey == ch && $0.trigger == .hold }) {
                    self.releaseOneshot(o.id)
                }
            }
            return e
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            MainActor.assumeIsolated {
                if let self, let target = self.capturingHotkey {
                    self.justCancelledCapture = target
                    self.capturingHotkey = nil
                    DispatchQueue.main.async { self.justCancelledCapture = nil }
                }
            }
            guard let w = e.window, let editor = w.firstResponder as? NSTextView, editor.isFieldEditor,
                  let field = editor.delegate as? NSView else { return e }
            let p = field.convert(e.locationInWindow, from: nil)
            if !field.bounds.contains(p) { w.makeFirstResponder(nil) }
            return e
        }
    }

    private func projectChanged() {
        guard !suppressChangeHooks else { return }
        scheduleAutosave()
        if frozen, !stillRefreshPending {
            stillRefreshPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.stillRefreshPending = false
                self.refreshStill()
            }
        }
    }

    private func scheduleAutosave() {
        guard !suppressChangeHooks else { return }
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// Doppio clic su un cursore: il parametro torna al valore iniziale; se fa girare l'immagine, la raddrizza.
    func resetRotation(_ id: UUID) {
        renderer?.resetRotation(id)
        refreshStill()
    }

    /// Risemina la simulazione chimica di un livello Reazione-Diffusione.
    func resetReactionDiffusion(_ id: UUID) {
        renderer?.resetReactionDiffusion(id)
        refreshStill()
    }

    // MARK: - Pausa

    nonisolated static let resumeNotification = Notification.Name("LumeResume")
    nonisolated static let redrawNotification = Notification.Name("LumeRedraw")
    private static let rampSeconds = 0.9

    func togglePause() {
        paused.toggle()
        if paused {
            if audioSource == .file, audio.isPlaying {
                audio.togglePlay()
                isPlaying = audio.isPlaying
                pausedAudioFile = true
            }
        } else {
            if pausedAudioFile, audioSource == .file, !audio.isPlaying {
                audio.togglePlay()
                isPlaying = audio.isPlaying
            }
            resumeFromPause()
        }
    }

    /// Disattiva la pausa dei visual (chiamato ogni volta che parte una traccia, finché l'utente non la riattiva).
    private func ensureUnpaused() {
        pausedAudioFile = false
        guard paused else { return }
        paused = false
        resumeFromPause()
    }

    private func resumeFromPause() {
        pausedAudioFile = false
        if frozen {
            frozen = false
            lastRender = 0
            nextFrameAt = 0
            fpsWindowStart = 0
            fpsCount = 0
            lastDropAt = -10
            NotificationCenter.default.post(name: Self.resumeNotification, object: nil)
        }
    }

    /// Ricalcola il fotogramma fermo con i parametri nuovi, senza far avanzare il tempo.
    private func refreshStill() {
        guard frozen, let renderer, let cb = renderer.queue.makeCommandBuffer() else { return }
        let size = renderSize
        renderer.encode(project: project, oneshots: oneshots,
                        input: FrameInput(time: clock, dt: 0, audio: lastFeatures, speed: 0, realDt: 0),
                        width: size.w, height: size.h, into: cb)
        cb.commit()
        frameSerial &+= 1
        NotificationCenter.default.post(name: Self.redrawNotification, object: nil)
    }

    // MARK: - Schermo sempre acceso

    private func updateKeepAwake() {
        let live = mode == .live || layout == .split
        let exporting = exportProgress != nil
        let needed = live || exporting
        let signature = (live ? 2 : 0) + (exporting ? 1 : 0)
        if signature == keepAwakeSignature { return }
        keepAwakeSignature = signature
        if let keepAwake { ProcessInfo.processInfo.endActivity(keepAwake) }
        keepAwake = nil
        if needed {
            var options: ProcessInfo.ActivityOptions = [.userInitiated, .idleSystemSleepDisabled]
            if live { options.insert(.idleDisplaySleepDisabled) }
            keepAwake = ProcessInfo.processInfo.beginActivity(options: options, reason: "Lume sta mostrando o esportando visual")
        }
    }

    // MARK: - Rendering

    var renderSize: (w: Int, h: Int) { viewer.size }

    func viewerFromExport() {
        let r = export.resolution
        viewer.aspect = ViewerAspect.allCases.min(by: {
            abs($0.ratio - Double(r.w) / Double(r.h)) < abs($1.ratio - Double(r.w) / Double(r.h))
        }) ?? .wide
        viewer.quality = ViewerQuality.allCases.min(by: {
            abs($0.rawValue - min(r.w, r.h)) < abs($1.rawValue - min(r.w, r.h))
        }) ?? .fullHD
        viewer.fps = export.fps
    }

    @ObservationIgnored private(set) var frameSerial = 0
    @ObservationIgnored private var nextFrameAt: CFTimeInterval = 0

    @discardableResult
    func advanceFrame(now: CFTimeInterval, refresh: CFTimeInterval) -> Int {
        if frozen { return frameSerial }
        let frameTime = 1.0 / Double(max(viewer.fps, 1))
        guard now >= nextFrameAt - refresh * 0.5 else { return frameSerial }
        let late = nextFrameAt == 0 ? 0 : now - nextFrameAt
        if nextFrameAt == 0 || late > frameTime * 2 {
            if nextFrameAt != 0 {
                droppedInWindow += Int(late / frameTime)
                lastDropAt = now
            }
            nextFrameAt = now + frameTime
        } else {
            if late > frameTime * 0.75 {
                droppedInWindow += 1
                lastDropAt = now
            }
            nextFrameAt += frameTime
        }
        if renderFrame(now: now, frameTime: frameTime) {
            frameSerial &+= 1
        }
        return frameSerial
    }

    private func renderFrame(now: CFTimeInterval, frameTime: Double) -> Bool {
        guard let renderer else { return false }
        let acquired = inFlightLock.withLock { count -> Bool in
            if count >= 2 { return false }
            count += 1
            return true
        }
        if !acquired {
            droppedInWindow += 1
            lastDropAt = now
            return false
        }

        let realDt = lastRender == 0 ? frameTime : min(now - lastRender, 0.1)
        lastRender = now
        let step = realDt / Self.rampSeconds
        ramp = paused ? max(0, ramp - step) : min(1, ramp + step)
        let speed = ramp * ramp * (3 - 2 * ramp)
        let dt = realDt * speed
        clock += dt
        let t = clock

        let features: AudioFeatures
        if audioSync && audioSource != .none {
            features = audio.analyze(tuning: audioTuning)
            if let learned = features.learned { applyLearned(learned) }
        } else {
            features = SyntheticAudio.features(time: t, bpm: bpm)
        }
        checkTrackKeyframes()
        lastFeatures = features
        if paused && ramp <= 0 {
            stillFrames += 1
            if stillFrames > Int(1.6 / frameTime) { frozen = true; stillFrames = 0 }
        } else {
            stillFrames = 0
        }

        guard let cb = renderer.queue.makeCommandBuffer() else {
            inFlightLock.withLock { $0 -= 1 }
            return false
        }
        let lock = inFlightLock
        cb.addCompletedHandler { _ in lock.withLock { $0 -= 1 } }
        let size = renderSize
        renderer.encode(project: project, oneshots: oneshots,
                        input: FrameInput(time: t, dt: dt, audio: features, speed: speed, realDt: realDt),
                        width: size.w, height: size.h, into: cb)
        cb.commit()
        let activeOS = renderer.activeOneshotIDs
        if activeOS != activeOneshotIDs { activeOneshotIDs = activeOS }

        fpsCount += 1
        if now - fpsWindowStart >= 1 {
            let fps = fpsWindowStart == 0 ? 0 : Int((Double(fpsCount) / (now - fpsWindowStart)).rounded())
            frameStats.setFrameStats(fps: fps, dropped: droppedInWindow,
                                     ok: now - lastDropAt > 2 && (fps == 0 || fps >= viewer.fps - 1))
            fpsCount = 0
            droppedInWindow = 0
            fpsWindowStart = now
        }

        if now - lastMeterPush > 0.05 {
            meters.update(features, time: t)
            lastMeterPush = now
        }
        return true
    }

    func drawFrame(in view: MTKView, isOutput: Bool) {
        guard let renderer, let cb = renderer.queue.makeCommandBuffer() else { return }
        renderer.present(renderer.lastOutput, in: view, cb: cb)
        cb.commit()
    }

    // MARK: - Ascolto

    func learnAudioRanges(seconds: Double = 8) {
        audio.startLearning(seconds: seconds)
    }

    private func applyLearned(_ ranges: [(Float, Float)]) {
        for (i, r) in ranges.enumerated() where i < audioTuning.bands.count {
            audioTuning.bands[i].auto = false
            audioTuning.bands[i].floorDB = r.0
            audioTuning.bands[i].ceilDB = r.1
        }
    }

    func restartTimeline() {
        clock = 0
        lastRender = 0
        lastTrackPos = nil
        renderer?.resetFeedback()
        renderer?.resetPhases()
        audio.restart()
        isPlaying = audio.isPlaying
        if isPlaying { ensureUnpaused() }
        if audioSource == .file {
            let startT = cycleEnabled ? cycleRange.0 * (audio.duration ?? 0) : 0
            applyKeyframeScene(at: startT)
            lastTrackPos = startT
        }
    }

    // MARK: - Livelli ed effetti

    func addLayer(_ kind: GeneratorKind) {
        var l = Layer(kind: kind, blend: layers.isEmpty || kind == .image ? .normal : .add)
        l.hue.value = kind == .orbsphere ? 0.42 : Float.random(in: 0...1)
        layers.append(l)
        selection = .layer(l.id)
        if kind == .image { chooseImage(for: l.id) }
    }

    func chooseImage(for id: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let b = layerBinding(id) else { return }
        b.wrappedValue.imagePath = url.path
    }

    func addEffect(_ kind: EffectKind) {
        let e = Effect(kind: kind)
        effects.append(e)
        selection = .effect(e.id)
    }

    func removeLayer(_ id: UUID) {
        layers.removeAll { $0.id == id }
        if selection == .layer(id) { selection = layers.last.map { .layer($0.id) } }
    }

    func removeEffect(_ id: UUID) {
        effects.removeAll { $0.id == id }
        if selection == .effect(id) { selection = nil }
    }

    func duplicateLayer(_ id: UUID) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        var copy = layers[i]
        copy.id = UUID()
        copy.opacity.id = UUID()
        copy.hue.id = UUID()
        for k in copy.params.indices { copy.params[k].id = UUID() }
        layers.insert(copy, at: i + 1)
        selection = .layer(copy.id)
    }

    func moveLayer(_ id: UUID, by delta: Int) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard layers.indices.contains(j) else { return }
        layers.swapAt(i, j)
    }

    func moveEffect(_ id: UUID, by delta: Int) {
        guard let i = effects.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard effects.indices.contains(j) else { return }
        effects.swapAt(i, j)
    }

    func layerBinding(_ id: UUID) -> Binding<Layer>? {
        guard let start = layers.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.layers.first(where: { $0.id == id }) ?? start },
            set: { [weak self] nv in
                guard let self, let i = self.layers.firstIndex(where: { $0.id == id }) else { return }
                self.layers[i] = nv
            })
    }

    func effectBinding(_ id: UUID) -> Binding<Effect>? {
        guard let start = effects.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.effects.first(where: { $0.id == id }) ?? start },
            set: { [weak self] nv in
                guard let self, let i = self.effects.firstIndex(where: { $0.id == id }) else { return }
                self.effects[i] = nv
            })
    }

    // MARK: - Master Oneshot (da tastiera, sempre sopra a tutto)

    func addOneshot(_ kind: OneshotKind) {
        let o = OneshotEffect(kind: kind)
        oneshots.append(o)
        selection = .oneshot(o.id)
    }

    func removeOneshot(_ id: UUID) {
        renderer?.stopOneshot(id)
        oneshots.removeAll { $0.id == id }
        activeOneshotIDs.remove(id)
        if capturingHotkey == .oneshot(id) { capturingHotkey = nil }
        if selection == .oneshot(id) { selection = oneshots.last.map { .oneshot($0.id) } }
    }

    func duplicateOneshot(_ id: UUID) {
        guard let i = oneshots.firstIndex(where: { $0.id == id }) else { return }
        var copy = oneshots[i]
        copy.id = UUID()
        copy.hotkey = nil
        copy.opacity.id = UUID()
        copy.hue.id = UUID()
        for k in copy.params.indices { copy.params[k].id = UUID() }
        oneshots.insert(copy, at: i + 1)
        selection = .oneshot(copy.id)
    }

    func moveOneshot(_ id: UUID, by delta: Int) {
        guard let i = oneshots.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard oneshots.indices.contains(j) else { return }
        oneshots.swapAt(i, j)
    }

    func oneshotBinding(_ id: UUID) -> Binding<OneshotEffect>? {
        guard let start = oneshots.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.oneshots.first(where: { $0.id == id }) ?? start },
            set: { [weak self] nv in
                guard let self, let i = self.oneshots.firstIndex(where: { $0.id == id }) else { return }
                if !nv.enabled { self.renderer?.stopOneshot(id) }
                self.oneshots[i] = nv
            })
    }

    func pressOneshot(_ id: UUID) {
        guard let item = oneshots.first(where: { $0.id == id }), item.enabled else { return }
        renderer?.pressOneshot(item)
        if let active = renderer?.activeOneshotIDs, active != activeOneshotIDs {
            activeOneshotIDs = active
        }
    }

    func releaseOneshot(_ id: UUID) {
        guard let item = oneshots.first(where: { $0.id == id }) else { return }
        renderer?.releaseOneshot(id, kind: item.kind, trigger: item.trigger)
        if let active = renderer?.activeOneshotIDs, active != activeOneshotIDs {
            activeOneshotIDs = active
        }
    }

    func releaseAllHeldOneshots() {
        heldOneshotKeyCodes.removeAll()
        let kinds = Dictionary(uniqueKeysWithValues: oneshots.map { ($0.id, $0.kind) })
        renderer?.releaseAllHeldOneshots(kinds: kinds)
        if let active = renderer?.activeOneshotIDs, active != activeOneshotIDs {
            activeOneshotIDs = active
        }
    }

    func randomizeSelected() {
        switch selection {
        case .layer(let id):
            guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
            let defs = layers[i].kind.paramDefs
            for k in layers[i].params.indices { layers[i].params[k].value = randomValue(defs, k) }
            layers[i].hue.value = Float.random(in: 0...1)
        case .effect(let id):
            guard let i = effects.firstIndex(where: { $0.id == id }) else { return }
            let defs = effects[i].kind.paramDefs
            for k in effects[i].params.indices { effects[i].params[k].value = randomValue(defs, k) }
        case .oneshot(let id):
            guard let i = oneshots.firstIndex(where: { $0.id == id }) else { return }
            let defs = oneshots[i].kind.paramDefs
            for k in oneshots[i].params.indices { oneshots[i].params[k].value = randomValue(defs, k) }
            if oneshots[i].kind.usesHue { oneshots[i].hue.value = Float.random(in: 0...1) }
        case nil:
            break
        }
    }

    private func randomValue(_ defs: [ParamDef], _ k: Int) -> Float {
        if k < defs.count, case .choice(let options) = defs[k].scale.kind {
            return ParamScale.choiceValue(Int.random(in: 0..<options.count), of: options.count)
        }
        return Float.random(in: 0.1...0.9)
    }

    // MARK: - Scene (contenitori) e Sottoscene (Live)

    var activeScene: SceneItem? {
        if let id = activeSceneID, let s = scenes.first(where: { $0.id == id }) { return s }
        return scenes.first
    }

    var activeSubscenes: [SubsceneItem] {
        activeScene?.subscenes ?? []
    }

    private func locateSubscene(_ id: UUID) -> (sceneIndex: Int, subIndex: Int)? {
        for si in scenes.indices {
            if let subi = scenes[si].subscenes.firstIndex(where: { $0.id == id }) {
                return (si, subi)
            }
        }
        return nil
    }

    @discardableResult
    func createScene(name: String? = nil, withCurrentAsFirst: Bool = false) -> SceneItem {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let finalName = trimmed.isEmpty ? "Scena \(scenes.count + 1)" : trimmed
        let initialSubs: [SubsceneItem] = withCurrentAsFirst
            ? [SubsceneItem(name: "Sottoscena 1", layers: layers, effects: effects)]
            : []
        let item = SceneItem(name: finalName, subscenes: initialSubs)
        scenes.append(item)
        activeSceneID = item.id
        if let firstSub = initialSubs.first { activeSubsceneID = firstSub.id }
        return item
    }

    func selectScene(_ id: UUID, recallFirst: Bool = false) {
        guard let s = scenes.first(where: { $0.id == id }) else { return }
        activeSceneID = s.id
        if recallFirst, let first = s.subscenes.first {
            recallSubscene(first.id, record: false)
        }
    }

    @discardableResult
    func saveNewSubscene(name: String? = nil, into sceneID: UUID? = nil) -> SubsceneItem {
        let targetSceneID: UUID
        if let sid = sceneID, scenes.contains(where: { $0.id == sid }) {
            targetSceneID = sid
        } else if let cur = activeScene {
            targetSceneID = cur.id
        } else {
            let created = SceneItem(name: "Scena 1", subscenes: [])
            scenes.append(created)
            targetSceneID = created.id
        }
        guard let si = scenes.firstIndex(where: { $0.id == targetSceneID }) else {
            return SubsceneItem(name: "Sottoscena 1", layers: layers, effects: effects)
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let finalName = trimmed.isEmpty ? "Sottoscena \(scenes[si].subscenes.count + 1)" : trimmed
        let sub = SubsceneItem(name: finalName, layers: layers, effects: effects)
        scenes[si].subscenes.append(sub)
        activeSceneID = scenes[si].id
        activeSubsceneID = sub.id
        return sub
    }

    /// Richiama una sottoscena: cambia livelli ed effetti ma lascia BPM, ascolto e Oneshot dove sono.
    /// Se è attiva la registrazione live dei keyframe sulla traccia, salva anche un keyframe all'istante corrente.
    func recallSubscene(_ id: UUID, record: Bool = true) {
        guard let loc = locateSubscene(id) else { return }
        let scene = scenes[loc.sceneIndex]
        let sub = scene.subscenes[loc.subIndex]
        layers = sub.layers
        effects = sub.effects
        activeSceneID = scene.id
        activeSubsceneID = sub.id
        renderer?.resetFeedback()
        selection = layers.last.map { .layer($0.id) }
        if record, recordingKeyframes, audioSource == .file, activeTrackIndex != nil {
            let t = audio.position ?? 0
            upsertKeyframe(time: t, subsceneID: sub.id, mergeWindow: 0.25)
            lastTrackPos = t
        }
    }

    func recallSubscene(at index: Int) {
        let subs = activeSubscenes
        guard subs.indices.contains(index) else { return }
        recallSubscene(subs[index].id, record: true)
    }

    func overwriteSubscene(_ id: UUID) {
        guard let loc = locateSubscene(id) else { return }
        scenes[loc.sceneIndex].subscenes[loc.subIndex].layers = layers
        scenes[loc.sceneIndex].subscenes[loc.subIndex].effects = effects
        activeSceneID = scenes[loc.sceneIndex].id
        activeSubsceneID = id
    }

    func renameSubscene(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let loc = locateSubscene(id) else { return }
        scenes[loc.sceneIndex].subscenes[loc.subIndex].name = trimmed
    }

    func duplicateSubscene(_ id: UUID) {
        guard let loc = locateSubscene(id) else { return }
        let orig = scenes[loc.sceneIndex].subscenes[loc.subIndex]
        let copy = SubsceneItem(name: "\(orig.name) copia", layers: orig.layers, effects: orig.effects)
        scenes[loc.sceneIndex].subscenes.insert(copy, at: loc.subIndex + 1)
    }

    func moveSubscene(_ id: UUID, by delta: Int) {
        guard let loc = locateSubscene(id) else { return }
        let j = loc.subIndex + delta
        guard scenes[loc.sceneIndex].subscenes.indices.contains(j) else { return }
        scenes[loc.sceneIndex].subscenes.swapAt(loc.subIndex, j)
    }

    func moveSubscene(_ id: UUID, toScene targetSceneID: UUID) {
        guard let loc = locateSubscene(id),
              let dstIndex = scenes.firstIndex(where: { $0.id == targetSceneID }),
              loc.sceneIndex != dstIndex else { return }
        var sub = scenes[loc.sceneIndex].subscenes.remove(at: loc.subIndex)
        // Evita collisione di tasto dentro la scena di destinazione.
        if let hk = sub.hotkey, scenes[dstIndex].subscenes.contains(where: { $0.hotkey == hk }) {
            sub.hotkey = nil
        }
        scenes[dstIndex].subscenes.append(sub)
        if activeSubsceneID == sub.id { activeSceneID = targetSceneID }
    }

    func deleteSubscene(_ id: UUID) {
        guard let loc = locateSubscene(id) else { return }
        scenes[loc.sceneIndex].subscenes.remove(at: loc.subIndex)
        if activeSubsceneID == id { activeSubsceneID = nil }
        if capturingHotkey == .subscene(id) { capturingHotkey = nil }
        for i in tracklist.indices {
            tracklist[i].keyframes.removeAll { $0.sceneID == id }
        }
    }

    // MARK: - Tasti tastiera di Sottoscene e Oneshot (modificabili solo interagendo col mouse)

    func toggleHotkeyCapture(for target: HotkeyTarget) {
        if justCancelledCapture == target {
            justCancelledCapture = nil
            return
        }
        capturingHotkey = (capturingHotkey == target) ? nil : target
    }

    func beginHotkeyCapture(for target: HotkeyTarget) {
        justCancelledCapture = nil
        capturingHotkey = target
    }

    func setSubsceneHotkey(_ subID: UUID, key: String?) {
        let normalized = key?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let finalKey = (normalized?.isEmpty == false) ? normalized : nil
        guard let loc = locateSubscene(subID) else { return }
        if let finalKey {
            // Unico dentro la stessa Scena (altre Scene possono riusare lo stesso tasto) e libero dagli Oneshot master.
            for j in scenes[loc.sceneIndex].subscenes.indices
                where scenes[loc.sceneIndex].subscenes[j].id != subID && scenes[loc.sceneIndex].subscenes[j].hotkey == finalKey {
                scenes[loc.sceneIndex].subscenes[j].hotkey = nil
            }
            for i in oneshots.indices where oneshots[i].hotkey == finalKey {
                oneshots[i].hotkey = nil
            }
        }
        scenes[loc.sceneIndex].subscenes[loc.subIndex].hotkey = finalKey
    }

    func setOneshotHotkey(_ oneshotID: UUID, key: String?) {
        let normalized = key?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let finalKey = (normalized?.isEmpty == false) ? normalized : nil
        if let finalKey {
            // Gli Oneshot sono master globali: liberano il tasto sia dagli altri Oneshot sia dalle sottoscene.
            for i in oneshots.indices where oneshots[i].id != oneshotID && oneshots[i].hotkey == finalKey {
                oneshots[i].hotkey = nil
            }
            for si in scenes.indices {
                for j in scenes[si].subscenes.indices where scenes[si].subscenes[j].hotkey == finalKey {
                    scenes[si].subscenes[j].hotkey = nil
                }
            }
        }
        if let i = oneshots.firstIndex(where: { $0.id == oneshotID }) {
            oneshots[i].hotkey = finalKey
        }
    }

    private static func normalizedHotkey(from event: NSEvent) -> String? {
        guard let chars = event.charactersIgnoringModifiers, chars.count == 1,
              let scalar = chars.unicodeScalars.first else { return nil }
        if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
            return nil
        }
        if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return nil }
        return chars.uppercased()
    }

    private func handleHotkeyCapture(keyCode: UInt16, hasMods: Bool, char: String?, for target: HotkeyTarget) {
        if keyCode == 53 {
            capturingHotkey = nil
            return
        }
        if keyCode == 51 || keyCode == 117 {
            switch target {
            case .subscene(let id): setSubsceneHotkey(id, key: nil)
            case .oneshot(let id): setOneshotHotkey(id, key: nil)
            }
            capturingHotkey = nil
            return
        }
        guard !hasMods, let ch = char, ch != "C" else {
            NSSound.beep()
            return
        }
        switch target {
        case .subscene(let id): setSubsceneHotkey(id, key: ch)
        case .oneshot(let id): setOneshotHotkey(id, key: ch)
        }
        capturingHotkey = nil
    }

    func renameScene(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = scenes.firstIndex(where: { $0.id == id }) else { return }
        scenes[i].name = trimmed
    }

    func duplicateScene(_ id: UUID) {
        guard let i = scenes.firstIndex(where: { $0.id == id }) else { return }
        let orig = scenes[i]
        let copiedSubs = orig.subscenes.map {
            SubsceneItem(name: $0.name, layers: $0.layers, effects: $0.effects, hotkey: $0.hotkey)
        }
        let copy = SceneItem(name: "\(orig.name) copia", subscenes: copiedSubs)
        scenes.insert(copy, at: i + 1)
        activeSceneID = copy.id
    }

    func moveScene(_ id: UUID, by delta: Int) {
        guard let i = scenes.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard scenes.indices.contains(j) else { return }
        scenes.swapAt(i, j)
    }

    func deleteScene(_ id: UUID) {
        guard let idx = scenes.firstIndex(where: { $0.id == id }) else { return }
        let removedSubIDs = Set(scenes[idx].subscenes.map(\.id))
        scenes.remove(at: idx)
        if activeSceneID == id {
            activeSceneID = scenes.isEmpty ? nil : scenes[min(idx, scenes.count - 1)].id
        }
        if let activeSub = activeSubsceneID, removedSubIDs.contains(activeSub) {
            activeSubsceneID = nil
        }
        if case .subscene(let cid) = capturingHotkey, removedSubIDs.contains(cid) {
            capturingHotkey = nil
        }
        for i in tracklist.indices {
            if tracklist[i].sceneID == id { tracklist[i].sceneID = nil }
            tracklist[i].keyframes.removeAll { removedSubIDs.contains($0.sceneID) }
        }
    }

    func sceneName(for id: UUID?) -> String? {
        guard let id else { return nil }
        return scenes.first(where: { $0.id == id })?.name
    }

    func subsceneName(for id: UUID?) -> String? {
        guard let id, let loc = locateSubscene(id) else { return nil }
        return scenes[loc.sceneIndex].subscenes[loc.subIndex].name
    }

    func subsceneDisplayLabel(for subID: UUID, relativeTo sceneID: UUID?) -> String {
        guard let loc = locateSubscene(subID) else { return "Sottoscena" }
        let sc = scenes[loc.sceneIndex]
        let sub = sc.subscenes[loc.subIndex]
        if let sceneID, sc.id != sceneID {
            return "\(sc.name) · \(sub.name)"
        }
        return sub.name
    }

    func linkedTrackCount(for sceneID: UUID) -> Int {
        tracklist.filter { $0.sceneID == sceneID }.count
    }

    func linkedTrackTitles(for sceneID: UUID) -> [String] {
        tracklist.filter { $0.sceneID == sceneID }.map(\.title)
    }

    // MARK: - Tracklist e Player

    var activeTrack: TrackItem? {
        guard let id = activeTrackID else { return nil }
        return tracklist.first(where: { $0.id == id })
    }

    var activeTrackIndex: Int? {
        guard let id = activeTrackID else { return nil }
        return tracklist.firstIndex(where: { $0.id == id })
    }

    var cycleRange: (Double, Double) {
        if let t = activeTrack { return (t.cycleStart, t.cycleEnd) }
        return (fallbackCycleStart, fallbackCycleEnd)
    }

    func toggleCycle() {
        cycleEnabled.toggle()
    }

    func setCycleRange(start: Double, end: Double, enable: Bool? = nil) {
        let s = min(max(start, 0.0), 0.98)
        let e = min(max(end, s + 0.02), 1.0)
        if let idx = activeTrackIndex {
            tracklist[idx].cycleStart = s
            tracklist[idx].cycleEnd = e
        } else {
            fallbackCycleStart = s
            fallbackCycleEnd = e
        }
        if let enable {
            cycleEnabled = enable
        } else {
            syncCycleToAudio()
        }
    }

    func resetCycleRange() {
        setCycleRange(start: 0.0, end: 1.0)
    }

    private func syncCycleToAudio() {
        let (s, e) = cycleRange
        audio.setCycle(enabled: cycleEnabled, start: s, end: e)
    }

    func addTracks() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        addTracks(urls: panel.urls)
    }

    func addTracks(urls: [URL]) {
        var added: [TrackItem] = []
        for url in urls {
            let dur: Double? = (try? AVAudioFile(forReading: url)).map {
                Double($0.length) / max($0.processingFormat.sampleRate, 1)
            }
            let title = url.deletingPathExtension().lastPathComponent
            let item = TrackItem(filePath: url.path, title: title, duration: dur)
            tracklist.append(item)
            added.append(item)
        }
        if let first = added.first, activeTrackID == nil || audioSource != .file {
            selectTrack(first.id, autoPlay: true)
        }
    }

    // MARK: - Keyframe sottoscene sulla traccia

    var activeTrackKeyframes: [SceneKeyframe] {
        activeTrack?.keyframes ?? []
    }

    /// Scena preferita per i keyframe della traccia corrente (quella collegata alla traccia, o quella aperta).
    var activeTrackPreferredScene: SceneItem? {
        if let sid = activeTrack?.sceneID, let s = scenes.first(where: { $0.id == sid }) { return s }
        return activeScene
    }

    func addKeyframeAtCurrentTime(subsceneID: UUID? = nil) {
        guard activeTrackIndex != nil else { return }
        let targetSubID: UUID
        if let subsceneID {
            targetSubID = subsceneID
        } else if let curSub = activeSubsceneID, locateSubscene(curSub) != nil {
            targetSubID = curSub
        } else if let firstLinked = activeTrackPreferredScene?.subscenes.first?.id {
            targetSubID = firstLinked
        } else {
            targetSubID = saveNewSubscene(into: activeTrack?.sceneID).id
        }
        let t = audio.position ?? 0
        upsertKeyframe(time: t, subsceneID: targetSubID, mergeWindow: 0.2)
    }

    func addKeyframe(at time: Double, subsceneID: UUID) {
        upsertKeyframe(time: time, subsceneID: subsceneID, mergeWindow: 0.15)
    }

    func upsertKeyframe(time: Double, subsceneID: UUID, mergeWindow: Double = 0.25) {
        guard let idx = activeTrackIndex else { return }
        let dur = audio.duration ?? tracklist[idx].duration ?? max(time, 0)
        let clamped = min(max(time, 0), max(dur, 0))
        if let existing = tracklist[idx].keyframes.firstIndex(where: { abs($0.time - clamped) <= mergeWindow }) {
            tracklist[idx].keyframes[existing].time = clamped
            tracklist[idx].keyframes[existing].sceneID = subsceneID
        } else {
            tracklist[idx].keyframes.append(SceneKeyframe(time: clamped, sceneID: subsceneID))
        }
        tracklist[idx].keyframes.sort { $0.time < $1.time }
    }

    func moveKeyframe(_ id: UUID, to time: Double) {
        guard let idx = activeTrackIndex,
              let ki = tracklist[idx].keyframes.firstIndex(where: { $0.id == id }) else { return }
        let dur = audio.duration ?? tracklist[idx].duration ?? max(time, 0)
        tracklist[idx].keyframes[ki].time = min(max(time, 0), max(dur, 0))
        tracklist[idx].keyframes.sort { $0.time < $1.time }
    }

    func updateKeyframeScene(_ id: UUID, to subsceneID: UUID) {
        guard let idx = activeTrackIndex,
              let ki = tracklist[idx].keyframes.firstIndex(where: { $0.id == id }) else { return }
        tracklist[idx].keyframes[ki].sceneID = subsceneID
    }

    func deleteKeyframe(_ id: UUID) {
        guard let idx = activeTrackIndex else { return }
        tracklist[idx].keyframes.removeAll { $0.id == id }
    }

    func clearActiveTrackKeyframes() {
        guard let idx = activeTrackIndex else { return }
        tracklist[idx].keyframes.removeAll()
    }

    private func subsceneID(at time: Double, in track: TrackItem) -> UUID? {
        if let kf = track.keyframes.last(where: { $0.time <= time + 0.02 }) {
            return kf.sceneID
        }
        if let sid = track.sceneID, let sc = scenes.first(where: { $0.id == sid }) {
            return sc.subscenes.first?.id
        }
        return nil
    }

    private func applyKeyframeScene(at time: Double) {
        guard let track = activeTrack, !track.keyframes.isEmpty,
              let target = subsceneID(at: time, in: track), target != activeSubsceneID else { return }
        recallSubscene(target, record: false)
    }

    private func checkTrackKeyframes() {
        guard audioSource == .file, isPlaying, !paused,
              let track = activeTrack, !track.keyframes.isEmpty,
              let cur = audio.position else { return }
        if let prev = lastTrackPos {
            if cur < prev - 0.15 || cur > prev + 0.5 {
                applyKeyframeScene(at: cur)
            } else if cur > prev {
                if let hit = track.keyframes.last(where: { $0.time > prev && $0.time <= cur }),
                   hit.sceneID != activeSubsceneID {
                    recallSubscene(hit.sceneID, record: false)
                }
            }
        } else {
            applyKeyframeScene(at: cur)
        }
        lastTrackPos = cur
    }

    func selectTrack(_ id: UUID, autoPlay: Bool = true) {
        guard let idx = tracklist.firstIndex(where: { $0.id == id }) else { return }
        let track = tracklist[idx]
        activeTrackID = track.id
        audioFileURL = track.url
        if let d = track.duration {
            audioFileDuration = d
        } else if let f = try? AVAudioFile(forReading: track.url) {
            let d = Double(f.length) / max(f.processingFormat.sampleRate, 1)
            tracklist[idx].duration = d
            audioFileDuration = d
        }
        audioSource = .file
        lastTrackPos = nil
        audio.setCycle(enabled: cycleEnabled, start: track.cycleStart, end: track.cycleEnd)
        applyAudio(autoPlay: autoPlay)
        if autoPlay && isPlaying { ensureUnpaused() }
        if let sid = track.sceneID, scenes.contains(where: { $0.id == sid }) {
            activeSceneID = sid
        }
        let startT = cycleEnabled ? track.cycleStart * (audioFileDuration ?? 0) : 0
        if let subID = subsceneID(at: startT, in: track) {
            recallSubscene(subID, record: false)
        }
        lastTrackPos = startT
    }

    func linkTrack(_ trackID: UUID, toScene sceneID: UUID?) {
        guard let i = tracklist.firstIndex(where: { $0.id == trackID }) else { return }
        tracklist[i].sceneID = sceneID
        if trackID == activeTrackID, let sceneID {
            selectScene(sceneID, recallFirst: true)
        }
    }

    func createAndLinkScene(for trackID: UUID) {
        guard let i = tracklist.firstIndex(where: { $0.id == trackID }) else { return }
        let scene = createScene(name: tracklist[i].title, withCurrentAsFirst: true)
        tracklist[i].sceneID = scene.id
    }

    func renameTrack(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = tracklist.firstIndex(where: { $0.id == id }) else { return }
        tracklist[i].title = trimmed
    }

    func moveTrack(_ id: UUID, by delta: Int) {
        guard let i = tracklist.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard tracklist.indices.contains(j) else { return }
        tracklist.swapAt(i, j)
    }

    func removeTrack(_ id: UUID) {
        guard let idx = tracklist.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = (activeTrackID == id)
        tracklist.remove(at: idx)
        if wasActive {
            if !tracklist.isEmpty {
                let nextIdx = min(idx, tracklist.count - 1)
                selectTrack(tracklist[nextIdx].id, autoPlay: isPlaying)
            } else {
                activeTrackID = nil
                audioFileURL = nil
                audioFileDuration = nil
                audio.stop()
                isPlaying = false
            }
        }
    }

    func previousTrack() {
        guard audioSource == .file else { return }
        if let pos = audio.position, pos > 3.0 {
            audio.seek(to: cycleEnabled ? cycleRange.0 : 0.0)
            isPlaying = audio.isPlaying
            return
        }
        guard let idx = activeTrackIndex, idx > 0 else {
            audio.seek(to: cycleEnabled ? cycleRange.0 : 0.0)
            isPlaying = audio.isPlaying
            return
        }
        selectTrack(tracklist[idx - 1].id, autoPlay: isPlaying || true)
    }

    func nextTrack() {
        guard let idx = activeTrackIndex, idx + 1 < tracklist.count else { return }
        selectTrack(tracklist[idx + 1].id, autoPlay: true)
    }

    var hasPreviousTrack: Bool {
        guard let idx = activeTrackIndex else { return audioFileURL != nil }
        return idx > 0 || (audio.position ?? 0) > 0.5
    }

    var hasNextTrack: Bool {
        guard let idx = activeTrackIndex else { return false }
        return idx + 1 < tracklist.count
    }

    private func handleTrackEnded() {
        isPlaying = false
        guard !cycleEnabled else { return }
        switch trackEndBehavior {
        case .next:
            if let idx = activeTrackIndex, idx + 1 < tracklist.count {
                selectTrack(tracklist[idx + 1].id, autoPlay: true)
            }
        case .stop:
            break
        }
    }

    // MARK: - Audio

    func setAudioSource(_ s: AudioInput.Source) {
        audioSource = s
        if s == .file, audioFileURL == nil, let first = tracklist.first {
            selectTrack(first.id, autoPlay: true)
            return
        }
        applyAudio(autoPlay: true)
    }

    func applyAudio(autoPlay: Bool = true) {
        if audioSource == .input {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    Task { @MainActor in
                        if ok { self.applyAudio(autoPlay: autoPlay) } else { self.micDenied() }
                    }
                }
                return
            case .denied, .restricted:
                micDenied()
                return
            default:
                break
            }
        }
        do {
            syncCycleToAudio()
            try audio.start(source: audioSource, fileURL: audioFileURL, autoPlay: autoPlay)
        } catch {
            errorMessage = error.localizedDescription
            audioSource = .none
        }
        isPlaying = audio.isPlaying
        if audioSource == .file, autoPlay && isPlaying {
            ensureUnpaused()
        }
    }

    private func audioConfigurationChanged() {
        guard audioSource != .none else { return }
        let now = CACurrentMediaTime()
        guard now - lastAudioRestart > 2 else { return }
        lastAudioRestart = now
        let wasPlaying = isPlaying
        applyAudio(autoPlay: wasPlaying)
        if audioSource == .none {
            errorMessage = "L'ingresso audio è cambiato e non riesco a riaprirlo. I visual seguono il clock interno."
        }
    }

    private func micDenied() {
        errorMessage = "Accesso al microfono negato. Abilitalo in Impostazioni di Sistema > Privacy e sicurezza > Microfono."
        audioSource = .none
    }

    func chooseAudioFile() {
        addTracks()
    }

    func togglePlay() {
        if audioSource == .file, audio.duration == nil, let first = tracklist.first {
            selectTrack(first.id, autoPlay: true)
            return
        }
        audio.togglePlay()
        isPlaying = audio.isPlaying
        if isPlaying { ensureUnpaused() }
    }

    func songProgress() -> (Double, Double)? {
        guard audioSource == .file, let d = audio.duration, let p = audio.position else { return nil }
        return (p, d)
    }

    func seekSong(to fraction: Double) {
        audio.seek(to: fraction)
        isPlaying = audio.isPlaying
        if let dur = audio.duration ?? audioFileDuration {
            let t = min(max(fraction, 0), 1) * dur
            lastTrackPos = t
            applyKeyframeScene(at: t)
        }
    }

    // MARK: - Uscita

    func sendOutput(toScreen index: Int) {
        guard let w = outputWindow, NSScreen.screens.indices.contains(index) else { return }
        let screen = NSScreen.screens[index]
        let move: @MainActor @Sendable () -> Void = {
            w.setFrame(screen.frame, display: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
            }
        }
        if w.styleMask.contains(.fullScreen) {
            w.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: move)
        } else {
            move()
        }
    }

    func toggleOutputFullScreen() {
        outputWindow?.toggleFullScreen(nil)
    }

    // MARK: - File

    func newProject() {
        let hasExtra = !scenes.isEmpty || !tracklist.isEmpty
        let alert = NSAlert()
        alert.messageText = "Nuovo progetto?"
        alert.informativeText = hasExtra
            ? "Livelli, effetti, scene e tracklist verranno tolti. Salva prima se vuoi tenerli."
            : "Livelli ed effetti verranno tolti. Salva prima se vuoi tenerli."
        alert.addButton(withTitle: "Nuovo progetto")
        alert.addButton(withTitle: "Annulla")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        project = .empty()
        oneshots = OneshotEffect.defaults()
        activeOneshotIDs = []
        heldOneshotKeyCodes.removeAll()
        scenes = []
        activeSceneID = nil
        activeSubsceneID = nil
        tracklist = []
        activeTrackID = nil
        audioFileURL = nil
        audioFileDuration = nil
        if audioSource == .file {
            audio.stop()
            isPlaying = false
        }
        selection = layers.first.map { .layer($0.id) }
        renderer?.resetFeedback()
        renderer?.resetPhases()
    }

    func saveFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Scena.lume.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(currentLumeFile()).write(to: url)
        } catch {
            errorMessage = "Salvataggio non riuscito: \(error.localizedDescription)"
        }
    }

    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try JSONDecoder().decode(LumeFile.self, from: Data(contentsOf: url))
            applyLoadedFile(file, autoLoadTrack: true)
        } catch {
            errorMessage = "Non riesco ad aprire il file: \(error.localizedDescription)"
        }
    }

    private func currentLumeFile() -> LumeFile {
        LumeFile(project: project,
                 oneshots: oneshots,
                 scenes: scenes,
                 tracklist: tracklist,
                 activeTrackID: activeTrackID,
                 trackEndBehavior: trackEndBehavior,
                 cycleEnabled: cycleEnabled)
    }

    private func applyLoadedFile(_ file: LumeFile, autoLoadTrack: Bool) {
        suppressChangeHooks = true
        layers = file.project.layers
        effects = file.project.effects
        bpm = file.project.bpm
        audioSync = file.project.audioSync
        audioTuning = file.project.audioTuning
        oneshots = file.oneshots
        activeOneshotIDs = []
        heldOneshotKeyCodes.removeAll()
        scenes = file.scenes
        tracklist = file.tracklist
        activeTrackID = file.activeTrackID
        let linkedSceneID = file.tracklist.first(where: { $0.id == file.activeTrackID })?.sceneID
        activeSceneID = linkedSceneID ?? file.scenes.first?.id
        activeSubsceneID = nil
        trackEndBehavior = file.trackEndBehavior
        cycleEnabled = file.cycleEnabled
        suppressChangeHooks = false

        selection = layers.last.map { .layer($0.id) }
        renderer?.resetFeedback()
        renderer?.resetPhases()

        if autoLoadTrack, let tid = activeTrackID,
           let track = tracklist.first(where: { $0.id == tid }),
           FileManager.default.fileExists(atPath: track.filePath) {
            audioFileURL = track.url
            audioFileDuration = track.duration
            audioSource = .file
            audio.setCycle(enabled: cycleEnabled, start: track.cycleStart, end: track.cycleEnd)
            applyAudio(autoPlay: false)
        }
    }

    // MARK: - Esportazione (Studio)

    var exportDuration: Double {
        if export.includeAudio, audioFileURL != nil, let d = audioFileDuration { return d }
        return export.duration
    }

    /// Riassunto di cosa verrà esportato in modalità Studio (sottoscena attuale o sequenza di keyframe sulla traccia).
    var exportSceneSummary: String {
        let usingActiveTrack = export.includeAudio && audioFileURL != nil && audioFileURL == activeTrack?.url
        let kfs = usingActiveTrack ? activeTrackKeyframes : []
        if !kfs.isEmpty {
            let kfText = kfs.count == 1 ? "1 keyframe" : "\(kfs.count) keyframe"
            if let sName = sceneName(for: activeTrack?.sceneID) {
                return "\(sName) · \(kfText)"
            }
            return "Visual attuali · \(kfText)"
        }
        if let subName = subsceneName(for: activeSubsceneID) {
            if let scName = activeScene?.name {
                return "\(scName) · \(subName)"
            }
            return subName
        }
        return "Visual attuali"
    }

    func startExport() {
        guard exportTask == nil, let device = renderer?.device else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.nameFieldStringValue = "Lume.mov"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let snapshot = project
        let settings = export
        let audioURL = export.includeAudio ? audioFileURL : nil
        let usingActiveTrack = export.includeAudio && audioURL != nil && audioURL == activeTrack?.url
        let exportScenes = scenes
        let exportKeyframes = usingActiveTrack ? activeTrackKeyframes : []
        // Senza keyframe si esportano esattamente i visual/sottoscena selezionati (WYSIWYG);
        // con keyframe si parte dalla scena iniziale della traccia (o dal keyframe a 0:00) come in Riproduci dall'inizio.
        let initialSceneID = (usingActiveTrack && !exportKeyframes.isEmpty) ? activeTrack?.sceneID : nil
        exportProgress = 0

        let state = self
        exportTask = Task.detached(priority: .userInitiated) {
            var failure: String?
            do {
                try await Exporter.run(project: snapshot, settings: settings, audioURL: audioURL,
                                       scenes: exportScenes, keyframes: exportKeyframes, initialSceneID: initialSceneID,
                                       outputURL: url, device: device) { p in
                    Task { @MainActor in if state.exportTask != nil { state.exportProgress = p } }
                }
            } catch is CancellationError {
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            let message = failure
            let cancelled = Task.isCancelled
            await MainActor.run {
                state.exportProgress = nil
                state.exportTask = nil
                if let message { state.errorMessage = message }
                else if !cancelled { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    // MARK: - Sessione

    private static var sessionURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Lume", isDirectory: true).appendingPathComponent("sessione.lume.json")
    }

    private func restoreSession() {
        let url = Self.sessionURL
        guard let data = try? Data(contentsOf: url) else { return }
        do {
            let file = try JSONDecoder().decode(LumeFile.self, from: data)
            applyLoadedFile(file, autoLoadTrack: true)
        } catch {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd-HHmmss"
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent("sessione.illeggibile-\(f.string(from: Date())).lume.json")
            try? FileManager.default.moveItem(at: url, to: aside)
        }
    }

    private func saveSession() {
        let url = Self.sessionURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(currentLumeFile()).write(to: url, options: .atomic)
        } catch {
            // Il salvataggio automatico non deve interrompere uno spettacolo con un avviso.
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }
}


// MARK: - Visore

enum ViewerAspect: String, Codable, CaseIterable, Identifiable {
    case wide, vertical, feed, square, classic, cinema
    var id: String { rawValue }
    var label: String {
        switch self {
        case .wide: return "16:9"
        case .vertical: return "9:16 verticale"
        case .feed: return "4:5"
        case .square: return "1:1"
        case .classic: return "4:3"
        case .cinema: return "21:9"
        }
    }
    var ratio: Double {
        switch self {
        case .wide: return 16.0 / 9
        case .vertical: return 9.0 / 16
        case .feed: return 4.0 / 5
        case .square: return 1
        case .classic: return 4.0 / 3
        case .cinema: return 21.0 / 9
        }
    }
}

enum ViewerQuality: Int, Codable, CaseIterable, Identifiable {
    case hd = 720, fullHD = 1080, qhd = 1440, uhd = 2160
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .hd: return "720p"
        case .fullHD: return "1080p"
        case .qhd: return "1440p"
        case .uhd: return "4K"
        }
    }
}

struct ViewerSettings: Codable, Equatable {
    var aspect: ViewerAspect = .wide
    var quality: ViewerQuality = .fullHD
    var fps: Int = 60

    static let fpsChoices = [24, 25, 30, 50, 60]

    var size: (w: Int, h: Int) {
        let short = Double(quality.rawValue)
        let even = { (x: Double) in max(16, Int((x / 2).rounded()) * 2) }
        return aspect.ratio >= 1 ? (even(short * aspect.ratio), even(short)) : (even(short), even(short / aspect.ratio))
    }

    private static let key = "visore"
    static func load() -> ViewerSettings {
        guard let d = UserDefaults.standard.data(forKey: key),
              var v = try? JSONDecoder().decode(ViewerSettings.self, from: d) else { return ViewerSettings() }
        if !fpsChoices.contains(v.fps) { v.fps = 60 }
        return v
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}
