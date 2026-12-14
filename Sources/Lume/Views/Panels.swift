import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Barra laterale: livelli ed effetti

/// Posizione delle righe di livelli ed effetti, per accendere e spegnere trascinando.
private struct RowFramesKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Accendi/spegni "a pennello": premi su un interruttore e trascina sulle altre righe dello stesso elenco,
/// tutte prendono lo stato della prima (come gli slot degli effetti in Logic Pro).
final class TogglePaint: ObservableObject {
    enum Target { case layers, effects, oneshots }
    var target: Target = .layers
    var value = false
    var frames: [UUID: CGRect] = [:]
    var touched: Set<UUID> = []
}

struct SidebarView: View {
    @Environment(AppState.self) private var state
    @StateObject private var paint = TogglePaint()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header("Livelli") {
                    Menu {
                        ForEach(GeneratorKind.allCases) { k in
                            Button { state.addLayer(k) } label: { Label(k.label, systemImage: k.icon) }
                        }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Aggiungi un livello")
                    .accessibilityLabel("Aggiungi un livello")
                }

                VStack(spacing: 1) {
                    // Mostrati al contrario: l'ultimo renderizzato sta in cima, come in Photoshop.
                    ForEach(Array(state.layers.reversed())) { layer in
                        LayerRow(id: layer.id, kind: layer.kind, enabled: layer.enabled,
                                 blend: layer.blend, selected: state.selection == .layer(layer.id))
                            .equatable()
                    }
                }

                header("Effetti") {
                    Menu {
                        ForEach(EffectKind.allCases) { k in
                            Button { state.addEffect(k) } label: { Label(k.label, systemImage: k.icon) }
                        }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Aggiungi un effetto")
                    .accessibilityLabel("Aggiungi un effetto")
                }

                VStack(spacing: 1) {
                    ForEach(state.effects) { effect in
                        EffectRow(id: effect.id, kind: effect.kind, enabled: effect.enabled,
                                  selected: state.selection == .effect(effect.id))
                            .equatable()
                    }
                }

                Rectangle().fill(Matte.line).frame(height: 1)

                header("Oneshot") {
                    Menu {
                        ForEach(OneshotKind.allCases) { k in
                            Button { state.addOneshot(k) } label: { Label(k.label, systemImage: k.icon) }
                        }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Aggiungi un effetto master Oneshot (comandato da tastiera, sempre sopra a tutto)")
                    .accessibilityLabel("Aggiungi un effetto Oneshot")
                }

                VStack(spacing: 1) {
                    ForEach(state.oneshots) { os in
                        OneshotRow(id: os.id, kind: os.kind, enabled: os.enabled, blend: os.blend,
                                   hotkey: os.hotkey,
                                   active: state.activeOneshotIDs.contains(os.id),
                                   capturing: state.capturingHotkey == .oneshot(os.id),
                                   selected: state.selection == .oneshot(os.id))
                            .equatable()
                    }
                }
            }
            .padding(14)
            .coordinateSpace(name: "sidebar")
            .onPreferenceChange(RowFramesKey.self) { paint.frames = $0 }
        }
        .scrollIndicators(.never)
        .background(Matte.window)
        .environmentObject(paint)
    }

    private func header<Content: View>(_ title: String, @ViewBuilder trailing: () -> Content) -> some View {
        HStack {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Matte.strong)
            Spacer()
            trailing()
        }
    }
}

struct LayerRow: View, Equatable {
    @Environment(AppState.self) private var state
    let id: UUID
    let kind: GeneratorKind
    let enabled: Bool
    let blend: BlendMode
    let selected: Bool

