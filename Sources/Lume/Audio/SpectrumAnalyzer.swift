import Foundation
import Accelerate

struct AudioFeatures {
    var bass: Float = 0
    var mid: Float = 0
    var high: Float = 0
    /// Dinamica totale (in passato "Volume").
    var level: Float = 0
    /// Impulso 0...1 che scatta a ogni beat e poi decade.
    var beat: Float = 0
    /// Impulso 0...1 che scatta su ogni transiente (colpi, attacchi, percussioni), indipendente dal BPM.
    var transient: Float = 0
    var transientLow: Float = 0
    var transientHigh: Float = 0
    /// Forza del transiente più forte arrivato dall'ultima lettura (0 = nessuno, < 0 = usa il fronte di salita).
    var transientHit: Float = 0
    var transientLowHit: Float = 0
    var transientHighHit: Float = 0
    /// Tempo stimato (0 se non è ancora chiaro).
    var bpm: Float = 0
    /// 0...1: quanto è sicura la stima del tempo.
    var tempoConfidence: Float = 0
    /// Livello misurato in dB (bassi, medi, alti, totale), prima della scala 0-100.
    var levelDB: [Float] = [-120, -120, -120, -120]
    /// Il range in dB che sta diventando 0-100 adesso (manuale o automatico).
    var rangeLo: [Float] = [-60, -60, -60, -60]
    var rangeHi: [Float] = [-12, -12, -12, -12]
    /// Ascolto per "Impara": 0...1 mentre ascolta, nil se fermo.
    var learnProgress: Float?
    /// Range trovati da "Impara", consegnati una volta sola.
    var learned: [(Float, Float)]?
}

/// Analisi audio a passo fisso: ogni 512 campioni (circa 11 ms) una FFT da 2048.
/// Il risultato non dipende dai fotogrammi al secondo: dal vivo e in export si comporta allo stesso modo.
///
/// - Bassi, medi, alti, totale: livello in dB adattivo + flusso spettrale per banda (così anche brani molto compressi animano bene).
/// - Beat: flusso spettrale logaritmico su 3 bande, soglia adattiva e aggancio di fase (PLL) sugli attacchi reali.
/// - Tempo: autocorrelazione degli attacchi sugli ultimi 8 s, ricerca congiunta di tempo e fase,
///   e un orologio interno che batte sul tempo trovato e si riallinea piano.
final class SpectrumAnalyzer {
    let n = 2048
    let hop = 512
    var tuning = AudioTuning()

