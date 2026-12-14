import SwiftUI
import AppKit

struct ControllerView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            Rectangle().fill(Matte.line).frame(height: 1)
            HStack(spacing: 0) {
                SidebarView()
                    .frame(width: 250)
                Rectangle().fill(Matte.line).frame(width: 1)
                VStack(spacing: 0) {
                    PreviewArea()
                    Rectangle().fill(Matte.line).frame(height: 1)
                    Group {
                        if state.mode == .live { LivePanel() } else { StudioPanel() }
                    }
                    .padding(14)
                    .background(Matte.page)
                }
                Rectangle().fill(Matte.line).frame(width: 1)
                InspectorView()
                    .frame(width: 340)
            }
            Rectangle().fill(Matte.line).frame(height: 1)
            BottomBar()
        }
        .background(Matte.window)
        .preferredColorScheme(.dark)
        .tint(.white)
        .focusEffectDisabled()
        .onChange(of: state.layout) { _, newValue in
            if newValue == .split { openWindow(id: "output") } else { dismissWindow(id: "output") }
        }
        .alert("Lume", isPresented: Binding(
            get: { state.errorMessage != nil },
            set: { if !$0 { state.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(state.errorMessage ?? "")
        }
    }
}

// MARK: - Barra in alto

struct TopBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        HStack(spacing: 16) {
            Text("Lume").font(.system(size: 18, weight: .semibold)).foregroundStyle(Matte.strong)

            Picker("Modalità", selection: $state.mode) {
                ForEach(AppMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 160)
            .help("Live: performance in tempo reale. Studio: crei e esporti video.")

            Picker("Finestre", selection: $state.layout) {
                ForEach(WindowLayout.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 300)

            Rectangle().fill(Matte.line).frame(width: 1, height: 22)

            Toggle("Sincronia audio", isOn: $state.audioSync)
                .toggleStyle(.switch)
                .help("Spenta: i visual seguono il clock interno al BPM impostato.")

            HStack(spacing: 6) {
                InlineNumber(display: "\(Int(state.bpm.rounded())) BPM", alignment: .leading,
                             color: Matte.strong, size: 13, help: "Doppio clic per scrivere i BPM") { n in
                    state.bpm = Float(min(max(n, 40), 240)).rounded()
                }
                .frame(width: 70, alignment: .leading)
                Stepper("", value: $state.bpm, in: 40...240, step: 1).labelsHidden()
            }
            .opacity(state.audioSync && state.audioSource != .none ? 0.4 : 1)
            .help("Clock interno, usato quando la sincronia è spenta o non c'è audio.")

            Spacer()

            Button { state.openFile() } label: { Label("Apri", systemImage: "folder") }
                .buttonStyle(SecondaryButtonStyle())
            Button { state.saveFile() } label: { Label("Salva", systemImage: "square.and.arrow.down") }
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Matte.window)
    }
}

// MARK: - Anteprima

struct PreviewArea: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            MetalView(state: state)
            HStack(spacing: 6) {
                lumeBadge(state.layout == .split ? "Anteprima" : (state.mode == .live ? "Live" : "Studio"))
                ViewerMenu()
                FpsBadge(meters: state.frameStats)
                lumeBadge("Pausa").opacity(state.paused ? 1 : 0)
            }
            .padding(8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: 220)
    }
}

/// Etichetta sopra l'anteprima: capsula scura con bordo, leggibile su qualsiasi immagine.
func lumeBadge(_ text: String, fill: Color = Matte.window.opacity(0.9)) -> some View {
    Text(text)
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Matte.strong)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(fill, in: Capsule())
        .overlay(Capsule().stroke(Matte.lineStrong, lineWidth: 1))
}

/// Fotogrammi al secondo calcolati davvero, con il pallino come in DaVinci:
/// verde se arrivano tutti quelli impostati, rosso se c'è un calo (resta rosso 2 s).
struct FpsBadge: View {
    let meters: FrameStats
    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(meters.fps == 0 ? Matte.quiet : (meters.fpsOK ? Color(red: 0.36, green: 0.78, blue: 0.45) : Color(red: 0.92, green: 0.30, blue: 0.27)))
                .frame(width: 7, height: 7)
            Text(meters.fps > 0 ? "\(meters.fps)/\(meters.fpsTarget) fps" : "-/\(meters.fpsTarget) fps")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Matte.strong)
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Matte.window.opacity(0.9), in: Capsule())
        .overlay(Capsule().stroke(Matte.lineStrong, lineWidth: 1))
        .fixedSize()
        .help(meters.fpsOK
              ? "Arrivano tutti i \(meters.fpsTarget) fotogrammi al secondo impostati."
              : "Calo: \(meters.fps) fotogrammi al secondo su \(meters.fpsTarget), \(meters.droppedFrames) persi nell'ultimo secondo. Abbassa la risoluzione del visore o togli un effetto pesante.")
        .accessibilityLabel(meters.fpsOK ? "\(meters.fps) fotogrammi al secondo, nessun calo" : "\(meters.fps) fotogrammi al secondo su \(meters.fpsTarget), calo")
    }
}

/// Risoluzione, formato e fps del visore, in ogni modalità. L'export ha le sue impostazioni.
struct ViewerMenu: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let s = state.viewer.size
        Menu {
            Section("Risoluzione") {
                ForEach(ViewerQuality.allCases) { q in
                    Toggle(q.label, isOn: Binding(get: { state.viewer.quality == q }, set: { if $0 { state.viewer.quality = q } }))
                }
            }
            Section("Formato") {
                ForEach(ViewerAspect.allCases) { a in
                    Toggle(a.label, isOn: Binding(get: { state.viewer.aspect == a }, set: { if $0 { state.viewer.aspect = a } }))
                }
            }
            Section("Fotogrammi al secondo") {
                ForEach(ViewerSettings.fpsChoices, id: \.self) { f in
                    Toggle("\(f) fps", isOn: Binding(get: { state.viewer.fps == f }, set: { if $0 { state.viewer.fps = f } }))
                }
            }
            Divider()
            Button("Come l'export (\(state.export.resolution.w)×\(state.export.resolution.h), \(state.export.fps) fps)") {
                state.viewerFromExport()
            }
        } label: {
            HStack(spacing: 4) {
                Text("\(s.w)×\(s.h)  ·  \(state.viewer.aspect.label)")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(Matte.strong)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Matte.window.opacity(0.9), in: Capsule())
            .overlay(Capsule().stroke(Matte.lineStrong, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Risoluzione, formato e fotogrammi al secondo del visore")
    }
}