    static func == (lhs: LayerRow, rhs: LayerRow) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.enabled == rhs.enabled
            && lhs.blend == rhs.blend && lhs.selected == rhs.selected
    }

    var body: some View {
        HStack(spacing: 6) {
            PaintToggle(symbol: enabled ? "eye" : "eye.slash", on: false, dim: !enabled,
                        help: enabled ? "Nascondi il livello" : "Mostra il livello",
                        target: .layers, id: id, isOn: enabled)
            Image(systemName: kind.icon)
                .frame(width: 18)
                .foregroundStyle(enabled ? Matte.strong : Matte.quiet)
            VStack(alignment: .leading, spacing: 0) {
                Text(kind.label).font(.system(size: 13)).lineLimit(1)
                    .foregroundStyle(enabled ? Matte.strong : Matte.quiet)
                Text(blend.label).font(.system(size: 11)).foregroundStyle(Matte.quiet)
            }
            Spacer()
            RoundIconButton(symbol: "chevron.up", size: 20, help: "Sposta sopra") { state.moveLayer(id, by: 1) }
            RoundIconButton(symbol: "chevron.down", size: 20, help: "Sposta sotto") { state.moveLayer(id, by: -1) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(selected ? Matte.selection : Color.clear)
        .contentShape(Rectangle())
        .background(GeometryReader { g in
            Color.clear.preference(key: RowFramesKey.self, value: [id: g.frame(in: .named("sidebar"))])
        })
        .onTapGesture { state.selection = .layer(id) }
        .contextMenu {
            Button("Duplica") { state.duplicateLayer(id) }
            Button("Elimina", role: .destructive) { state.removeLayer(id) }
        }
    }
}

struct EffectRow: View, Equatable {
    @Environment(AppState.self) private var state
    let id: UUID
    let kind: EffectKind
    let enabled: Bool
    let selected: Bool

    static func == (lhs: EffectRow, rhs: EffectRow) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.enabled == rhs.enabled && lhs.selected == rhs.selected
    }

    var body: some View {
        HStack(spacing: 6) {
            PaintToggle(symbol: "power", on: enabled, dim: false,
                        help: enabled ? "Spegni l'effetto" : "Accendi l'effetto",
                        target: .effects, id: id, isOn: enabled)
            Image(systemName: kind.icon)
                .frame(width: 18)
                .foregroundStyle(enabled ? Matte.strong : Matte.quiet)
            Text(kind.label).font(.system(size: 13)).lineLimit(1)
                .foregroundStyle(enabled ? Matte.strong : Matte.quiet)
            Spacer()
            RoundIconButton(symbol: "chevron.up", size: 20, help: "Sposta prima") { state.moveEffect(id, by: -1) }
            RoundIconButton(symbol: "chevron.down", size: 20, help: "Sposta dopo") { state.moveEffect(id, by: 1) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(selected ? Matte.selection : Color.clear)
        .contentShape(Rectangle())
        .background(GeometryReader { g in
            Color.clear.preference(key: RowFramesKey.self, value: [id: g.frame(in: .named("sidebar"))])
        })
        .onTapGesture { state.selection = .effect(id) }
        .contextMenu {
            Button("Elimina", role: .destructive) { state.removeEffect(id) }
        }
    }
}

struct OneshotRow: View, Equatable {
    @Environment(AppState.self) private var state
    let id: UUID
    let kind: OneshotKind
    let enabled: Bool
    let blend: BlendMode
    let hotkey: String?
    let active: Bool
    let capturing: Bool
    let selected: Bool
    @State private var hover = false

    static func == (lhs: OneshotRow, rhs: OneshotRow) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.enabled == rhs.enabled
            && lhs.blend == rhs.blend && lhs.hotkey == rhs.hotkey
            && lhs.active == rhs.active && lhs.capturing == rhs.capturing
            && lhs.selected == rhs.selected
    }

    var body: some View {
        HStack(spacing: 5) {
            PaintToggle(symbol: "power", on: enabled, dim: false,
                        help: enabled ? "Disattiva l'effetto Oneshot" : "Attiva l'effetto Oneshot",
                        target: .oneshots, id: id, isOn: enabled)
            Image(systemName: kind.icon)
                .frame(width: 16)
                .foregroundStyle(active ? Color.white : (enabled ? Matte.strong : Matte.quiet))
            VStack(alignment: .leading, spacing: 0) {
                Text(kind.label).font(.system(size: 12.5, weight: active ? .semibold : .regular)).lineLimit(1)
                    .foregroundStyle(active ? Color.white : (enabled ? Matte.strong : Matte.quiet))
                Text(blend.label).font(.system(size: 10.5)).foregroundStyle(Matte.quiet)
            }
            Spacer(minLength: 2)
            hotkeyBadge
            RoundIconButton(symbol: "chevron.up", size: 18, help: "Sposta prima") { state.moveOneshot(id, by: -1) }
            RoundIconButton(symbol: "chevron.down", size: 18, help: "Sposta dopo") { state.moveOneshot(id, by: 1) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(active ? Color.white.opacity(0.20) : (selected ? Matte.selection : Color.clear))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(capturing ? Color.white : (active ? Color.white.opacity(0.45) : .clear), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .background(GeometryReader { g in
            Color.clear.preference(key: RowFramesKey.self, value: [id: g.frame(in: .named("sidebar"))])
        })
        .onHover { h in hover = h }
        .onTapGesture { state.selection = .oneshot(id) }
        .contextMenu {
            Button("Attiva adesso") { state.pressOneshot(id) }
            Button("Duplica") { state.duplicateOneshot(id) }
            Divider()
            Button(hotkey == nil ? "Assegna tasto…" : "Cambia tasto (\(hotkey!))…") {
                state.beginHotkeyCapture(for: .oneshot(id))
            }
            if let key = hotkey {
                Button("Togli tasto (\(key))") { state.setOneshotHotkey(id, key: nil) }
            }
            Divider()
            Button("Elimina", role: .destructive) { state.removeOneshot(id) }
        }
    }

    @ViewBuilder
    private var hotkeyBadge: some View {
        let hasKey = hotkey != nil
        let fg: Color = capturing ? Color.black.opacity(0.9) : (hasKey ? Matte.strong : Matte.quiet)
        let bg: Color = capturing ? Color.white : Color.white.opacity(hasKey ? 0.14 : 0.04)
        let border: Color = capturing ? Color.white : Matte.lineStrong
        let helpText: String = capturing
            ? "Premi un tasto da assegnare (Backspace per togliere, Esc per annullare)"
            : (hotkey.map { "Tasto «\($0)»: clic col mouse per cambiare" } ?? "Clic col mouse per assegnare un tasto tastiera")

        Button { state.toggleHotkeyCapture(for: .oneshot(id)) } label: {
            Group {
                if capturing {
                    Text("Premi…")
                } else if let key = hotkey {
                    Text(key)
                } else {
                    Image(systemName: "keyboard")
                }
            }
            .font(.system(size: 9.5, weight: .semibold).monospaced())
            .foregroundStyle(fg)
            .padding(.horizontal, capturing ? 5 : 4)
            .frame(minWidth: 18, minHeight: 16)
            .background(bg, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .opacity(capturing || hasKey || hover ? 1 : 0.45)
        .help(helpText)
    }
}

/// Interruttore di una riga: clic per cambiare, oppure premi e trascina sulle altre righe.
private struct PaintToggle: View {
    @Environment(AppState.self) private var state
    @EnvironmentObject var paint: TogglePaint
    let symbol: String
    let on: Bool
    let dim: Bool
    let help: String
    let target: TogglePaint.Target
    let id: UUID
    let isOn: Bool
    @State private var hover = false
    @State private var dragging = false
    private let size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(on ? Color.black.opacity(0.88) : (hover ? Matte.strong : (dim ? Matte.quiet : Matte.soft)))
            .frame(width: size, height: size)
            .background(Circle().fill(on ? Color.white.opacity(hover ? 0.96 : 0.86)
                                          : Color.white.opacity(hover ? 0.10 : 0)))
            .contentShape(Circle())
            .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("sidebar"))
                .onChanged { g in
                    if !dragging {
                        dragging = true
                        paint.target = target
                        paint.value = !isOn
                        paint.touched = [id]
                        set(id, paint.value)
                    }
                    for (rid, f) in paint.frames where f.minY <= g.location.y && g.location.y <= f.maxY {
                        if !paint.touched.contains(rid), set(rid, paint.value) { paint.touched.insert(rid) }
                    }
                }
                .onEnded { _ in dragging = false; paint.touched = [] })
            .help(help)
            .accessibilityElement()
            .accessibilityLabel(help)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { _ = set(id, !isOn) }
    }

    /// Cambia lo stato solo se la riga è dello stesso elenco di quella da cui si è partiti.
    @discardableResult
    private func set(_ rid: UUID, _ v: Bool) -> Bool {
        switch paint.target {
        case .layers:
            guard let b = state.layerBinding(rid) else { return false }
            if b.wrappedValue.enabled != v { b.wrappedValue.enabled = v }
        case .effects:
            guard let b = state.effectBinding(rid) else { return false }
            if b.wrappedValue.enabled != v { b.wrappedValue.enabled = v }
        case .oneshots:
            guard let b = state.oneshotBinding(rid) else { return false }
            if b.wrappedValue.enabled != v { b.wrappedValue.enabled = v }
        }
        return true
    }
}

// MARK: - Ispettore parametri

struct InspectorView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch state.selection {
                case .layer(let id):
                    if let b = state.layerBinding(id) { LayerInspector(layer: b) } else { placeholder }
                case .effect(let id):
                    if let b = state.effectBinding(id) { EffectInspector(effect: b) } else { placeholder }
                case .oneshot(let id):
                    if let b = state.oneshotBinding(id) { OneshotInspector(oneshot: b) } else { placeholder }
                case nil:
                    placeholder
                }
            }
            .padding(14)
        }
        .scrollIndicators(.never)
        .background(Matte.window)
    }

    private var placeholder: some View {
        Text("Nessuna selezione").font(.system(size: 14, weight: .semibold)).foregroundStyle(Matte.quiet)
    }
}

/// Collega ParamRow ai misuratori dello stato.
private struct InspectorParam: View {
    @Environment(AppState.self) private var state
    @Binding var param: Param
    let scale: ParamScale
    /// Valore iniziale, per il doppio clic sul cursore.
    var defaultValue: Float?
    var onReset: (() -> Void)?

    var body: some View {
        ParamRow(param: $param, scale: scale,
                 meters: state.meters,
                 defaultValue: defaultValue, onReset: onReset)
    }
}

private func defScale(_ defs: [ParamDef], _ i: Int) -> ParamScale {
    i < defs.count ? defs[i].scale : .percent
}

private func defValue(_ defs: [ParamDef], _ i: Int) -> Float? {
    i < defs.count ? defs[i].value : nil
}

/// Sottotitolo discreto per raggruppare i controlli nell'Ispettore di destra.
private func inspectorSectionHeader(_ title: String) -> some View {
    Text(title.uppercased())
        .font(.system(size: 10.5, weight: .semibold))
        .tracking(0.8)
        .foregroundStyle(Matte.quiet)
        .padding(.top, 2)
}

struct LayerInspector: View {
    @Environment(AppState.self) private var state
    @Binding var layer: Layer

    private func reset(_ i: Int) -> (() -> Void)? {
        guard i == layer.kind.rotationRateIndex else { return nil }
        let id = layer.id
        return { state.resetRotation(id) }
    }

