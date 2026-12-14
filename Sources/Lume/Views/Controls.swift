import SwiftUI
import AppKit

// MARK: - Studio Matte

/// Grigi neutri della suite (linee guida "Studio Matte").
enum Matte {
    static let well = Color(white: 0.06)
    static let window = Color(white: 0.09)
    static let page = Color(white: 0.12)
    static let raised = Color(white: 0.165)
    static let raisedHover = Color(white: 0.20)
    static let line = Color.white.opacity(0.09)
    static let lineStrong = Color.white.opacity(0.18)
    static let selection = Color.white.opacity(0.12)
    static let strong = Color(white: 0.94)
    static let soft = Color(white: 0.68)
    static let quiet = Color(white: 0.44)
    static let error = Color(red: 0xC9 / 255, green: 0x6A / 255, blue: 0x63 / 255)
}

/// Pulsante primario: pieno chiaro con testo scuro.
struct PrimaryButtonStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color(white: 0.07))
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(hover || configuration.isPressed ? Color.white : Matte.strong,
                        in: RoundedRectangle(cornerRadius: 7))
            .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
    }
}

/// Pulsante secondario: rialzato, bordo sottile.
struct SecondaryButtonStyle: ButtonStyle {
    var active = false
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(active ? Color.black.opacity(0.88) : Matte.strong)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(active ? Color.white.opacity(hover ? 0.96 : 0.86) : (hover ? Matte.raisedHover : Matte.raised),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Matte.line, lineWidth: 1))
            .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
    }
}

/// Pulsante tondo a simbolo. `on` = acceso: pieno chiaro con simbolo scuro.
struct RoundIconButton: View {
    let symbol: String
    var on = false
    var size: CGFloat = 24
    var help: String = ""
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(on ? Color.black.opacity(0.88) : (hover ? Matte.strong : Matte.soft))
                .frame(width: size, height: size)
                .background(Circle().fill(on ? Color.white.opacity(hover ? 0.96 : 0.86)
                                              : Color.white.opacity(hover ? 0.10 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Cursore dei parametri

/// Cursore 0...1 con i punti chiave scritti sotto (0 al centro, gradi, conteggi...).
/// Se il parametro è collegato mostra anche la fascia in cui si muove e un punto sul valore attuale.
struct ParamSlider: View {
    @Binding var value: Float
    let scale: ParamScale
    /// Fascia di modulazione (da, a) in 0...1.
    var band: (Float, Float)?
    /// Valore effettivo in questo momento, se collegato.
    var live: Float?
    /// Doppio clic sul cursore: torna a questo valore.
    var defaultValue: Float?
    var onReset: (() -> Void)?
    @State private var dragging = false

    private let trackHeight: CGFloat = 3
    private let knob: CGFloat = 12

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let w = geo.size.width - knob
                let x = { (v: Float) in knob / 2 + CGFloat(min(max(v, 0), 1)) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14))
                        .frame(height: trackHeight)
                        .padding(.horizontal, knob / 2)
                    // Tacche dei punti chiave
                    ForEach(Array(scale.ticks.enumerated()), id: \.offset) { _, t in
                        Rectangle().fill(Color.white.opacity(0.28))
                            .frame(width: 1, height: 7)
                            .position(x: x(t.0), y: geo.size.height / 2)
                    }
                    // Riempimento: da sinistra, o dal centro per i parametri con lo 0 a metà
                    let from = scale.centered ? x(0.5) : x(0)
                    let to = x(value)
                    Capsule().fill(dragging ? Matte.strong : Color.white.opacity(0.65))
                        .frame(width: max(abs(to - from), 0.5), height: trackHeight)
                        .position(x: (from + to) / 2, y: geo.size.height / 2)
                    // Fascia di modulazione
                    if let band {
                        let a = x(min(band.0, band.1)), b = x(max(band.0, band.1))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(0.22))
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.35), lineWidth: 1))
                            .frame(width: max(b - a, 2), height: 9)
                            .position(x: (a + b) / 2, y: geo.size.height / 2)
                    }
                    Circle().fill(Matte.strong)
                        .frame(width: knob, height: knob)
                        .position(x: x(value), y: geo.size.height / 2)
                    if let live {
                        Circle().stroke(Color.white, lineWidth: 1.5)
                            .background(Circle().fill(Color.black.opacity(0.6)))
                            .frame(width: 7, height: 7)
                            .position(x: x(live), y: geo.size.height / 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragging = true
                        var v = Float((g.location.x - knob / 2) / max(w, 1))
                        v = min(max(v, 0), 1)
                        // Calamita sullo 0 dei parametri centrati
                        if scale.centered, abs(v - 0.5) < 0.015 { v = 0.5 }
                        value = v
                    }
                    .onEnded { _ in dragging = false })
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    guard let defaultValue else { return }
                    value = defaultValue
                    onReset?()
                })
            }
            .frame(height: 16)
        }
        .accessibilityElement()
        .accessibilityValue(scale.format(value))
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: value = min(1, value + 0.05)
            case .decrement: value = max(0, value - 0.05)
            @unknown default: break
            }
        }
    }
}

