import SwiftUI

/// Pulsante "Regola" della barra Audio: apre la finestrella per tarare l'ascolto.
struct AudioTuningButton: View {
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: { Label("Regola", systemImage: "slider.horizontal.3") }
            .buttonStyle(SecondaryButtonStyle(active: open))
            .help("Quale livello vale 0 e quale 100 per bassi, medi, alti e totale; beat e tempo")
            .popover(isPresented: $open, arrowEdge: .top) {
                AudioTuningView()
                    .preferredColorScheme(.dark)
                    .tint(.white)
                    .focusEffectDisabled()
            }
    }
}

/// Taratura dell'ascolto. Per ogni sorgente si sceglie il range in dB che diventa 0-100:
/// sotto lo 0 il valore resta 0, sopra il 100 resta 100.
struct AudioTuningView: View {
    @Environment(AppState.self) private var state

    private let bandHints = ["25-150 Hz", "150 Hz-2 kHz", "2-12 kHz", "tutto"]

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Regola l'ascolto").font(.system(size: 15, weight: .semibold)).foregroundStyle(Matte.strong)
                Spacer()
                LearnButton(meters: state.meters) { state.learnAudioRanges(seconds: 8) }
            }

            ForEach(0..<4, id: \.self) { i in
                BandTuningRow(index: i, name: AudioTuning.names[i], hint: bandHints[i],
                              band: $state.audioTuning.bands[i], meters: state.meters)
                if i < 3 { Rectangle().fill(Matte.line).frame(height: 1) }
            }

            Rectangle().fill(Matte.lineStrong).frame(height: 1)
            BeatTuningSection()
        }
        .padding(16)
        .frame(width: 460)
        .background(Matte.page)
    }
}

private struct LearnButton: View {
    let meters: MeterModel
    let action: () -> Void
    var body: some View {
        if let p = meters.learnProgress {
            HStack(spacing: 6) {
                ProgressView(value: Double(p)).frame(width: 80).tint(.white)
                Text("Ascolto…").font(.system(size: 11)).foregroundStyle(Matte.soft)
            }
        } else {
            Button(action: action) { Label("Impara (8 s)", systemImage: "ear") }
                .buttonStyle(SecondaryButtonStyle())
                .help("Fai suonare un pezzo tipico per 8 secondi: il punto basso diventa 0, il picco 100, per tutte e quattro le sorgenti.")
        }
    }
}

private struct BandTuningRow: View {
    let index: Int
    let name: String
    let hint: String
    @Binding var band: BandRange
    let meters: MeterModel

    private var output: Float {
        [meters.bass, meters.mid, meters.high, meters.level][index]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Matte.strong)
                Text(hint).font(.system(size: 11)).foregroundStyle(Matte.quiet)
                Spacer()
                Button { band.auto.toggle() } label: { Text("Auto").font(.system(size: 11, weight: .medium)) }
                    .buttonStyle(PillToggleStyle(on: band.auto))
                    .help(band.auto ? "Auto acceso: 0 e 100 seguono da soli il fondo e i picchi degli ultimi secondi. Trascina una tacca per sceglierle tu."
                                    : "Range scelto da te. Premi per tornare all'automatico.")
                    .accessibilityValue(band.auto ? "acceso" : "spento")
                // Valore che esce, 0-100
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.10))
                    RoundedRectangle(cornerRadius: 2).fill(Matte.strong)
                        .frame(width: 60 * CGFloat(min(max(output, 0), 1)))
                }
                .frame(width: 60, height: 6)
                Text("\(Int((output * 100).rounded()))")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Matte.strong)
                    .frame(width: 26, alignment: .trailing)
            }
            DBRangeBar(level: meters.levelDB[index],
                       lo: band.auto ? meters.rangeLo[index] : band.floorDB,
                       hi: band.auto ? meters.rangeHi[index] : band.ceilDB,
                       isAuto: band.auto) { lo, hi in
                band.auto = false
                band.floorDB = lo
                band.ceilDB = hi
            }
            HStack(spacing: 8) {
                Text("Rilascio").font(.system(size: 11)).foregroundStyle(Matte.soft)
                    .frame(width: 58, alignment: .leading)
                ParamSlider(value: $band.release,
                            scale: ParamScale(ticks: [(0, "scende subito"), (1, "scende piano")],
                                              format: { _ in "" }))
                Text(String(format: "%.2f s", 0.03 + Double(band.release * band.release) * 0.8))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Matte.soft)
                    .frame(width: 48, alignment: .trailing)
            }
        }
    }
}

/// Scala in dB da -90 a 0 con il livello di adesso, la fascia 0-100 e le due tacche trascinabili.
private struct DBRangeBar: View {
    let level: Float
    let lo: Float
    let hi: Float
    let isAuto: Bool
    let onChange: (Float, Float) -> Void