    var body: some View {
        HStack {
            Label(layer.kind.label, systemImage: layer.kind.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Matte.strong)
            Spacer()
            RoundIconButton(symbol: "dice", size: 26, help: "Valori casuali") { state.randomizeSelected() }
        }
        if layer.kind == .image {
            HStack(spacing: 8) {
                Button(layer.imagePath == nil ? "Scegli immagine…" : "Cambia…") { state.chooseImage(for: layer.id) }
                    .buttonStyle(SecondaryButtonStyle())
                Text(layer.imagePath.map { ($0 as NSString).lastPathComponent } ?? "Nessuna immagine")
                    .font(.system(size: 11)).foregroundStyle(Matte.quiet)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        if layer.kind == .reactionDiffusion {
            HStack(spacing: 8) {
                Button { state.resetReactionDiffusion(layer.id) } label: {
                    Label("Risemina", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(SecondaryButtonStyle())
                .help("Rigenera i semi chimici della simulazione Gray-Scott")
                Spacer()
            }
        }

        Rectangle().fill(Matte.line).frame(height: 1)
        inspectorSectionHeader("Composizione")
        HStack {
            Text("Fusione").font(.system(size: 13)).foregroundStyle(Matte.strong)
            Spacer()
            Picker("Fusione", selection: $layer.blend) {
                ForEach(BlendMode.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
        InspectorParam(param: $layer.opacity, scale: .percent, defaultValue: 1)

        Rectangle().fill(Matte.line).frame(height: 1)
        inspectorSectionHeader("Colore")
        InspectorParam(param: $layer.hue, scale: .degrees, defaultValue: 0.55)
        let colorIdx = layer.kind.colorParamIndices.filter { layer.params.indices.contains($0) }
        ForEach(colorIdx, id: \.self) { i in
            InspectorParam(param: $layer.params[i], scale: defScale(layer.kind.paramDefs, i),
                           defaultValue: defValue(layer.kind.paramDefs, i), onReset: reset(i))
        }
        if colorIdx.count == 2 && layer.kind.usesPalette {
            PaletteStrip(hue: layer.hue.value, sat: layer.params[colorIdx[0]].value,
                         span: layer.params[colorIdx[1]].value)
        }

        ForEach(Array(layer.kind.paramSections.enumerated()), id: \.offset) { _, section in
            let indices = section.indices.filter { layer.params.indices.contains($0) }
            if !indices.isEmpty {
                Rectangle().fill(Matte.line).frame(height: 1)
                inspectorSectionHeader(section.title)
                ForEach(indices, id: \.self) { i in
                    InspectorParam(param: $layer.params[i], scale: defScale(layer.kind.paramDefs, i),
                                   defaultValue: defValue(layer.kind.paramDefs, i), onReset: reset(i))
                }
            }
        }

        if layer.kind.usesMotion {
            Rectangle().fill(Matte.line).frame(height: 1)
            inspectorSectionHeader("Movimento")
            ForEach(Array(layer.motion.indices), id: \.self) { i in
                InspectorParam(param: $layer.motion[i], scale: defScale(MotionDefs.all, i),
                               defaultValue: defValue(MotionDefs.all, i))
            }
        }
    }
}

/// Anteprima dei colori che il livello usa: Tonalità, Saturazione e Gradiente insieme.
/// Stessa formula della palette negli shader (`palG`).
struct PaletteStrip: View {
    let hue: Float
    let sat: Float
    let span: Float

    var body: some View {
        Canvas { ctx, size in
            let steps = 64
            let w = size.width / CGFloat(steps)
            for i in 0..<steps {
                let t = (Double(i) + 0.5) / Double(steps)
                let rect = CGRect(x: CGFloat(i) * w, y: 0, width: w + 0.5, height: size.height)
                ctx.fill(Path(rect), with: .color(color(at: t)))
            }
        }
        .frame(height: 10)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .padding(.horizontal, 6)
        .accessibilityLabel("Anteprima dei colori del livello")
    }

    private func color(at t: Double) -> Color {
        let x = 0.5 + (t - 0.5) * Double(span) * 2 + Double(hue)
        let c = [0.0, 0.33, 0.67].map { 0.5 + 0.5 * cos(2 * Double.pi * (x + $0)) }
        let l = c[0] * 0.299 + c[1] * 0.587 + c[2] * 0.114
        let s = Double(sat)
        return Color(red: l + (c[0] - l) * s, green: l + (c[1] - l) * s, blue: l + (c[2] - l) * s)
    }
}

struct EffectInspector: View {
    @Environment(AppState.self) private var state
    @Binding var effect: Effect

    var body: some View {
        HStack {
            Label(effect.kind.label, systemImage: effect.kind.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Matte.strong)
            Spacer()
            RoundIconButton(symbol: "power", on: effect.enabled, size: 26,
                            help: effect.enabled ? "Spegni l'effetto" : "Accendi l'effetto") { effect.enabled.toggle() }
            RoundIconButton(symbol: "dice", size: 26, help: "Valori casuali") { state.randomizeSelected() }
        }
        ForEach(Array(effect.kind.paramSections.enumerated()), id: \.offset) { _, section in
            let indices = section.indices.filter { effect.params.indices.contains($0) }
            if !indices.isEmpty {
                Rectangle().fill(Matte.line).frame(height: 1)
                inspectorSectionHeader(section.title)
                ForEach(indices, id: \.self) { i in
                    InspectorParam(param: $effect.params[i], scale: defScale(effect.kind.paramDefs, i),
                                   defaultValue: defValue(effect.kind.paramDefs, i),
                                   onReset: i == effect.kind.rotationRateIndex ? { [id = effect.id] in state.resetRotation(id) } : nil)
                }
            }
        }
    }
}

struct OneshotInspector: View {
    @Environment(AppState.self) private var state
    @Binding var oneshot: OneshotEffect

    var body: some View {
        let isActive = state.activeOneshotIDs.contains(oneshot.id)
        let capturing = state.capturingHotkey == .oneshot(oneshot.id)

        HStack {
            Label(oneshot.kind.label, systemImage: oneshot.kind.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Matte.strong)
            Spacer()
            RoundIconButton(symbol: "power", on: oneshot.enabled, size: 26,
                            help: oneshot.enabled ? "Disattiva" : "Attiva") { oneshot.enabled.toggle() }
            RoundIconButton(symbol: "dice", size: 26, help: "Valori casuali") { state.randomizeSelected() }
        }

        // Pad di prova col mouse (supporta clic e tieni premuto esattamente come la tastiera)
        OneshotTriggerPad(oneshot: oneshot, active: isActive)

        Rectangle().fill(Matte.line).frame(height: 1)
        inspectorSectionHeader("Controllo")

        // Tasto tastiera (modificabile solo col mouse)
        HStack {
            Text("Tasto").font(.system(size: 13)).foregroundStyle(Matte.strong)
            Spacer()
            Button { state.toggleHotkeyCapture(for: .oneshot(oneshot.id)) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "keyboard").font(.system(size: 11))
                    Text(capturing ? "Premi un tasto…" : (oneshot.hotkey ?? "Assegna…"))
                        .font(.system(size: 12, weight: .semibold).monospaced())
                }
                .foregroundStyle(capturing ? Color.black.opacity(0.9) : Matte.strong)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(capturing ? Color.white : Matte.raised, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(capturing ? Color.white : Matte.lineStrong, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Clic col mouse per assegnare o cambiare il tasto (Backspace per togliere, Esc per annullare)")

            if let key = oneshot.hotkey, !capturing {
                RoundIconButton(symbol: "xmark", size: 20, help: "Togli tasto (\(key))") {
                    state.setOneshotHotkey(oneshot.id, key: nil)
                }
            }
        }

        // Comando: Impulso / Tieni / Interruttore
        VStack(alignment: .leading, spacing: 5) {
            Text("Comando").font(.system(size: 13)).foregroundStyle(Matte.strong)
            HStack(spacing: 0) {
                ForEach(OneshotTrigger.allCases) { mode in
                    let sel = oneshot.trigger == mode
                    Button { oneshot.trigger = mode } label: {
                        Text(mode.label)
                            .font(.system(size: 12, weight: sel ? .medium : .regular))
                            .foregroundStyle(sel ? Matte.strong : Matte.soft)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .background(sel ? Matte.raised : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(sel ? Matte.line : .clear, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Matte.well, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Matte.line, lineWidth: 1))
        }

        Rectangle().fill(Matte.line).frame(height: 1)
        inspectorSectionHeader("Composizione")

        // Metodo di fusione
        HStack {
            Text("Fusione").font(.system(size: 13)).foregroundStyle(Matte.strong)
            Spacer()
            Picker("Fusione", selection: $oneshot.blend) {
                ForEach(BlendMode.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }

        InspectorParam(param: $oneshot.opacity, scale: .percent, defaultValue: 1)
        if oneshot.kind.usesHue {
            InspectorParam(param: $oneshot.hue, scale: .degrees, defaultValue: 0.55)
        }

        ForEach(Array(oneshot.kind.paramSections.enumerated()), id: \.offset) { _, section in
            let indices = section.indices.filter { oneshot.params.indices.contains($0) }
            if !indices.isEmpty {
                Rectangle().fill(Matte.line).frame(height: 1)
                inspectorSectionHeader(section.title)
                ForEach(indices, id: \.self) { i in
                    InspectorParam(param: $oneshot.params[i], scale: defScale(oneshot.kind.paramDefs, i),
                                   defaultValue: defValue(oneshot.kind.paramDefs, i))
                }
            }
        }
    }
}

/// Pulsante tattile nell'Ispettore per provare/attivare un Oneshot anche col mouse.
private struct OneshotTriggerPad: View {
    @Environment(AppState.self) private var state
    let oneshot: OneshotEffect
    let active: Bool
    @State private var pressing = false
    @State private var hover = false

    private var title: String {
        let keySuffix = oneshot.hotkey.map { "  [\($0)]" } ?? ""
        switch oneshot.trigger {
        case .impulse: return "Attiva" + keySuffix
        case .hold: return (pressing ? "Attivo" : "Tieni premuto") + keySuffix
        case .toggle: return (active ? "Acceso · spegni" : "Accendi") + keySuffix
        }
    }

    var body: some View {
        let lit = active || pressing
        HStack(spacing: 6) {
            Image(systemName: oneshot.kind.icon).font(.system(size: 12, weight: .semibold))
            Text(title).font(.system(size: 12.5, weight: .semibold))
        }
        .foregroundStyle(lit ? Color.black.opacity(0.9) : Matte.strong)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background(lit ? Color.white.opacity(0.92) : (hover ? Matte.raisedHover : Matte.raised),
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(lit ? Color.white : Matte.lineStrong, lineWidth: 1))
        .opacity(oneshot.enabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .onHover { h in hover = h }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard oneshot.enabled, !pressing else { return }
                pressing = true
                state.pressOneshot(oneshot.id)
            }
            .onEnded { _ in
                guard pressing else { return }
                pressing = false
                if oneshot.trigger == .hold { state.releaseOneshot(oneshot.id) }
            })
        .help("Prova o comanda questo Oneshot col mouse (sempre sopra a livelli ed effetti)")
    }
}

// MARK: - Barra in basso: audio, player e misuratori

struct BottomBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Sorgente audio e taratura (più ampio per leggere bene sorgente + pulsante Brani)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Audio").font(.system(size: 13, weight: .semibold)).foregroundStyle(Matte.strong)
                    Spacer(minLength: 0)
                    AudioTuningButton()
                }
                HStack(spacing: 8) {
                    Picker("Sorgente", selection: Binding(
                        get: { state.audioSource },
                        set: { state.setAudioSource($0) })) {
                        ForEach(AudioInput.Source.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)

                    Button { state.addTracks() } label: { Label("Brani…", systemImage: "plus") }
                        .buttonStyle(SecondaryButtonStyle())
                        .fixedSize()
                        .help("Aggiungi uno o più file audio alla tracklist")
                }
            }
            .frame(width: 348, alignment: .leading)

            Rectangle().fill(Matte.line).frame(width: 1, height: 60)

            // Player compatto a destra
            TrackPlayerView()
                .frame(maxWidth: .infinity)

            Rectangle().fill(Matte.line).frame(width: 1, height: 60)

            MeterView(meters: state.meters)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Matte.window)
    }
}

/// Player del brano caricato: trasporto, titolo + scena collegata, Cycle indipendente (tasto C),
/// selettore fine traccia (Prossima / Ferma) e barra ampia con corsia Cycle + avanzamento.
private struct TrackPlayerView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if state.audioSource == .file, let url = state.audioFileURL {
            let track = state.activeTrack
            let title = track?.title ?? url.deletingPathExtension().lastPathComponent
            let linkedScene = state.sceneName(for: track?.sceneID)

            VStack(alignment: .leading, spacing: 6) {
                // Riga 1: Trasporto, info traccia, Cycle e fine traccia
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        RoundIconButton(symbol: "backward.end.fill", size: 24, help: "Traccia precedente o inizio") {
                            state.previousTrack()
                        }
                        .opacity(state.hasPreviousTrack ? 1 : 0.35)
                        .disabled(!state.hasPreviousTrack)

                        RoundIconButton(symbol: state.isPlaying ? "pause.fill" : "play.fill",
                                        on: state.isPlaying, size: 28,
                                        help: state.isPlaying ? "Pausa brano" : "Riproduci brano") {
                            state.togglePlay()
                        }

                        RoundIconButton(symbol: "forward.end.fill", size: 24, help: "Traccia successiva") {
                            state.nextTrack()
                        }
                        .opacity(state.hasNextTrack ? 1 : 0.35)
                        .disabled(!state.hasNextTrack)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Matte.strong)
                                .lineLimit(1)
                            if let idx = state.activeTrackIndex, state.tracklist.count > 1 {
                                Text("\(idx + 1)/\(state.tracklist.count)")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(Matte.quiet)
                            }
                            if let linkedScene {
                                let activeSub = state.subsceneName(for: state.activeSubsceneID)
                                let badgeText = activeSub.map { "\(linkedScene) · \($0)" } ?? linkedScene
                                HStack(spacing: 3) {
                                    Image(systemName: "sparkles").font(.system(size: 9))
                                    Text(badgeText).lineLimit(1)
                                }
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Matte.soft)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Matte.raised, in: Capsule())
                                .overlay(Capsule().stroke(Matte.line, lineWidth: 1))
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    // Aggiungi keyframe sottoscena alla posizione attuale
                    Menu {
                        Button { state.addKeyframeAtCurrentTime() } label: {
                            Label(state.subsceneName(for: state.activeSubsceneID).map { "Aggiungi «\($0)» qui" } ?? "Aggiungi sottoscena attuale qui",
                                  systemImage: "diamond.fill")
                        }
                        if let pref = state.activeTrackPreferredScene, !pref.subscenes.isEmpty {
                            Divider()
                            Section(pref.name) {
                                ForEach(pref.subscenes) { sub in
                                    Button { state.addKeyframeAtCurrentTime(subsceneID: sub.id) } label: {
                                        Text(sub.name)
                                    }
                                }
                            }
                        }
                        let otherScenes = state.scenes.filter { $0.id != state.activeTrackPreferredScene?.id && !$0.subscenes.isEmpty }
                        if !otherScenes.isEmpty {
                            Divider()
                            ForEach(otherScenes) { sc in
                                Menu(sc.name) {
                                    ForEach(sc.subscenes) { sub in
                                        Button { state.addKeyframeAtCurrentTime(subsceneID: sub.id) } label: {
                                            Text(sub.name)
                                        }
                                    }
                                }
                            }
                        }
                        if !state.activeTrackKeyframes.isEmpty {
                            Divider()
                            Button("Cancella tutti i keyframe", role: .destructive) { state.clearActiveTrackKeyframes() }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.diamond").font(.system(size: 10, weight: .semibold))
                            Text("KF").font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(Matte.soft)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Color.white.opacity(0.04), in: Capsule())
                        .overlay(Capsule().stroke(Matte.line, lineWidth: 1))
                    } primaryAction: {
                        state.addKeyframeAtCurrentTime()
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Clic: aggiunge un keyframe sottoscena alla posizione attuale. Tieni premuto per scegliere la sottoscena.")

                    // Registrazione live keyframe: ogni cambio scena durante la riproduzione salva un keyframe
                    Button { state.recordingKeyframes.toggle() } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(state.recordingKeyframes ? Color(red: 0.94, green: 0.30, blue: 0.27) : Matte.quiet)
                                .frame(width: 7, height: 7)
                            Text("Rec").font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(state.recordingKeyframes ? Matte.strong : Matte.soft)
                        .padding(.horizontal, 9)
                        .frame(height: 20)
                        .background(state.recordingKeyframes ? Color(red: 0.94, green: 0.30, blue: 0.27).opacity(0.22) : Color.white.opacity(0.04), in: Capsule())
                        .overlay(Capsule().stroke(state.recordingKeyframes ? Color(red: 0.94, green: 0.30, blue: 0.27).opacity(0.75) : Matte.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(state.recordingKeyframes
                          ? "Registrazione keyframe attiva: ogni cambio scena (clic o tasto tastiera) viene registrato sulla traccia"
                          : "Attiva per registrare dal vivo i cambi scena come keyframe lungo la traccia")

                    // Cycle indipendente: attivabile col pulsante o con il tasto C
                    Button { state.toggleCycle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "repeat").font(.system(size: 10, weight: .semibold))
                            Text("Cycle").font(.system(size: 11, weight: .medium))
                        }
                    }
                    .buttonStyle(PillToggleStyle(on: state.cycleEnabled))
                    .help(state.cycleEnabled
                          ? "Cycle attivo: ripete il segmento selezionato (C per spegnere)"
                          : "Attiva Cycle sul segmento selezionato (tasto C)")

                    // Fine traccia (quando Cycle è spento): Prossima / Ferma
                    EndBehaviorControl(selection: Binding(
                        get: { state.trackEndBehavior },
                        set: { state.trackEndBehavior = $0 }))
                }

                // Riga 2: Tempo + barra ampia (corsia Cycle + avanzamento/seek + corsia keyframe)
                TrackTimelineBar()
            }
        } else {
            HStack(spacing: 12) {
                Image(systemName: state.audioSource == .input ? "mic.fill" : "waveform")
                    .font(.system(size: 16))
                    .foregroundStyle(Matte.quiet)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.audioSource == .input ? "Ingresso audio dal vivo" : "Nessuna traccia caricata")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Matte.soft)
                    Text(state.audioSource == .input
                         ? "I visual seguono microfono o scheda audio."
                         : "Clock interno a \(Int(state.bpm.rounded())) BPM. Carica dei brani per usare player e tracklist.")
                        .font(.system(size: 11))
                        .foregroundStyle(Matte.quiet)
                }
                Spacer()
                if let first = state.tracklist.first {
                    Button { state.selectTrack(first.id, autoPlay: true) } label: {
                        Label("Riproduci tracklist", systemImage: "play.fill")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button { state.addTracks() } label: {
                        Label("Aggiungi brani…", systemImage: "music.note.list")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 58)
            .background(Matte.well.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Matte.line, lineWidth: 1))
        }
    }
}

/// Selettore compatto per fine traccia (Prossima / Ferma).
private struct EndBehaviorControl: View {
    @Binding var selection: TrackEndBehavior

    var body: some View {
        HStack(spacing: 0) {
            ForEach(TrackEndBehavior.allCases) { mode in
                let active = selection == mode
                Button { selection = mode } label: {
                    HStack(spacing: 3) {
                        Image(systemName: mode == .next ? "forward.end" : "stop.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(mode.label)
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                    }
                    .foregroundStyle(active ? Matte.strong : Matte.quiet)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(active ? Matte.raised : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Matte.well, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Matte.line, lineWidth: 1))
        .help("A fine traccia (con Cycle spento): passa alla prossima traccia in tracklist oppure ferma la riproduzione")
    }
}

/// Barra temporale del brano con 3 corsie: Cycle (alto), avanzamento/seek (centro), keyframe scene (basso).
private struct TrackTimelineBar: View {
    @Environment(AppState.self) private var state
    @State private var scrub: Double?
    @State private var cycleDrag: CycleDragMode?
    @State private var draggingKF: UUID?
    @State private var dragKFTime: Double?

    private enum CycleDragMode {
        case left(fixedEnd: Double)
        case right(fixedStart: Double)
        case move(width: Double, anchorOffset: Double)
        case draw(anchor: Double)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.08)) { _ in
            let prog = state.songProgress()
            let dur = prog?.1 ?? state.audioFileDuration ?? 0
            let pos = scrub.map { $0 * dur } ?? prog?.0 ?? 0
            let frac = dur > 0 ? min(max(pos / dur, 0), 1) : 0
            let (cStart, cEnd) = state.cycleRange
            let keyframes = state.activeTrackKeyframes

            HStack(spacing: 8) {
                Text(Self.time(dragKFTime ?? pos))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(dragKFTime != nil ? Matte.strong : Matte.soft)
                    .frame(width: 36, alignment: .trailing)

                VStack(spacing: 1) {
                    // Corsia 1: Cycle (trascina bordi, sposta segmento o disegna nuovo intervallo; doppio clic = on/off)
                    GeometryReader { geo in
                        let w = max(geo.size.width, 1)
                        let x0 = CGFloat(cStart) * w
                        let x1 = CGFloat(cEnd) * w
                        let segW = max(8, x1 - x0)
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.white.opacity(0.06))
                                .frame(height: 7)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(state.cycleEnabled ? Color.white.opacity(0.85) : Color.white.opacity(0.20))
                                .frame(width: segW, height: 7)
                                .offset(x: x0)
                                .overlay(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(state.cycleEnabled ? Color.black.opacity(0.45) : Color.white.opacity(0.4))
                                        .frame(width: 2, height: 5)
                                        .offset(x: x0 + 2)
                                }
                                .overlay(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(state.cycleEnabled ? Color.black.opacity(0.45) : Color.white.opacity(0.4))
                                        .frame(width: 2, height: 5)
                                        .offset(x: x0 + segW - 4)
                                }
                        }
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 1)
                            .onChanged { g in
                                let f = min(max(Double(g.location.x / w), 0), 1)
                                if cycleDrag == nil {
                                    let sx = g.startLocation.x
                                    let edgeTol: CGFloat = 10
                                    if abs(sx - x0) <= edgeTol && (cEnd - cStart) < 0.99 || (abs(sx - x0) <= edgeTol && sx < w * 0.5) {
                                        cycleDrag = .left(fixedEnd: cEnd)
                                    } else if abs(sx - x1) <= edgeTol {
                                        cycleDrag = .right(fixedStart: cStart)
                                    } else if sx > x0 && sx < x1 && (cEnd - cStart) < 0.95 {
                                        let anchorFrac = Double(sx / w)
                                        cycleDrag = .move(width: cEnd - cStart, anchorOffset: anchorFrac - cStart)
                                    } else {
                                        cycleDrag = .draw(anchor: min(max(Double(sx / w), 0), 1))
                                    }
                                }
                                switch cycleDrag {
                                case .left(let fixedEnd):
                                    state.setCycleRange(start: min(f, fixedEnd - 0.02), end: fixedEnd)
                                case .right(let fixedStart):
                                    state.setCycleRange(start: fixedStart, end: max(f, fixedStart + 0.02))
                                case .move(let width, let offset):
                                    let ns = min(max(f - offset, 0), 1 - width)
                                    state.setCycleRange(start: ns, end: ns + width)
                                case .draw(let anchor):
                                    let a = min(anchor, f), b = max(anchor, f)
                                    if b - a >= 0.02 {
                                        state.setCycleRange(start: a, end: b, enable: true)
                                    }
                                case nil:
                                    break
                                }
                            }
                            .onEnded { _ in cycleDrag = nil })
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            state.toggleCycle()
                        })
                        .contextMenu {
                            Button(state.cycleEnabled ? "Spegni Cycle (C)" : "Attiva Cycle (C)") { state.toggleCycle() }
                            Button("Tutto il brano") { state.resetCycleRange() }
                        }
                    }
                    .frame(height: 9)
                    .help("Corsia Cycle: trascina per scegliere il segmento da ripetere, doppio clic o tasto C per accendere/spegnere")

                    // Corsia 2: Avanzamento e seek
                    GeometryReader { geo in
                        let w = max(geo.size.width, 1)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.14)).frame(height: 5)
                            if state.cycleEnabled {
                                Rectangle()
                                    .fill(Color.white.opacity(0.14))
                                    .frame(width: max(2, w * CGFloat(cEnd - cStart)), height: 5)
                                    .offset(x: w * CGFloat(cStart))
                            }
                            Capsule().fill(Matte.strong)
                                .frame(width: max(4, w * CGFloat(frac)), height: 5)
                            Circle().fill(Color.white)
                                .frame(width: 9, height: 9)
                                .offset(x: max(0, min(w - 9, w * CGFloat(frac) - 4.5)))
                        }
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { g in scrub = min(max(Double(g.location.x / w), 0), 1) }
                            .onEnded { _ in
                                if let s = scrub { state.seekSong(to: s) }
                                scrub = nil
                            })
                    }
                    .frame(height: 11)

                    // Corsia 3: Keyframe delle scene (trascina i rombi per spostarli, tasto destro per cambiare/eliminare)
                    GeometryReader { geo in
                        let w = max(geo.size.width, 1)
                        ZStack(alignment: .leading) {
                            // Traccia sottile di sfondo
                            Rectangle()
                                .fill(Color.white.opacity(keyframes.isEmpty ? 0.03 : 0.07))
                                .frame(height: 2)

                            ForEach(keyframes) { kf in
                                let kfFrac = dur > 0 ? min(max(kf.time / dur, 0), 1) : 0
                                let x = CGFloat(kfFrac) * w
                                let isDragging = draggingKF == kf.id
                                let sName = state.subsceneDisplayLabel(for: kf.sceneID, relativeTo: state.activeTrack?.sceneID)
                                KeyframeMarker(label: "\(sName) · \(Self.time(kf.time))", active: isDragging)
                                    .position(x: min(max(x, 6), max(w - 6, 6)), y: geo.size.height / 2)
                                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("kfLane"))
                                        .onChanged { g in
                                            draggingKF = kf.id
                                            let f = min(max(Double(g.location.x / w), 0), 1)
                                            let newT = f * dur
                                            dragKFTime = newT
                                            state.moveKeyframe(kf.id, to: newT)
                                        }
                                        .onEnded { _ in
                                            draggingKF = nil
                                            dragKFTime = nil
                                        })
                                    .contextMenu {
                                        Text("\(sName) · \(Self.time(kf.time))")
                                        Button("Salta qui") {
                                            if dur > 0 { state.seekSong(to: kf.time / dur) }
                                        }
                                        if state.scenes.contains(where: { !$0.subscenes.isEmpty }) {
                                            Menu("Cambia sottoscena") {
                                                if let pref = state.activeTrackPreferredScene, !pref.subscenes.isEmpty {
                                                    Section(pref.name) {
                                                        ForEach(pref.subscenes) { sub in
                                                            Button { state.updateKeyframeScene(kf.id, to: sub.id) } label: {
                                                                if sub.id == kf.sceneID {
                                                                    Label(sub.name, systemImage: "checkmark")
                                                                } else {
                                                                    Text(sub.name)
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                                let others = state.scenes.filter { $0.id != state.activeTrackPreferredScene?.id && !$0.subscenes.isEmpty }
                                                ForEach(others) { sc in
                                                    Menu(sc.name) {
                                                        ForEach(sc.subscenes) { sub in
                                                            Button { state.updateKeyframeScene(kf.id, to: sub.id) } label: {
                                                                if sub.id == kf.sceneID {
                                                                    Label(sub.name, systemImage: "checkmark")
                                                                } else {
                                                                    Text(sub.name)
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        Divider()
                                        Button("Elimina keyframe", role: .destructive) { state.deleteKeyframe(kf.id) }
                                    }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .coordinateSpace(name: "kfLane")
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("Aggiungi keyframe alla posizione attuale") { state.addKeyframeAtCurrentTime() }
                            if !keyframes.isEmpty {
                                Divider()
                                Button("Cancella tutti i keyframe", role: .destructive) { state.clearActiveTrackKeyframes() }
                            }
                        }
                    }
                    .frame(height: 14)
                    .help(keyframes.isEmpty
                          ? "Corsia keyframe: premi + KF o Rec per aggiungere cambi scena sulla traccia"
                          : "Trascina un rombo per spostare il keyframe; tasto destro per cambiare scena o eliminare")
                }

                Text(Self.time(dur))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Matte.quiet)
                    .frame(width: 36, alignment: .leading)
            }
            .accessibilityElement()
            .accessibilityLabel("Avanzamento del brano")
            .accessibilityValue("\(Self.time(pos)) di \(Self.time(dur))")
        }
    }

    private static func time(_ s: Double) -> String {
        let t = max(0, Int(s.rounded(.down)))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Rombo di un keyframe scena sulla barra temporale.
private struct KeyframeMarker: View {
    let label: String
    let active: Bool
    @State private var hover = false

    var body: some View {
        Rectangle()
            .fill(active || hover ? Color.white : Matte.strong.opacity(0.82))
            .overlay(Rectangle().stroke(Color.black.opacity(0.65), lineWidth: 1))
            .frame(width: active || hover ? 9 : 7.5, height: active || hover ? 9 : 7.5)
            .rotationEffect(.degrees(45))
            .frame(width: 14, height: 14)
            .contentShape(Rectangle())
            .onHover { h in hover = h }
            .help(label)
    }
}

struct MeterView: View {
    let meters: MeterModel

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            // Le parti che si muovono (barre, battuta, BPM) stanno in una tela a misura fissa:
            // 20 aggiornamenti al secondo ridisegnano solo lei, senza ricalcolare l'impaginazione.
            VStack(spacing: 2) {
                MeterBars(meters: meters).frame(width: 58, height: 46)
                HStack(spacing: 6) {
                    ForEach(Array(zip(["B", "M", "A", "T"], ["Bassi", "Medi", "Alti", "Dinamica totale"])), id: \.0) { l, h in
                        Text(l).font(.system(size: 10)).foregroundStyle(Matte.quiet).frame(width: 10).help(h)
                    }
                }
            }
            VStack(spacing: 4) {
                BeatReadout(meters: meters).frame(width: 30, height: 34)
                Text("BPM").font(.system(size: 10)).foregroundStyle(Matte.quiet)
            }
            .help("Beat")
        }
        .frame(height: 64)
    }
}

private struct MeterBars: View {
    let meters: MeterModel
    var body: some View {
        let values = [meters.bass, meters.mid, meters.high, meters.level]
        Canvas { ctx, size in
            for (i, v) in values.enumerated() {
                let x = CGFloat(i) * 16
                let track = Path(roundedRect: CGRect(x: x, y: 0, width: 10, height: size.height), cornerRadius: 2)
                ctx.fill(track, with: .color(.white.opacity(0.10)))
                let h = CGFloat(max(0, min(1, v))) * size.height
                if h > 0.5 {
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: size.height - h, width: 10, height: h), cornerRadius: 2),
                             with: .color(Matte.strong))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Livelli: bassi \(pct(values[0])), medi \(pct(values[1])), alti \(pct(values[2])), totale \(pct(values[3]))")
    }
    private func pct(_ v: Float) -> String { "\(Int((max(0, min(1, v)) * 100).rounded()))%" }
}

private struct BeatReadout: View {
    let meters: MeterModel
    var body: some View {
        let bpm = meters.bpm > 0 ? String(format: "%.0f", meters.bpm) : "-"
        Canvas { ctx, size in
            let d: CGFloat = 18
            ctx.fill(Path(ellipseIn: CGRect(x: (size.width - d) / 2, y: 0, width: d, height: d)),
                     with: .color(.white.opacity(Double(0.12 + 0.82 * meters.beat))))
            ctx.draw(Text(bpm).font(.system(size: 10).monospacedDigit()).foregroundColor(Matte.strong),
                     at: CGPoint(x: size.width / 2, y: size.height - 6))
        }
        .accessibilityElement()
        .accessibilityLabel(meters.bpm > 0 ? "\(bpm) BPM" : "BPM non rilevati")
    }
}

// MARK: - Pannello Live (Scene + Tracklist)

private enum LiveTab: String, CaseIterable, Identifiable {
    case scenes, tracklist
    var id: String { rawValue }
}

struct LivePanel: View {
    @Environment(AppState.self) private var state
    @State private var tab: LiveTab = .scenes

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                // Tab Scene / Tracklist
                HStack(spacing: 0) {
                    tabButton(.scenes, title: state.scenes.isEmpty ? "Scene" : "Scene (\(state.scenes.count))", icon: "sparkles")
                    tabButton(.tracklist, title: state.tracklist.isEmpty ? "Tracklist" : "Tracklist (\(state.tracklist.count))", icon: "music.note.list")
                }
                .padding(2)
                .background(Matte.well, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Matte.line, lineWidth: 1))

                if tab == .scenes {
                    Button { _ = state.saveNewSubscene() } label: {
                        Label("Salva sottoscena", systemImage: "plus")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Salva livelli ed effetti attuali come nuova sottoscena nella scena selezionata")

                    Button { _ = state.createScene() } label: {
                        Label("Nuova scena", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Crea un nuovo contenitore Scena assegnabile a una traccia")
                } else {
                    Button { state.addTracks() } label: {
                        Label("Aggiungi brani…", systemImage: "plus")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Carica uno o più file audio nella tracklist")
                }

                Spacer()

                Button { state.togglePause() } label: {
                    Label(state.paused ? "Riprendi" : "Pausa", systemImage: state.paused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(SecondaryButtonStyle(active: state.paused))
                .help("Ferma o riparti con un rallentamento morbido (Spazio)")

                if state.layout == .split {
                    Menu {
                        ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { i, screen in
                            Button(screen.localizedName) { state.sendOutput(toScreen: i) }
                        }
                    } label: {
                        Label("Manda l'uscita a…", systemImage: "display.2")
                    }
                    .fixedSize()
                    Button { state.toggleOutputFullScreen() } label: {
                        Label("Schermo intero", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }

            if tab == .scenes {
                ScenesStrip()
            } else {
                TracklistPanel()
            }
        }
    }

    private func tabButton(_ t: LiveTab, title: String, icon: String) -> some View {
        let selected = tab == t
        return Button { tab = t } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11))
                Text(title).font(.system(size: 12, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Matte.strong : Matte.soft)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(selected ? Matte.raised : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Matte.line : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Contenitori Scena (assegnabili alle tracce) e striscia delle Sottoscene della scena selezionata.
private struct ScenesStrip: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if state.scenes.isEmpty {
            HStack(spacing: 10) {
                Text("Nessuna scena salvata. Premi «Salva sottoscena» o «Nuova scena» per creare un contenitore da collegare alle tracce.")
                    .font(.system(size: 12))
                    .foregroundStyle(Matte.quiet)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 92)
            .background(Matte.well.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Matte.line, lineWidth: 1))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                // Riga 1: contenitori Scena (assegnabili alle tracce)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(state.scenes.enumerated()), id: \.element.id) { idx, scene in
                            SceneContainerPill(scene: scene, index: idx)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.never)
                .frame(height: 26)

                // Riga 2: Sottoscene dentro la Scena attiva
                let active = state.activeScene
                let subs = active?.subscenes ?? []
                if subs.isEmpty {
                    HStack(spacing: 10) {
                        Text("«\(active?.name ?? "Scena")» non ha ancora sottoscene. Premi «Salva sottoscena» per memorizzare i visual attuali qui dentro.")
                            .font(.system(size: 12))
                            .foregroundStyle(Matte.quiet)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 62)
                    .background(Matte.well.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Matte.line, lineWidth: 1))
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(Array(subs.enumerated()), id: \.element.id) { idx, sub in
                                SubsceneCard(subscene: sub, index: idx, totalCount: subs.count, parentSceneID: active?.id)
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .scrollIndicators(.never)
                    .frame(height: 62)
                }
            }
        }
    }
}

/// Scheda di un contenitore Scena (assegnabile a una o più tracce in Tracklist).
private struct SceneContainerPill: View {
    @Environment(AppState.self) private var state
    let scene: SceneItem
    let index: Int
    @State private var hover = false
    @State private var renaming = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let selected = state.activeScene?.id == scene.id
        let linkedTracks = state.linkedTrackTitles(for: scene.id)
        let helpText: String = linkedTracks.isEmpty
            ? "Contenitore «\(scene.name)» (\(scene.subscenes.count) sottoscene). Clic per aprire, tasto destro per rinominare o duplicare."
            : "Collegata a: \(linkedTracks.joined(separator: ", "))"

        HStack(spacing: 5) {
            Image(systemName: linkedTracks.isEmpty ? "folder" : "music.note")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(selected ? Matte.strong : Matte.quiet)

            if renaming {
                TextField("Nome scena", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Matte.strong)
                    .frame(minWidth: 50, maxWidth: 120)
                    .focused($nameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { renaming = false }
                    .onChange(of: nameFocused) { _, f in if !f { commitRename() } }
            } else {
                Text(scene.name)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Matte.strong : Matte.soft)
                    .lineLimit(1)
            }

            Text("\(scene.subscenes.count)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(selected ? Matte.soft : Matte.quiet)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.white.opacity(selected ? 0.12 : 0.05), in: Capsule())
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(selected ? Matte.raisedHover : (hover ? Matte.raised : Matte.well.opacity(0.75)),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Matte.lineStrong : Matte.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { h in hover = h }
        .onTapGesture { if !renaming { state.selectScene(scene.id) } }
        .contextMenu {
            if let first = scene.subscenes.first {
                Button("Richiama «\(first.name)»") { state.recallSubscene(first.id) }
            }
            Button("Salva visual attuali come sottoscena qui") { _ = state.saveNewSubscene(into: scene.id) }
            Divider()
            Button("Rinomina scena") { startRename() }
            Button("Duplica scena") { state.duplicateScene(scene.id) }
            Divider()
            Button("Sposta prima") { state.moveScene(scene.id, by: -1) }.disabled(index == 0)
            Button("Sposta dopo") { state.moveScene(scene.id, by: 1) }.disabled(index >= state.scenes.count - 1)
            Divider()
            Button("Elimina scena", role: .destructive) { state.deleteScene(scene.id) }
        }
        .help(helpText)
    }

    private func startRename() {
        draftName = scene.name
        renaming = true
        DispatchQueue.main.async { nameFocused = true }
    }

    private func commitRename() {
        guard renaming else { return }
        renaming = false
        state.renameScene(scene.id, to: draftName)
    }
}

/// Card di una singola Sottoscena dentro la Scena attiva (richiamo istantaneo 0 ms + tasto tastiera).
private struct SubsceneCard: View {
    @Environment(AppState.self) private var state
    let subscene: SubsceneItem
    let index: Int
    let totalCount: Int
    let parentSceneID: UUID?
    @State private var hover = false
    @State private var renaming = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let active = state.activeSubsceneID == subscene.id
        let capturing = state.capturingHotkey == .subscene(subscene.id)

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if renaming {
                    TextField("Nome sottoscena", text: $draftName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(active ? Color.black.opacity(0.88) : Matte.strong)
                        .focused($nameFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { renaming = false }
                        .onChange(of: nameFocused) { _, f in if !f { commitRename() } }
                } else {
                    Text(subscene.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(active ? Color.black.opacity(0.88) : Matte.strong)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                // Badge tasto tastiera: modificabile SOLO cliccando qui col mouse (o dal menu tasto destro)
                hotkeyBadge(active: active, capturing: capturing)
            }
            Text(subscene.summary)
                .font(.system(size: 10.5))
                .foregroundStyle(active ? Color.black.opacity(0.65) : Matte.quiet)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: 158, height: 58, alignment: .leading)
        .background(active ? Color.white.opacity(hover ? 0.96 : 0.88)
                           : (hover ? Matte.raisedHover : Matte.raised),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(capturing ? Color.white : Matte.line, lineWidth: capturing ? 1.5 : 1))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
        .onTapGesture { if !renaming { state.recallSubscene(subscene.id) } }
        .contextMenu {
            Button("Richiama") { state.recallSubscene(subscene.id) }
            Button("Aggiorna con visual attuali") { state.overwriteSubscene(subscene.id) }
            Button("Rinomina") { startRename() }
            Button("Duplica") { state.duplicateSubscene(subscene.id) }
            let otherScenes = state.scenes.filter { $0.id != parentSceneID }
            if !otherScenes.isEmpty {
                Menu("Sposta in altra scena") {
                    ForEach(otherScenes) { sc in
                        Button(sc.name) { state.moveSubscene(subscene.id, toScene: sc.id) }
                    }
                }
            }
            Divider()
            Button(subscene.hotkey == nil ? "Assegna tasto…" : "Cambia tasto (\(subscene.hotkey!))…") {
                state.beginHotkeyCapture(for: .subscene(subscene.id))
            }
            if let key = subscene.hotkey {
                Button("Togli tasto (\(key))") { state.setSubsceneHotkey(subscene.id, key: nil) }
            }
            Divider()
            Button("Sposta prima") { state.moveSubscene(subscene.id, by: -1) }.disabled(index == 0)
            Button("Sposta dopo") { state.moveSubscene(subscene.id, by: 1) }.disabled(index >= totalCount - 1)
            Divider()
            Button("Elimina", role: .destructive) { state.deleteSubscene(subscene.id) }
        }
        .accessibilityLabel("Sottoscena \(subscene.name): \(subscene.summary)")
    }

    @ViewBuilder
    private func hotkeyBadge(active: Bool, capturing: Bool) -> some View {
        let hasKey = subscene.hotkey != nil
        let fg: Color = capturing
            ? Color.black.opacity(0.9)
            : (active ? Color.black.opacity(hasKey ? 0.85 : 0.45) : (hasKey ? Matte.strong : Matte.quiet))
        let bg: Color = capturing
            ? Color.white
            : (active ? Color.black.opacity(hasKey ? 0.14 : 0.06) : Color.white.opacity(hasKey ? 0.14 : 0.04))
        let border: Color = capturing ? Color.white : (active ? Color.black.opacity(0.18) : Matte.lineStrong)
        let helpText: String = capturing
            ? "Premi un tasto da assegnare (Backspace per togliere, Esc per annullare)"
            : (subscene.hotkey.map { "Tasto «\($0)»: clic col mouse per cambiare" } ?? "Clic col mouse per assegnare un tasto tastiera")

        Button { state.toggleHotkeyCapture(for: .subscene(subscene.id)) } label: {
            Group {
                if capturing {
                    Text("Premi…")
                } else if let key = subscene.hotkey {
                    Text(key)
                } else {
                    Image(systemName: "keyboard")
                }
            }
            .font(.system(size: 9.5, weight: .semibold).monospaced())
            .foregroundStyle(fg)
            .padding(.horizontal, capturing ? 5 : 4)
            .frame(minWidth: 18, minHeight: 16)
            .background(bg, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .opacity(capturing || hasKey || hover ? 1 : 0.45)
        .help(helpText)
    }

    private func startRename() {
        draftName = subscene.name
        renaming = true
        DispatchQueue.main.async { nameFocused = true }
    }

    private func commitRename() {
        guard renaming else { return }
        renaming = false
        state.renameSubscene(subscene.id, to: draftName)
    }
}

/// Scaletta delle tracce audio: ogni traccia può essere collegata alla propria scena e la richiama in automatico.
private struct TracklistPanel: View {
    @Environment(AppState.self) private var state
    @State private var dropping = false

    var body: some View {
        Group {
            if state.tracklist.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "music.note.list").foregroundStyle(Matte.quiet)
                    Text("Trascina qui i file audio o premi «Aggiungi brani…». Ogni traccia può richiamare la sua scena.")
                        .font(.system(size: 12))
                        .foregroundStyle(Matte.quiet)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 112)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(state.tracklist.enumerated()), id: \.element.id) { idx, track in
                            TrackRow(track: track, index: idx)
                        }
                    }
                    .padding(4)
                }
                .scrollIndicators(.automatic)
                .frame(height: 112)
            }
        }
        .background(dropping ? Color.white.opacity(0.08) : Matte.well.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(dropping ? Matte.strong : Matte.line, lineWidth: 1))
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            handleDrop(providers)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for p in providers {
            group.enter()
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock(); urls.append(url); lock.unlock()
                } else if let url = item as? URL {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            let audioExts: Set<String> = ["mp3", "wav", "aif", "aiff", "m4a", "flac", "aac", "caf", "ogg"]
            let valid = urls.filter { audioExts.contains($0.pathExtension.lowercased()) }
            if !valid.isEmpty { state.addTracks(urls: valid) }
        }
        return true
    }
}

private struct TrackRow: View {
    @Environment(AppState.self) private var state
    let track: TrackItem
    let index: Int
    @State private var hover = false
    @State private var renaming = false
    @State private var draftTitle = ""
    @FocusState private var titleFocused: Bool

    var body: some View {
        let isActive = state.activeTrackID == track.id
        let sceneName = state.sceneName(for: track.sceneID)

        HStack(spacing: 8) {
            Group {
                if isActive {
                    Image(systemName: state.isPlaying ? "speaker.wave.2.fill" : "play.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Matte.strong)
                } else {
                    Text("\(index + 1)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Matte.quiet)
                }
            }
            .frame(width: 20, alignment: .center)

            if renaming {
                TextField("Titolo", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(Matte.strong)
                    .focused($titleFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { renaming = false }
                    .onChange(of: titleFocused) { _, f in if !f { commitRename() } }
            } else {
                Text(track.title)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? Matte.strong : Matte.soft)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if let dur = track.duration {
                Text(Self.formatTime(dur))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Matte.quiet)
                    .frame(width: 38, alignment: .trailing)
            }

            // Menu collegamento traccia → scena
            Menu {
                Button { state.createAndLinkScene(for: track.id) } label: {
                    Label("Crea scena da visual attuali", systemImage: "plus.circle")
                }
                if !state.scenes.isEmpty {
                    Divider()
                    ForEach(state.scenes) { s in
                        Button { state.linkTrack(track.id, toScene: s.id) } label: {
                            let label = "\(s.name) (\(s.subscenes.count))"
                            if track.sceneID == s.id {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
                if track.sceneID != nil {
                    Divider()
                    Button("Scollega scena", role: .destructive) { state.linkTrack(track.id, toScene: nil) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.system(size: 9.5))
                    Text(sceneName ?? "Collega scena")
                        .font(.system(size: 11, weight: sceneName != nil ? .medium : .regular))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }
                .foregroundStyle(sceneName != nil ? Matte.strong : Matte.quiet)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(sceneName != nil ? Matte.raised : Color.white.opacity(0.04), in: Capsule())
                .overlay(Capsule().stroke(Matte.line, lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Scegli la scena da richiamare automaticamente con questa traccia")

            HStack(spacing: 2) {
                RoundIconButton(symbol: "chevron.up", size: 18, help: "Sposta su") { state.moveTrack(track.id, by: -1) }
                    .opacity(index > 0 ? 1 : 0.3)
                    .disabled(index == 0)
                RoundIconButton(symbol: "chevron.down", size: 18, help: "Sposta giù") { state.moveTrack(track.id, by: 1) }
                    .opacity(index < state.tracklist.count - 1 ? 1 : 0.3)
                    .disabled(index >= state.tracklist.count - 1)
                RoundIconButton(symbol: "xmark", size: 18, help: "Rimuovi dalla tracklist") { state.removeTrack(track.id) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(isActive ? Matte.selection : (hover ? Color.white.opacity(0.05) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { h in hover = h }
        .onTapGesture { if !renaming { state.selectTrack(track.id, autoPlay: true) } }
        .contextMenu {
            Button("Riproduci") { state.selectTrack(track.id, autoPlay: true) }
            Button("Rinomina") { startRename() }
            Button("Crea e collega scena attuale") { state.createAndLinkScene(for: track.id) }
            Divider()
            Button("Rimuovi", role: .destructive) { state.removeTrack(track.id) }
        }
    }

    private func startRename() {
        draftTitle = track.title
        renaming = true
        DispatchQueue.main.async { titleFocused = true }
    }

    private func commitRename() {
        guard renaming else { return }
        renaming = false
        state.renameTrack(track.id, to: draftTitle)
    }

    private static func formatTime(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

// MARK: - Pannello Studio

struct StudioPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Esportazione").font(.system(size: 14, weight: .semibold)).foregroundStyle(Matte.strong)
                HStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.system(size: 9.5))
                    Text(state.exportSceneSummary).lineLimit(1)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Matte.soft)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Matte.raised, in: Capsule())
                .overlay(Capsule().stroke(Matte.line, lineWidth: 1))
                .help("Sottoscena o sequenza di keyframe che verrà esportata nel video")
                Spacer()
            }
            HStack(spacing: 12) {
                Picker("Formato", selection: $state.export.resolution) {
                    ForEach(ResolutionPreset.studio) { Text($0.name).tag($0) }
                }
                .frame(width: 260)
                Picker("FPS", selection: $state.export.fps) {
                    ForEach([24, 25, 30, 50, 60], id: \.self) { Text("\($0)").tag($0) }
                }
                .frame(width: 110)
                Picker("Codec", selection: $state.export.codec) {
                    ForEach(ExportCodec.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(width: 210)
            }
            HStack(spacing: 12) {
                Toggle("Usa il file audio", isOn: $state.export.includeAudio)
                    .disabled(state.audioFileURL == nil)
                if state.export.includeAudio, state.audioFileURL != nil {
                    Text("Durata: \(formatTime(state.exportDuration)) (dal file audio)")
                        .font(.system(size: 13).monospacedDigit()).foregroundStyle(Matte.soft)
                } else {
                    Text("Durata").foregroundStyle(Matte.strong)
                    TextField("sec", value: $state.export.duration, format: .number.precision(.fractionLength(0)))
                        .frame(width: 60)
                        .textFieldStyle(.roundedBorder)
                    Text("secondi").foregroundStyle(Matte.quiet)
                }
                Button { state.viewerFromExport() } label: { Label("Visore come l'export", systemImage: "rectangle.on.rectangle") }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Il visore prende formato, risoluzione e fps dell'export, per vedere l'inquadratura giusta")
                Button { state.restartTimeline() } label: { Label("Riproduci dall'inizio", systemImage: "backward.end") }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Riparte da zero come farà l'export, per controllare la resa")
                Spacer()
                if let p = state.exportProgress {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10))
                        Capsule().fill(Matte.strong).frame(width: 180 * CGFloat(min(max(p, 0), 1)))
                    }
                    .frame(width: 180, height: 3)
                    Text("\(Int(p * 100))%").font(.system(size: 11).monospacedDigit()).foregroundStyle(Matte.soft)
                        .frame(width: 36, alignment: .trailing)
                    Button("Annulla") { state.cancelExport() }
                        .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button { state.startExport() } label: { Label("Esporta video", systemImage: "film") }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
    }

    private func formatTime(_ s: Double) -> String {
        let total = Int(s.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
