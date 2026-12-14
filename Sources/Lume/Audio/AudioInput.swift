import Foundation
import AVFoundation

/// Ingresso audio dal vivo: microfono / scheda audio, oppure un file in loop.
/// Il tap riempie un buffer circolare sul thread audio; `analyze` lo legge dal main thread.
final class AudioInput {
    enum Source: String, CaseIterable, Identifiable {
        case none, input, file
        var id: String { rawValue }
        var label: String {
            switch self {
            case .none: return "Nessuna"
            case .input: return "Ingresso (mic / scheda audio)"
            case .file: return "File audio"
            }
        }
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var buffer: AVAudioPCMBuffer?
    private var inputTapped = false
    private var mixerTapped = false

    private let lock = NSLock()
    /// Coda dedicata all'analisi FFT + tempo: mai sul main thread (zero picchi di latenza ogni 250 ms).
    private let analysisQueue = DispatchQueue(label: "local.lume.audio-analysis", qos: .userInteractive)
    private var analysisScheduled = false
    /// Circa 1,4 s a 48 kHz: basta anche se un fotogramma si blocca per un attimo.
    private var ring = [Float](repeating: 0, count: 65536)
    /// Campioni scritti dall'inizio (non torna mai indietro); `readTotal` quelli già analizzati.
    private var writeTotal = 0
    private var readTotal = 0
    private var sampleRate: Double = 48000
    private let analyzer = SpectrumAnalyzer()
    private var chunk = [Float](repeating: 0, count: 65536)
    private var latestTuning = AudioTuning()
    private var pendingLearnSeconds: Double?
    private var snapshot = AudioFeatures()

    private(set) var isPlaying = false
    /// Da che campione del file è partita l'ultima riproduzione (dopo un salto non è 0).
    private var startFrame: AVAudioFramePosition = 0
    /// Posizione mentre è in pausa (il nodo fermo non la dice più).
    private var pausedAt: Double?
    /// Cycle su segmento (0...1): indipendente dalla modalità di fine traccia.
    private var cycleEnabled = false
    private var cycleStart: Double = 0.0
    private var cycleEnd: Double = 1.0
    /// Contatore per ignorare callback di completamento di scheduling precedenti (stop/seek/cycle).
    private var playGeneration = 0
    /// Chiamata sul main thread quando la traccia arriva alla fine (con Cycle spento).
    var onTrackEnded: (() -> Void)?
    /// Chiamata (su un thread qualsiasi) quando il sistema cambia la configurazione audio:
    /// scheda staccata, ingresso predefinito diverso, frequenza cambiata. Il motore a quel punto è fermo.
    var onConfigurationChange: (() -> Void)?
    private var configObserver: NSObjectProtocol?