    private let minDB: Float = -90, maxDB: Float = 0
    @State private var dragStart: (Float, Float)?

    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (db: Float) in CGFloat((min(max(db, minDB), maxDB) - minDB) / (maxDB - minDB)) * w }
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(Matte.well)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Matte.line, lineWidth: 1))
                    // Livello di adesso
                    Rectangle().fill(Color.white.opacity(0.30))
                        .frame(width: x(level), height: 8)
                        .position(x: x(level) / 2, y: 11)
                    // Fascia 0-100
                    Rectangle().fill(Color.white.opacity(isAuto ? 0.08 : 0.14))
                        .frame(width: max(2, x(hi) - x(lo)), height: 22)
                        .position(x: (x(lo) + x(hi)) / 2, y: 11)
                    handle("0", at: x(lo))
                    handle("100", at: x(hi))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        let start = dragStart ?? (lo, hi)
                        if dragStart == nil { dragStart = start }
                        let db = { (px: CGFloat) in Float(px / w) * (maxDB - minDB) + minDB }
                        let grabbed = db(g.startLocation.x)
                        let target = min(max(db(g.location.x), minDB), maxDB).rounded()
                        // Si sposta la tacca più vicina a dove è partito il trascinamento.
                        if abs(grabbed - start.0) <= abs(grabbed - start.1) {
                            onChange(min(target, start.1 - 3), start.1)
                        } else {
                            onChange(start.0, max(target, start.0 + 3))
                        }
                    }
                    .onEnded { _ in dragStart = nil })
            }
            .frame(height: 22)
            HStack {
                ForEach([-90, -70, -50, -30, -10], id: \.self) { d in
                    Text("\(d) dB").font(.system(size: 9).monospacedDigit()).foregroundStyle(Matte.quiet)
                    if d != -10 { Spacer() }
                }
                Spacer()
                Text("0 = \(Int(lo)) dB  ·  100 = \(Int(hi)) dB")
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(Matte.soft)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Range")
        .accessibilityValue("0 a \(Int(lo)) dB, 100 a \(Int(hi)) dB, livello \(Int(level)) dB")
    }

    private func handle(_ label: String, at x: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(isAuto ? Matte.soft : Matte.strong).frame(width: 2, height: 22)
            Text(label)
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.black.opacity(0.85))
                .padding(.horizontal, 3)
                .background(isAuto ? Matte.soft : Matte.strong, in: RoundedRectangle(cornerRadius: 3))
                .offset(y: -1)
        }
        .position(x: x, y: 11)
        .allowsHitTesting(false)
    }
}

private struct BeatTuningSection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 10) {
            Text("Beat e tempo").font(.system(size: 13, weight: .medium)).foregroundStyle(Matte.strong)
            HStack(spacing: 8) {
                Text("Fascia di tempo").font(.system(size: 11)).foregroundStyle(Matte.soft)
                    .frame(width: 92, alignment: .leading)
                ChoiceControl(value: Binding(
                    get: { ParamScale.choiceValue(TempoRange.allCases.firstIndex(of: state.audioTuning.tempoRange) ?? 1,
                                                  of: TempoRange.allCases.count) },
                    set: { v in
                        let i = Int((v * Float(TempoRange.allCases.count - 1)).rounded())
                        state.audioTuning.tempoRange = TempoRange.allCases[max(0, min(TempoRange.allCases.count - 1, i))]
                    }),
                    options: TempoRange.allCases.map { "\($0.label) BPM" })
            }
            HStack(spacing: 8) {
                Text("Sensibilità").font(.system(size: 11)).foregroundStyle(Matte.soft)
                    .frame(width: 92, alignment: .leading)
                ParamSlider(value: $state.audioTuning.beatSensitivity,
                            scale: ParamScale(ticks: [(0, "solo colpi netti"), (1, "anche deboli")], format: { _ in "" }))
            }
            TempoReadout(meters: state.meters)
        }
    }
}

private struct TempoReadout: View {
    @Environment(AppState.self) private var state
    let meters: MeterModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Tempo sentito").font(.system(size: 11)).foregroundStyle(Matte.soft)
                .frame(width: 92, alignment: .leading)
            if !state.audioSync || state.audioSource == .none {
                Text("sincronia audio spenta: batte il tempo interno").font(.system(size: 12)).foregroundStyle(Matte.quiet)
            } else if meters.bpm > 0 {
                Text(String(format: "%.1f BPM", meters.bpm))
                    .font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Matte.strong)
                Text(meters.tempoConfidence > 0.6 ? "sicuro" : "incerto")
                    .font(.system(size: 11)).foregroundStyle(Matte.quiet)
                Spacer()
                Button("Usa come BPM interno") { state.bpm = (meters.bpm * 10).rounded() / 10 }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Il tempo interno (usato senza audio) prende questo valore")
            } else {
                Text("ancora non chiaro: i beat seguono i colpi").font(.system(size: 12)).foregroundStyle(Matte.quiet)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Pulsantino acceso/spento: pieno chiaro quando è acceso, come il simbolo del collegamento.
struct PillToggleStyle: ButtonStyle {
    let on: Bool
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(on ? Color.black.opacity(0.88) : Matte.soft)
            .padding(.horizontal, 9)
            .frame(height: 20)
            .background(on ? Color.white.opacity(hover ? 0.96 : 0.86) : Color.white.opacity(hover ? 0.10 : 0.04), in: Capsule())
            .overlay(Capsule().stroke(on ? Color.clear : Matte.line, lineWidth: 1))
            .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
    }
}