/// Scelta fra poche opzioni (Barre / Radiale, Orizzontale / Verticale / 4 parti).
struct ChoiceControl: View {
    @Binding var value: Float
    let options: [String]

    var body: some View {
        let selected = min(options.count - 1, max(0, Int((value * Float(options.count - 1)).rounded())))
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, name in
                Button { value = ParamScale.choiceValue(i, of: options.count) } label: {
                    Text(name)
                        .font(.system(size: 12, weight: i == selected ? .medium : .regular))
                        .foregroundStyle(i == selected ? Matte.strong : Matte.soft)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background(i == selected ? Matte.raised : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(i == selected ? Matte.line : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Matte.well, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Matte.line, lineWidth: 1))
    }
}

/// Escursione del collegamento, da -100% a +100% con lo 0 al centro.
/// Volutamente diversa dal cursore del valore: barra piena che parte dal centro, senza maniglia tonda.
struct AmountControl: View {
    @Binding var amount: Float

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let mid = w / 2
            let x = mid + CGFloat(amount) * mid
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(Matte.well)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Matte.line, lineWidth: 1))
                Rectangle().fill(Color.white.opacity(0.55))
                    .frame(width: abs(x - mid), height: 10)
                    .position(x: (x + mid) / 2, y: geo.size.height / 2)
                Rectangle().fill(Matte.quiet).frame(width: 1, height: geo.size.height)
                    .position(x: mid, y: geo.size.height / 2)
                Rectangle().fill(Matte.strong).frame(width: 2, height: 14)
                    .position(x: x, y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                var v = Float((g.location.x - mid) / mid)
                v = min(max(v, -1), 1)
                if abs(v) < 0.03 { v = 0 }
                amount = v
            })
        }
        .frame(height: 18)
        .accessibilityElement()
        .accessibilityLabel("Escursione")
        .accessibilityValue("\(Int((amount * 100).rounded()))%")
    }
}

// MARK: - Riga di un parametro

/// Un parametro: nome, valore in chiaro, cursore con i punti chiave, collegamento.
/// Il collegamento si accende e si spegne solo dal simbolo a onda.
struct ParamRow: View {
    @Binding var param: Param
    let scale: ParamScale
    /// Non osservato qui: solo il cursore di un parametro collegato si aggiorna coi misuratori.
    let meters: MeterModel
    var defaultValue: Float? = nil
    var onReset: (() -> Void)? = nil

    private var linked: Bool { param.mod.isActive }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(param.name)
                    .font(.system(size: 13))
                    .foregroundStyle(Matte.strong)
                    .lineLimit(1)
                Spacer(minLength: 4)
                EditableValue(value: $param.value, scale: scale)
                    .frame(width: 86, alignment: .trailing)
                if !scale.isChoice {
                    RoundIconButton(symbol: "waveform.path", on: linked, size: 22,
                                    help: linked ? "Scollega da \(param.mod.source.label)" : "Collega a bassi, medi, alti, beat, transienti, LFO…") {
                        param.mod.enabled.toggle()
                    }
                } else {
                    Color.clear.frame(width: 22, height: 22)
                }
            }

            switch scale.kind {
            case .choice(let options):
                ChoiceControl(value: $param.value, options: options)
            case .slider:
                if linked {
                    LiveSlider(param: $param, scale: scale, meters: meters,
                               defaultValue: defaultValue, onReset: onReset)
                } else {
                    ParamSlider(value: $param.value, scale: scale, defaultValue: defaultValue, onReset: onReset)
                }
            }

            if linked { linkPanel }
        }
    }

    private var linkPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Segue")
                    .font(.system(size: 11))
                    .foregroundStyle(Matte.soft)
                    .frame(width: 66, alignment: .leading)
                Picker("Segue", selection: $param.mod.source) {
                    ForEach(Modulation.choices) { Text($0.label).tag($0) }
                }
                .labelsHidden()
            }
            HStack(spacing: 8) {
                Text("Escursione")
                    .font(.system(size: 11))
                    .foregroundStyle(Matte.soft)
                    .frame(width: 66, alignment: .leading)
                AmountControl(amount: $param.mod.amount)
                Text(signedPercent(param.mod.amount))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Matte.strong)
                    .frame(width: 44, alignment: .trailing)
            }
            if param.mod.source.usesRate {
                HStack(spacing: 8) {
                    Text("Velocità")
                        .font(.system(size: 11))
                        .foregroundStyle(Matte.soft)
                        .frame(width: 66, alignment: .leading)
                    ParamSlider(value: $param.mod.rate,
                                scale: ParamScale(ticks: [(0, "lenta"), (1, "veloce")], format: { _ in "" }))
                    Text(periodText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Matte.strong)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
        .padding(10)
        .background(Matte.well, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Matte.line, lineWidth: 1))
    }

    private func signedPercent(_ v: Float) -> String {
        let n = Int((v * 100).rounded())
        return n == 0 ? "0%" : (n > 0 ? "+\(n)%" : "-\(-n)%")
    }

    /// Secondi per un giro dell'LFO (o per un cambio del Casuale).
    private var periodText: String {
        let hz = 0.02 + Double(param.mod.rate * param.mod.rate) * 4.0
        let sec = param.mod.source == .random ? 1 / (hz * 2) : 1 / hz
        return sec >= 10 ? String(format: "%.0f s", sec) : String(format: "%.1f s", sec)
    }
}