    private let log2n: vDSP_Length = 11
    private let setup: FFTSetup
    private var window: [Float]
    private var frame: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]
    private var magTmp: [Float]
    private var logMag: [Float]
    private var prevLogMag: [Float]

    // Flusso dei campioni
    private var ring: [Float]
    private var ringPos = 0
    private var pending = 0
    private(set) var sampleRate: Double = 0
    /// Campioni ricevuti dall'inizio: è l'orologio dell'analisi.
    private var samplesIn: Int = 0
    private var dbOffset: Float = 0

    // Livelli e adattamento alla compressione dinamica
    private var value = [Float](repeating: 0, count: 4)
    private var levelDB = [Float](repeating: -120, count: 4)
    private var autoLo = [Float](repeating: -50, count: 4)
    private var autoHi = [Float](repeating: -20, count: 4)
    private var shortLo = [Float](repeating: -50, count: 4)
    private var shortHi = [Float](repeating: -20, count: 4)
    private var bandFluxMean = [Float](repeating: 0, count: 4)

    // Attacchi e tempo
    private let odfLen = 1024
    private var odf: [Float]
    private var odfCount = 0
    private var odfMean: Float = 0
    private var bassFMean: Float = 0
    private var midFMean: Float = 0
    private var highFMean: Float = 0
    private var odfVar: Float = 0
    private var lastOnsetT: Double = -10
    private var hopsSinceTempo = 0
    private var period: Double = 0           // secondi per beat, 0 = non chiaro
    private var confidence: Float = 0
    private var candidate: Double = 0
    private var candidateSince: Double = 0
    private var nextBeat: Double = 0
    private var pulse: Float = 0
    private var lastPulseT: Double = -10

    /// Rilevatore di transienti per banda: confronta il flusso spettrale con media e varianza recenti.
    private struct TransientTracker {
        let minFlux: Float
        var prev2: Float = 0
        var prev1: Float = 0
        var mean: Float = 0
        var variance: Float = 0
        var lastT: Double = -10
        var pulse: Float = 0
        var peakSinceRead: Float = 0

        init(minFlux: Float) { self.minFlux = minFlux }

        mutating func reset() {
            prev2 = 0; prev1 = 0; mean = 0; variance = 0
            lastT = -10; pulse = 0; peakSinceRead = 0
        }

        mutating func step(flux: Float, dt: Float, t: Double, ready: Bool) {
            pulse *= pow(0.02, dt / 0.12)
            // Picco sul passo precedente (~11 ms di ritardo): cattura la cresta esatta senza doppi scatti.
            if ready {
                let sd = max(sqrt(max(variance, 0)), max(mean * 0.35, minFlux * 0.4))
                let z = (prev1 - mean) / sd
                if prev1 > prev2 && prev1 >= flux && prev1 > max(minFlux, mean * 1.65) && z > 1.2 && t - lastT > 0.065 {
                    let strength = min(1, max(0, (z - 1.2) / 7.5))
                    pulse = max(pulse, strength)
                    peakSinceRead = max(peakSinceRead, strength)
                    lastT = t
                }
            }
            // Media e varianza mobili (~1,2 s); i picchi enormi sono limitati per non accecare il seguito.
            let sdNow = max(sqrt(max(variance, 0)), max(mean * 0.35, minFlux * 0.4))
            let capped = mean == 0 ? flux : min(flux, mean + 3.5 * sdNow)
            let k = min(1, dt / 1.2)
            mean += (capped - mean) * k
            let diff = capped - mean
            variance += (diff * diff - variance) * k
            prev2 = prev1
            prev1 = flux
        }
    }
    private var lowTransients = TransientTracker(minFlux: 0.6)
    private var highTransients = TransientTracker(minFlux: 4.0)

    // Impara
    private var learnUntil: Double?
    private var learnStart: Double = 0
    private var learnSamples: [[Float]] = [[], [], [], []]
    private var learnedResult: [(Float, Float)]?

    init() {
        setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: 2048)
        vDSP_hann_window(&w, vDSP_Length(2048), Int32(vDSP_HANN_NORM))
        window = w
        frame = [Float](repeating: 0, count: 2048)
        windowed = [Float](repeating: 0, count: 2048)
        real = [Float](repeating: 0, count: 1024)
        imag = [Float](repeating: 0, count: 1024)
        power = [Float](repeating: 0, count: 1024)
        magTmp = [Float](repeating: 0, count: 1024)
        logMag = [Float](repeating: 0, count: 1024)
        prevLogMag = [Float](repeating: 0, count: 1024)
        ring = [Float](repeating: 0, count: 2048)
        odf = [Float](repeating: 0, count: 1024)
        configure(sampleRate: 48000)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    private var binHz: Double { sampleRate / Double(n) }
    private var hopTime: Double { Double(hop) / sampleRate }
    private var now: Double { Double(samplesIn) / sampleRate }

    /// Cambia frequenza di campionamento e riparte da zero.
    func configure(sampleRate sr: Double) {
        guard sr > 0, sr.isFinite else { return }
        sampleRate = sr
        for i in ring.indices { ring[i] = 0 }
        ringPos = 0; pending = 0; samplesIn = 0
        odfCount = 0; odfMean = 0; odfVar = 0
        bassFMean = 0; midFMean = 0; highFMean = 0
        for i in 0..<4 {
            shortLo[i] = -50; shortHi[i] = -20
            bandFluxMean[i] = 0
        }
        period = 0; confidence = 0; candidate = 0; pulse = 0
        lastOnsetT = -10; lastPulseT = -10; hopsSinceTempo = 0
        lowTransients.reset(); highTransients.reset()
        for i in prevLogMag.indices { prevLogMag[i] = 0 }
        // Taratura: un seno a fondo scala deve leggere 0 dB in qualsiasi banda.
        for i in 0..<n { frame[i] = Float(sin(2 * Double.pi * 1000 * Double(i) / sr)) }
        fft()
        var sum: Float = 0
        let c = Int(1000 / binHz)
        for i in max(1, c - 8)...min(n / 2 - 1, c + 8) { sum += power[i] }
        dbOffset = -10 * log10(max(sum, 1e-20))
    }

    /// Ascolta per `seconds` e poi propone i range: il punto basso diventa 0, il picco 100.
    func startLearning(seconds: Double = 8) {
        learnStart = now
        learnUntil = now + seconds
        learnSamples = [[], [], [], []]
        learnedResult = nil
    }

    /// Nuovi campioni mono, nell'ordine in cui arrivano.
    func feed(_ samples: UnsafeBufferPointer<Float>, sampleRate sr: Double) {
        if sr != sampleRate { configure(sampleRate: sr) }
        for x in samples {
            ring[ringPos] = x
            ringPos = (ringPos + 1) & (n - 1)
            samplesIn += 1
            pending += 1
            if pending == hop {
                pending = 0
                analyzeHop()
            }
        }
    }

    func feed(_ samples: [Float], sampleRate sr: Double) {
        samples.withUnsafeBufferPointer { feed($0, sampleRate: sr) }
    }

    /// Lo stato di adesso.
    func read() -> AudioFeatures {
        var out = AudioFeatures()
        out.bass = value[0]; out.mid = value[1]; out.high = value[2]; out.level = value[3]
        out.beat = pulse
        out.transientLow = lowTransients.pulse
        out.transientHigh = highTransients.pulse
        out.transient = max(out.transientLow, out.transientHigh)
        out.transientLowHit = lowTransients.peakSinceRead
        out.transientHighHit = highTransients.peakSinceRead
        out.transientHit = max(out.transientLowHit, out.transientHighHit)
        lowTransients.peakSinceRead = 0
        highTransients.peakSinceRead = 0
        if period > 0 && confidence > 0.15 {
            out.bpm = Float(60 / period)
        }
        out.tempoConfidence = confidence
        out.levelDB = levelDB
        for i in 0..<4 {
            let r = tuning.band(i)
            out.rangeLo[i] = r.auto ? autoLo[i] : r.floorDB
            out.rangeHi[i] = r.auto ? autoHi[i] : r.ceilDB
        }
        if let until = learnUntil {
            out.learnProgress = Float(min(1, (now - learnStart) / max(until - learnStart, 0.1)))
        }
        if let l = learnedResult { out.learned = l; learnedResult = nil }
        return out
    }

    // MARK: - Un passo

    private func fft() {
        let half = n / 2
        vDSP_vmul(frame, 1, window, 1, &windowed, 1, vDSP_Length(n))
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                power.withUnsafeMutableBufferPointer { mp in
                    vDSP_zvmags(&split, 1, mp.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }
        power[0] = 0
    }

    /// Somma delle potenze tra due frequenze. Le bande oltre metà campionamento valgono 0.
    private func bandPower(_ lo: Double, _ hi: Double) -> Float {
        let half = n / 2
        let a = max(1, Int(lo / binHz))
        guard a <= half - 1 else { return 0 }
        let b = min(half - 1, max(a, Int(hi / binHz)))
        var s: Float = 0
        for i in a...b { s += power[i] }
        return s
    }

    private func db(_ p: Float) -> Float { max(-120, 10 * log10(p + 1e-20) + dbOffset) }

    private func analyzeHop() {
        // Finestra in ordine, dal campione più vecchio.
        for i in 0..<n { frame[i] = ring[(ringPos + i) & (n - 1)] }
        fft()
        let dtHop = Float(hopTime)
        let t = now

        // 1. Livelli in dB per banda
        let raw: [Float] = [db(bandPower(25, 150)), db(bandPower(150, 2000)), db(bandPower(2000, 12000)),
                            db(bandPower(20, 16000))]
        for i in 0..<4 { levelDB[i] = raw[i] }

        // 2. Flusso spettrale logaritmico vettorizzato (usato sia per vivacizzare brani compressi sia per beat e transienti)
        let half = n / 2
        let scale = pow(10, dbOffset / 20)
        let maxBin = min(half - 1, Int(12000 / binHz))
        let bassBin = max(2, Int(150 / binHz))
        let midBin = max(bassBin + 1, min(maxBin, Int(2000 / binHz)))
        let lowTransBin = max(2, Int(180 / binHz))
        let highTransMax = min(maxBin, Int(10000 / binHz))
        var fBass: Float = 0, fMid: Float = 0, fHigh: Float = 0
        var fLowT: Float = 0, fHighT: Float = 0
        if maxBin >= 1 {
            var count32 = Int32(maxBin)
            var gain = 1000 * scale
            power.withUnsafeBufferPointer { pp in
                magTmp.withUnsafeMutableBufferPointer { mp in
                    logMag.withUnsafeMutableBufferPointer { lp in
                        vvsqrtf(mp.baseAddress!, pp.baseAddress! + 1, &count32)
                        vDSP_vsmul(mp.baseAddress!, 1, &gain, mp.baseAddress!, 1, vDSP_Length(maxBin))
                        vvlog1pf(lp.baseAddress!, mp.baseAddress!, &count32)
                    }
                }
            }
            for i in 1...maxBin {
                let m = logMag[i - 1]
                let d = m - prevLogMag[i]
                prevLogMag[i] = m
                if d > 0 {
                    if i <= bassBin { fBass += d }
                    else if i <= midBin { fMid += d }
                    else { fHigh += d }
                    if i <= lowTransBin { fLowT += d }
                    else if i <= highTransMax { fHighT += d }
                }
            }
        }
        let bandFlux: [Float] = [fBass, fMid, fHigh, fBass * 1.4 + fMid * 0.7 + fHigh * 0.5]
        let fluxFloors: [Float] = [0.25, 1.4, 2.2, 3.0]

        // 3. Normalizzazione 0-100: range adattivo stretto + spinta di flusso spettrale sui brani compressi
        for i in 0..<4 {
            let dbVal = raw[i]
            let gate = min(1, max(0, (dbVal + 74) / 14))
            if dbVal > -100 {
                // Finestra breve (~3,5 s) per misurare la reale escursione dinamica del passaggio corrente.
                if dbVal > shortHi[i] { shortHi[i] = dbVal } else { shortHi[i] += (dbVal - shortHi[i]) * min(1, dtHop / 3.5) }
                if dbVal < shortLo[i] { shortLo[i] += (dbVal - shortLo[i]) * min(1, dtHop / 0.35) }
                else { shortLo[i] += (dbVal - shortLo[i]) * min(1, dtHop / 4.5) }
            }
            let dynRange = max(0, shortHi[i] - shortLo[i])
            // comp = 0 su brani dinamici (≥ 14 dB), sale fino a 1 su master molto compressi / brickwall (≤ 4 dB).
            let comp = min(1, max(0, (14 - dynRange) / 10))
            let minSpread: Float = max(4.5, min(16, dynRange * 1.15 + 3.0))

            if dbVal > -100 {
                if dbVal > autoHi[i] { autoHi[i] = dbVal } else { autoHi[i] += (dbVal - autoHi[i]) * min(1, dtHop / 7.0) }
                if dbVal < autoLo[i] { autoLo[i] += (dbVal - autoLo[i]) * min(1, dtHop / 0.4) }
                else { autoLo[i] += (dbVal - autoLo[i]) * min(1, dtHop / 6.0) }
                autoLo[i] = min(autoLo[i], autoHi[i] - minSpread)
            }

            // Media mobile del flusso spettrale di banda (limitata sui picchi enormi).
            let fl = odfCount >= 3 && dbVal > -74 ? bandFlux[i] : 0
            let meanF = max(bandFluxMean[i], fluxFloors[i])
            let cappedFl = bandFluxMean[i] == 0 ? fl : min(fl, meanF * 3.5)
            bandFluxMean[i] += (cappedFl - bandFluxMean[i]) * min(1, dtHop / 2.2)
            let fluxNorm = min(1, max(0, (fl / max(bandFluxMean[i], fluxFloors[i]) - 0.5) / 1.85))

            let r = tuning.band(i)
            let lo = r.auto ? autoLo[i] : r.floorDB
            let hi = r.auto ? autoHi[i] : max(r.floorDB + 1, r.ceilDB)
            let dbTarget = min(max((dbVal - lo) / max(hi - lo, 1), 0), 1)
            let target: Float
            if r.auto {
                // Su brani compressi fonde dinamica stretta + attività spettrale così gli effetti restano vivi e reattivi.
                let fw: Float = 0.14 + comp * 0.40
                let blended = dbTarget * (1 - fw * 0.65) + fluxNorm * (fw * 1.15)
                target = min(max(blended * gate, 0), 1)
            } else {
                target = dbTarget
            }
            // Attacco rapido, rilascio scelto (da 30 ms a ~0,8 s).
            let tau = target > value[i] ? Float(0.012) : 0.03 + r.release * r.release * 0.8
            value[i] += (target - value[i]) * min(1, dtHop / tau)
        }

        if let until = learnUntil {
            for i in 0..<4 where raw[i] > -100 { learnSamples[i].append(raw[i]) }
            if t >= until {
                learnUntil = nil
                learnedResult = learnSamples.enumerated().map { i, s in
                    guard s.count > 20 else { return (tuning.band(i).floorDB, tuning.band(i).ceilDB) }
                    let sorted = s.sorted()
                    let lo = sorted[Int(Double(sorted.count - 1) * 0.10)]
                    let hi = sorted[Int(Double(sorted.count - 1) * 0.98)]
                    return (lo.rounded(), max(lo + 4, hi).rounded())
                }
            }
        }

        // 4. Funzione di attacco (ODF) pesata su 3 bande per beat affidabile anche su mix compressi
        var flux: Float = 0
        if odfCount >= 3 {
            let km = min(1, dtHop / 3.0)
            let bCap = bassFMean == 0 ? fBass : min(fBass, max(bassFMean, 0.08) * 4.0)
            let mCap = midFMean == 0 ? fMid : min(fMid, max(midFMean, 0.3) * 4.0)
            let hCap = highFMean == 0 ? fHigh : min(fHigh, max(highFMean, 0.4) * 4.0)
            bassFMean += (bCap - bassFMean) * km
            midFMean += (mCap - midFMean) * km
            highFMean += (hCap - highFMean) * km
            flux = 0.50 * fBass / max(bassFMean, 0.05)
                 + 0.30 * fMid / max(midFMean, 0.2)
                 + 0.20 * fHigh / max(highFMean, 0.3)
            if levelDB[3] < -75 { flux = 0 }
        }
        // Transienti reali per banda (bassi ≤ 180 Hz, medi/alti > 180 Hz): scattano su ogni attacco, non sul BPM.
        let tLow: Float = (odfCount >= 3 && levelDB[3] >= -72 && levelDB[0] > -68) ? fLowT : 0
        let tHigh: Float = (odfCount >= 3 && levelDB[3] >= -72 && max(levelDB[1], levelDB[2]) > -68) ? fHighT : 0
        lowTransients.step(flux: tLow, dt: dtHop, t: t, ready: odfCount >= 3)
        highTransients.step(flux: tHigh, dt: dtHop, t: t, ready: odfCount >= 3)
        odf[odfCount % odfLen] = flux
        odfCount += 1

        // Soglia adattiva: media e varianza mobili (~1,4 s).
        let k = min(1, dtHop / 1.4)
        odfMean += (flux - odfMean) * k
        odfVar += ((flux - odfMean) * (flux - odfMean) - odfVar) * k

        // Picco del passo precedente (un passo di ritardo, ~11 ms).
        var onset = false
        if odfCount >= 3 {
            let a = odf[(odfCount - 3) % odfLen], b = odf[(odfCount - 2) % odfLen], c = flux
            let sens = tuning.beatSensitivity            // 0 = pochi colpi, 1 = molti
            let thr = odfMean + (2.1 - 1.7 * sens) * sqrt(max(odfVar, 0))
            if b > a && b >= c && b > thr && b > 0.48 && t - lastOnsetT > 0.1 {
                onset = true
                lastOnsetT = t
            }
        }

        // 5. Tempo, 4 volte al secondo.
        hopsSinceTempo += 1
        if hopsSinceTempo >= Int(0.25 / hopTime) {
            hopsSinceTempo = 0
            if t - lastOnsetT > max(2.8, (period > 0 ? period * 4.5 : 3.0)) {
                decayConfidence()
            } else {
                estimateTempo()
            }
        }

        // 6. Impulso beat: orologio agganciato in fase agli attacchi reali (PLL), altrimenti sugli attacchi.
        let decay = Float(max(0.08, min(0.3, (period > 0 ? period : 0.5) * 0.55)))
        pulse *= pow(0.02, dtHop / decay)
        if period > 0 && confidence > 0.15 {
            if onset {
                let err = t - nextBeat
                if err >= -0.055 && err <= 0.055 {
                    // Attacco reale dentro la finestra del beat: scatta sul colpo esatto e riallinea il clock.
                    fire(at: t)
                    nextBeat = t + period
                } else if abs(err) < period * 0.22 {
                    nextBeat += err * 0.22
                }
            }
            if t >= nextBeat {
                fire(at: t)
                while nextBeat <= t { nextBeat += period }
            }
        } else if onset {
            fire(at: t)
        }
    }

    private func fire(at t: Double) {
        guard t - lastPulseT > 0.12 else { return }
        pulse = 1
        lastPulseT = t
    }

    // MARK: - Tempo

    /// Valore dell'inviluppo degli attacchi `back` passi fa (0 = l'ultimo), con interpolazione.
    private func odfAt(back: Double) -> Float {
        let i0 = Int(back), f = Float(back - Double(i0))
        guard i0 + 1 < min(odfCount, odfLen) else { return 0 }
        let mask = odfLen - 1
        let a = odf[(odfCount - 1 - i0) & mask], b = odf[(odfCount - 2 - i0) & mask]
        return a + (b - a) * f
    }

    private func estimateTempo() {
        let hopsPerSec = 1 / hopTime
        let len = min(odfCount, odfLen, Int(8 * hopsPerSec))
        guard len > Int(2.5 * hopsPerSec) else { return }

        // Inviluppo degli ultimi `len` passi, senza la media.
        var x = [Float](repeating: 0, count: len)
        for i in 0..<len { x[i] = odf[(odfCount - len + i) % odfLen] }
        var mean: Float = 0
        vDSP_meanv(x, 1, &mean, vDSP_Length(len))
        var negMean = -mean
        vDSP_vsadd(x, 1, &negMean, &x, 1, vDSP_Length(len))
        var energy: Float = 0
        vDSP_dotpr(x, 1, x, 1, &energy, vDSP_Length(len))
        guard energy > 1e-6 else { decayConfidence(); return }

        // Autocorrelazione normalizzata per ritardi fino a 2,2 s.
        let maxLag = min(len - 2, Int(2.2 * hopsPerSec) + 2)
        var acf = [Float](repeating: 0, count: maxLag + 1)
        x.withUnsafeBufferPointer { p in
            for lag in 1...maxLag {
                var s: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &s, vDSP_Length(len - lag))
                acf[lag] = s / energy * Float(len) / Float(len - lag)
            }
        }
        func A(_ lag: Double) -> Float {
            guard lag >= 1, lag < Double(maxLag) else { return 0 }
            let i = Int(lag), f = Float(lag - Double(i))
            return acf[i] + (acf[i + 1] - acf[i]) * f
        }

        // Candidati nella fascia di tempo scelta (un'ottava): l'ottava giusta la decide la fascia.
        let (lo, hi) = tuning.tempoRange.bounds
        var best = 0.0, bestScore: Float = -1
        var scores: [Float] = []
        var b = lo
        while b < hi {
            let lag = 60 / b * hopsPerSec
            let s = A(lag) + 0.5 * A(2 * lag) + 0.5 * A(lag / 2) + 0.25 * A(4 * lag)
            scores.append(s)
            if s > bestScore { bestScore = s; best = b }
            b += 0.5
        }
        guard best > 0, !scores.isEmpty else { return }
        let avg = scores.reduce(0, +) / Float(scores.count)
        let sd = sqrt(scores.map { ($0 - avg) * ($0 - avg) }.reduce(0, +) / Float(scores.count))
        let peakiness = sd > 0 ? (bestScore - avg) / sd : 0
        let warmup = min(1, Float(len) / Float(5 * hopsPerSec))
        let conf = min(1, max(0, (peakiness - 1.5) / 2.5)) * min(1, max(0, bestScore * 2)) * warmup

        // Rifinitura congiunta di tempo e fase: il pettine di beat che raccoglie più attacchi.
        var bestP = 60 / best, bestPhase = 0.0, bestComb: Float = -1
        var bpm = best - 1.5
        while bpm <= best + 1.5 {
            let p = 60 / bpm * hopsPerSec   // in passi
            var ph = 0.0
            while ph < p {
                var s: Float = 0
                var back = ph
                var w: Float = 1
                while back < Double(len - 2) {
                    s += odfAt(back: back) * w
                    w *= 0.9                     // le battute recenti contano di più
                    back += p
                }
                if s > bestComb { bestComb = s; bestP = p * hopTime; bestPhase = ph }
                ph += 1
            }
            bpm += 0.1
        }

        let t = now
        // Ultima battuta secondo il pettine. L'attacco cade a metà finestra: ~n/2 campioni prima.
        let lastBeat = t - bestPhase * hopTime - Double(n / 2) / sampleRate

        // Isteresi: piccoli spostamenti passano subito (smussati), i salti devono reggere 2 s.
        if period == 0 {
            if conf > 0.2 { period = bestP; nextBeat = predictNext(from: lastBeat, period: bestP, now: t) }
        } else if abs(bestP - period) / period < 0.06 {
            period += (bestP - period) * 0.3
            let target = predictNext(from: lastBeat, period: period, now: t)
            var e = target - nextBeat
            e -= (e / period).rounded() * period
            nextBeat += e * 0.35
        } else {
            if candidate == 0 || abs(bestP - candidate) / candidate > 0.03 { candidate = bestP; candidateSince = t }
            if t - candidateSince > 2 && conf > 0.2 {
                period = candidate
                nextBeat = predictNext(from: lastBeat, period: period, now: t)
                candidate = 0
            }
        }
        confidence += (conf - confidence) * 0.3
        if confidence < 0.08 { period = 0 }
    }

    private func decayConfidence() {
        confidence *= 0.7
        if confidence < 0.08 { period = 0 }
    }

    private func predictNext(from last: Double, period p: Double, now t: Double) -> Double {
        var nb = last
        while nb <= t { nb += p }
        return nb
    }
}

