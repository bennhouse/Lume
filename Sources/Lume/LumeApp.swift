import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Necessario quando l'app viene avviata con `swift run` invece che come .app
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct LumeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState()

    var body: some Scene {
        Window("Lume", id: "controller") {
            ControllerView()
                .environment(state)
                .frame(minWidth: 1150, minHeight: 720)
        }
        .defaultSize(width: 1400, height: 860)
        .commands { LumeCommands(state: state) }

        Window("Lume - Uscita", id: "output") {
            OutputWindowView()
                .environment(state)
        }
        .defaultSize(width: 960, height: 540)
    }
}

struct LumeCommands: Commands {
    let state: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nuovo progetto") { state.newProject() }
                .keyboardShortcut("n")
            Button("Apri…") { state.openFile() }
                .keyboardShortcut("o")
            Button("Salva…") { state.saveFile() }
                .keyboardShortcut("s")
        }
        CommandMenu("Live") {
            let subs = state.activeSubscenes
            ForEach(0..<9, id: \.self) { i in
                let label = i < subs.count ? subs[i].name : "Sottoscena \(i + 1)"
                Button(label) { state.recallSubscene(at: i) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                    .disabled(i >= subs.count)
            }
            Divider()
            Button("Nuova scena") { _ = state.createScene() }
            Button("Salva nuova sottoscena") { _ = state.saveNewSubscene() }
            Divider()
            Button(state.paused ? "Riprendi (Spazio)" : "Pausa (Spazio)") { state.togglePause() }
            Button(state.cycleEnabled ? "Spegni Cycle (C)" : "Attiva Cycle (C)") { state.toggleCycle() }
            Button("Traccia precedente") { state.previousTrack() }
                .disabled(!state.hasPreviousTrack)
            Button("Traccia successiva") { state.nextTrack() }
                .disabled(!state.hasNextTrack)
            Divider()
            Button("Uscita a schermo intero") { state.toggleOutputFullScreen() }
                .keyboardShortcut("f", modifiers: [.command, .control])
        }
    }
}