/// Cursore di un parametro collegato: mostra la fascia e il valore che cambia dal vivo (20 volte al secondo).
private struct LiveSlider: View {
    @Binding var param: Param
    let scale: ParamScale
    let meters: MeterModel
    var defaultValue: Float?
    var onReset: (() -> Void)?

    var body: some View {
        let lo = param.value
        let hi = min(max(param.value + param.mod.amount, 0), 1)
        let ctx = ModContext(time: meters.time, bass: meters.bass, mid: meters.mid, high: meters.high,
                             level: meters.level, beat: meters.beat, transient: meters.transient)
        let now = Modulator.evaluate(param, ctx)
        ParamSlider(value: $param.value, scale: scale, band: (lo, hi), live: now,
                    defaultValue: defaultValue, onReset: onReset)
    }
}

// MARK: - Valore modificabile

/// Numero scritto in chiaro che si modifica sul posto: doppio clic, il testo resta uguale (unità compresa)
/// e si evidenzia tutto; scrivi il numero nuovo. Invio, Esc o un clic fuori salvano.
struct InlineNumber: View {
    /// Testo mostrato, per esempio "40%" o "120 BPM".
    let display: String
    var alignment: TextAlignment = .trailing
    var color: Color = Matte.soft
    var size: CGFloat = 11
    var help: String = "Doppio clic per scrivere il valore"
    /// Riceve il primo numero scritto (con segno e virgola); se non ce n'è nessuno non cambia niente.
    let onCommit: (Double) -> Void
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool
    /// Rettangolo del campo nella finestra, per capire se un clic cade fuori.
    @State private var fieldRect: CGRect = .zero
    @State private var monitor: Any?

    var body: some View {
        ZStack(alignment: alignment == .trailing ? .trailing : .leading) {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .multilineTextAlignment(alignment)
                    .font(.system(size: size).monospacedDigit())
                    .foregroundStyle(Matte.strong)
                    .background(GeometryReader { g in
                        Color.clear
                            .onAppear { fieldRect = g.frame(in: .global) }
                            .onChange(of: g.frame(in: .global)) { _, r in fieldRect = r }
                    })
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand(perform: commit)
                    .onChange(of: focused) { _, f in if !f { commit() } }
                    .onAppear {
                        // Prendendo il fuoco il campo seleziona tutto il testo: resta solo l'evidenziazione.
                        DispatchQueue.main.async { focused = true }
                        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { e in
                            if let v = e.window?.contentView {
                                let p = CGPoint(x: e.locationInWindow.x, y: v.bounds.height - e.locationInWindow.y)
                                if !fieldRect.contains(p) { commit() }
                            }
                            return e
                        }
                    }
                    .onDisappear(perform: removeMonitor)
            } else {
                Text(display)
                    .font(.system(size: size).monospacedDigit())
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        text = display
                        editing = true
                    }
                    .help(help)
            }
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func commit() {
        guard editing else { return }
        editing = false
        removeMonitor()
        if let n = Self.number(in: text) { onCommit(n) }
    }

    /// Primo numero nel testo, con segno e virgola o punto decimale ("+20%", "1,5 EV", "360°").
    static func number(in s: String) -> Double? {
        let t = s.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
        guard let r = t.range(of: "[-+]?[0-9]*\\.?[0-9]+", options: .regularExpression) else { return nil }
        return Double(t[r])
    }
}

/// Il valore di un parametro accanto al nome, modificabile sul posto.
struct EditableValue: View {
    @Binding var value: Float
    let scale: ParamScale

    var body: some View {
        if scale.isChoice {
            Text(scale.format(value))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Matte.soft)
                .lineLimit(1)
        } else {
            InlineNumber(display: scale.format(value)) { target in
                // Il valore interno è 0...1: si cerca quello che, scritto come lo mostra la scala, è più vicino al numero.
                var best = value
                var bestErr = Double.infinity
                for i in 0...2000 {
                    let v = Float(i) / 2000
                    let shown = InlineNumber.number(in: scale.format(v)) ?? 0
                    let err = abs(shown - target)
                    if err < bestErr - 1e-9 { bestErr = err; best = v }
                }
                value = best
            }
        }
    }
}