    init() {
        engine.attach(player)
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.onConfigurationChange?()
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    func start(source: Source, fileURL: URL?, autoPlay: Bool = true) throws {
        stop()
        switch source {
        case .none:
            return
        case .input:
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { throw AudioError.noInput }
            sampleRate = format.sampleRate
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buf, _ in
                self?.push(buf)
            }
            inputTapped = true
            try engine.start()
        case .file:
            guard let url = fileURL else { return }
            let file = try AVAudioFile(forReading: url)
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                             frameCapacity: AVAudioFrameCount(file.length)) else {
                throw AudioError.unreadable
            }
            try file.read(into: buf)
            buffer = buf
            engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
            let mixer = engine.mainMixerNode
            sampleRate = mixer.outputFormat(forBus: 0).sampleRate
            mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in
                self?.push(buf)
            }
            mixerTapped = true
            try engine.start()
            let initialFrac = cycleEnabled ? cycleStart : 0.0
            schedule(fromFraction: initialFrac, play: autoPlay)
        }
    }

    /// Aggiorna stato e intervallo del Cycle (0...1), riprogrammando la riproduzione senza interruzioni.
    func setCycle(enabled: Bool, start: Double, end: Double) {
        let s = min(max(start, 0.0), 0.98)
        let e = min(max(end, s + 0.02), 1.0)
        let changed = (enabled != cycleEnabled) || abs(s - cycleStart) > 1e-4 || abs(e - cycleEnd) > 1e-4
        cycleEnabled = enabled
        cycleStart = s
        cycleEnd = e
        guard changed, let dur = duration, dur > 0 else { return }
        let curFrac = (position ?? 0) / dur
        let targetFrac = (enabled && (curFrac < s || curFrac >= e - 0.002)) ? s : curFrac
        schedule(fromFraction: targetFrac, play: isPlaying)
    }

    /// Durata del file in secondi (nil senza file).
    var duration: Double? {
        guard let buf = buffer, buf.format.sampleRate > 0 else { return nil }
        return Double(buf.frameLength) / buf.format.sampleRate
    }

    /// Dove si trova la riproduzione nel file, in secondi.
    var position: Double? {
        guard let buf = buffer, let dur = duration, dur > 0 else { return nil }
        if let pausedAt { return min(max(pausedAt, 0), dur) }
        guard let nodeTime = player.lastRenderTime, let pt = player.playerTime(forNodeTime: nodeTime) else {
            return Double(startFrame) / buf.format.sampleRate
        }
        let sr = buf.format.sampleRate
        let elapsed = Double(pt.sampleTime) * sr / pt.sampleRate
        if cycleEnabled {
            let (cStart, cEnd) = cycleFrames(in: buf)
            let cLen = Double(max(cEnd - cStart, 1))
            var offset = (Double(startFrame - cStart) + elapsed).truncatingRemainder(dividingBy: cLen)
            if offset < 0 { offset += cLen }
            return (Double(cStart) + offset) / sr
        }
        let frames = Double(startFrame) + elapsed
        return min(dur, max(0, frames / sr))
    }

    /// Salta a un punto del file (0...1).
    func seek(to fraction: Double) {
        schedule(fromFraction: fraction, play: isPlaying)
    }

    private func cycleFrames(in buf: AVAudioPCMBuffer) -> (AVAudioFramePosition, AVAudioFramePosition) {
        let len = AVAudioFramePosition(buf.frameLength)
        let minLen = max(1, AVAudioFramePosition(0.08 * buf.format.sampleRate))
        var cStart = AVAudioFramePosition(cycleStart * Double(len))
        var cEnd = AVAudioFramePosition(cycleEnd * Double(len))
        cStart = min(max(cStart, 0), max(len - minLen, 0))
        cEnd = min(max(cEnd, cStart + minLen), len)
        return (cStart, cEnd)
    }

    private func schedule(fromFraction fraction: Double, play: Bool) {
        guard let buf = buffer else { return }
        let len = AVAudioFramePosition(buf.frameLength)
        guard len > 0 else { return }
        playGeneration &+= 1
        let gen = playGeneration
        player.stop()

        let sr = buf.format.sampleRate
        var frame = min(max(AVAudioFramePosition(fraction * Double(len)), 0), max(len - 1, 0))

        if cycleEnabled {
            let (cStart, cEnd) = cycleFrames(in: buf)
            if frame < cStart || frame >= cEnd { frame = cStart }
            startFrame = frame
            if frame > cStart, let head = Self.slice(buf, from: frame, to: cEnd) {
                player.scheduleBuffer(head, at: nil, options: [])
            }
            if let loopBuf = Self.slice(buf, from: cStart, to: cEnd) {
                player.scheduleBuffer(loopBuf, at: nil, options: .loops)
            }
        } else {
            startFrame = frame
            let playBuf: AVAudioPCMBuffer? = frame == 0 ? buf : Self.slice(buf, from: frame, to: len)
            if let playBuf {
                player.scheduleBuffer(playBuf, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, self.playGeneration == gen, self.isPlaying, !self.cycleEnabled else { return }
                        self.isPlaying = false
                        self.pausedAt = self.duration
                        self.onTrackEnded?()
                    }
                }
            }
        }

        if play {
            pausedAt = nil
            player.play()
            isPlaying = true
        } else {
            pausedAt = Double(frame) / sr
            isPlaying = false
        }
    }

    /// Copia del buffer dal campione `from` al campione `to` (escluso).
    private static func slice(_ buf: AVAudioPCMBuffer, from: AVAudioFramePosition, to: AVAudioFramePosition) -> AVAudioPCMBuffer? {
        let clampedFrom = max(0, min(from, AVAudioFramePosition(buf.frameLength)))
        let clampedTo = max(clampedFrom, min(to, AVAudioFramePosition(buf.frameLength)))
        let count = AVAudioFrameCount(clampedTo - clampedFrom)
        guard count > 0, let out = AVAudioPCMBuffer(pcmFormat: buf.format, frameCapacity: count),
              let src = buf.floatChannelData, let dst = out.floatChannelData else { return nil }
        for c in 0..<Int(buf.format.channelCount) {
            dst[c].update(from: src[c].advanced(by: Int(clampedFrom)), count: Int(count))
        }
        out.frameLength = count
        return out
    }

    func stop() {
        playGeneration &+= 1
        player.stop()
        isPlaying = false
        pausedAt = nil
        if inputTapped { engine.inputNode.removeTap(onBus: 0); inputTapped = false }
        if mixerTapped { engine.mainMixerNode.removeTap(onBus: 0); mixerTapped = false }
        engine.stop()
        engine.disconnectNodeOutput(player)
        buffer = nil
        lock.lock()
        readTotal = writeTotal
        snapshot = AudioFeatures()
        pendingLearnSeconds = nil
        lock.unlock()
    }

    func togglePlay() {
        guard let dur = duration, dur > 0 else { return }
        if player.isPlaying {
            pausedAt = position
            player.pause()
            isPlaying = false
        } else {
            // Se la traccia era arrivata in fondo, riparte dall'inizio (o dall'inizio del Cycle).
            if let p = pausedAt, p >= dur - 0.05 {
                schedule(fromFraction: cycleEnabled ? cycleStart : 0.0, play: true)
            } else {
                pausedAt = nil
                player.play()
                isPlaying = true
            }
        }
    }

    /// Riparte dall'inizio del file (o dall'inizio del Cycle se attivo).
    func restart() {
        guard buffer != nil else { return }
        schedule(fromFraction: cycleEnabled ? cycleStart : 0.0, play: true)
    }

    private func push(_ buf: AVAudioPCMBuffer) {
        guard let data = buf.floatChannelData else { return }
        let count = Int(buf.frameLength)
        let channels = Int(buf.format.channelCount)
        let mask = ring.count - 1
        let invCh = 1 / Float(max(channels, 1))
        var shouldDispatch = false
        lock.lock()
        if channels == 1 {
            let src = data[0]
            for i in 0..<count { ring[(writeTotal + i) & mask] = src[i] }
        } else {
            for i in 0..<count {
                var s: Float = 0
                for c in 0..<channels { s += data[c][i] }
                ring[(writeTotal + i) & mask] = s * invCh
            }
        }
        writeTotal += count
        if !analysisScheduled {
            analysisScheduled = true
            shouldDispatch = true
        }
        lock.unlock()
        if shouldDispatch {
            analysisQueue.async { [weak self] in self?.drainAndAnalyze() }
        }
    }

    private func drainAndAnalyze() {
        let mask = ring.count - 1
        while true {
            lock.lock()
            var start = readTotal
            let end = writeTotal
            if end - start > ring.count { start = end - ring.count }
            let count = end - start
            if count == 0 && pendingLearnSeconds == nil {
                analysisScheduled = false
                lock.unlock()
                return
            }
            if count > 0 {
                let firstPos = start & mask
                let firstPart = min(count, ring.count - firstPos)
                chunk.withUnsafeMutableBufferPointer { dst in
                    ring.withUnsafeBufferPointer { src in
                        dst.baseAddress!.update(from: src.baseAddress! + firstPos, count: firstPart)
                        if count > firstPart {
                            (dst.baseAddress! + firstPart).update(from: src.baseAddress!, count: count - firstPart)
                        }
                    }
                }
                readTotal = end
            }
            let sr = sampleRate
            let tuning = latestTuning
            let learn = pendingLearnSeconds
            pendingLearnSeconds = nil
            lock.unlock()

            analyzer.tuning = tuning
            if let learn { analyzer.startLearning(seconds: learn) }
            if count > 0 {
                chunk.withUnsafeBufferPointer { analyzer.feed(UnsafeBufferPointer(rebasing: $0[0..<count]), sampleRate: sr) }
            }
            var f = analyzer.read()

            lock.lock()
            // Preserva il picco di transiente e il risultato di "Impara" finché il frame di render non li legge.
            f.transientHit = max(snapshot.transientHit, f.transientHit)
            f.transientLowHit = max(snapshot.transientLowHit, f.transientLowHit)
            f.transientHighHit = max(snapshot.transientHighHit, f.transientHighHit)
            if f.learned == nil { f.learned = snapshot.learned }
            snapshot = f
            lock.unlock()
        }
    }

    /// Legge l'ultimo stato calcolato in background (< 1 µs sul main thread).
    func analyze(tuning: AudioTuning) -> AudioFeatures {
        lock.lock()
        latestTuning = tuning
        let out = snapshot
        snapshot.transientHit = 0
        snapshot.transientLowHit = 0
        snapshot.transientHighHit = 0
        snapshot.learned = nil
        lock.unlock()
        return out
    }

    /// "Impara": ascolta qualche secondo e poi propone i range 0-100.
    func startLearning(seconds: Double) {
        var shouldDispatch = false
        lock.lock()
        pendingLearnSeconds = seconds
        if !analysisScheduled {
            analysisScheduled = true
            shouldDispatch = true
        }
        lock.unlock()
        if shouldDispatch {
            analysisQueue.async { [weak self] in self?.drainAndAnalyze() }
        }
    }

    enum AudioError: LocalizedError {
        case noInput, unreadable
        var errorDescription: String? {
            switch self {
            case .noInput: return "Nessun ingresso audio disponibile. Controlla Impostazioni di Sistema > Suono > Ingresso."
            case .unreadable: return "Non riesco a leggere questo file audio."
            }
        }
    }
}