/// Audio "finto" ma musicale, guidato dal clock interno: tiene vivi i visual
/// quando la sincronia è spenta o non c'è nessuna sorgente.
enum SyntheticAudio {
    static func features(time t: Double, bpm: Float) -> AudioFeatures {
        let beatLen = 60.0 / Double(max(bpm, 20))
        let phase = (t / beatLen).truncatingRemainder(dividingBy: 1)
        let pulse = Float(exp(-phase * 6))
        var f = AudioFeatures()
        f.beat = pulse
        // Transienti sintetici sul clock interno: bassi sulla battuta, alti anche sul levare.
        let offPhase = (phase + 0.5).truncatingRemainder(dividingBy: 1)
        f.transientLow = Float(exp(-phase * 14))
        f.transientHigh = max(Float(exp(-offPhase * 16)) * 0.85, Float(exp(-phase * 16)) * 0.55)
        f.transient = max(f.transientLow, f.transientHigh)
        f.transientHit = -1
        f.transientLowHit = -1
        f.transientHighHit = -1
        f.bpm = bpm
        f.tempoConfidence = 1
        f.bass = 0.15 + 0.7 * pulse
        f.mid = Float(0.3 + 0.5 * Modulator.noise1D(t * 0.8 + 3.1))
        f.high = Float(0.2 + 0.6 * Modulator.noise1D(t * 1.7 + 9.4))
        f.level = (f.bass + f.mid + f.high) / 3
        return f
    }
}
