import SwiftUI
import MetalKit
import AppKit

/// Vista Metal che mostra il fotogramma corrente. La usano sia l'anteprima sia la finestra di uscita;
/// il fotogramma viene calcolato una volta sola e presentato in entrambe.
struct MetalView: NSViewRepresentable {
    let state: AppState
    var isOutput = false

    func makeCoordinator() -> Coordinator { Coordinator(state: state, isOutput: isOutput) }

    func makeNSView(context: Context) -> MTKView {
        let v = ViewerMTKView(frame: .zero, device: state.renderer?.device)
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = true
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        // Il timer interno di MTKView ignora il limite di fps su Mac e si ferma mentre trascini uno slider:
        // la vista resta in pausa e la fa disegnare un display link nostro.
        v.isPaused = true
        v.enableSetNeedsDisplay = false
        v.delegate = context.coordinator
        context.coordinator.attach(to: v)
        return v
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.isOutput = isOutput
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let state: AppState
        var isOutput: Bool
        private var link: CADisplayLink?
        private weak var view: MTKView?
        private var shownSerial = -1

        init(state: AppState, isOutput: Bool) {
            self.state = state
            self.isOutput = isOutput
        }

        func attach(to view: MTKView) {
            self.view = view
            // Il display link segue lo schermo su cui sta la vista (anche il proiettore).
            let l = view.displayLink(target: self, selector: #selector(tick(_:)))
            // .common: continua a battere anche durante il trascinamento di slider e finestre.
            l.add(to: .main, forMode: .common)
            link = l
            // In pausa il display link si ferma (CPU e GPU a riposo); riparte con la ripresa.
            observers = [
                NotificationCenter.default.addObserver(forName: AppState.resumeNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.link?.isPaused = false
                },
                NotificationCenter.default.addObserver(forName: AppState.redrawNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.view?.draw()
                },
            ]
        }

        private var observers: [NSObjectProtocol] = []

        func detach() {
            link?.invalidate()
            link = nil
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
        }

        @objc private func tick(_ l: CADisplayLink) {
            guard let view, view.window != nil else { return }
            let refresh = max(l.targetTimestamp - l.timestamp, 1.0 / 240.0)
            // L'orario del refresh, non quello in cui arriva la chiamata: il main thread a volte ritarda
            // di qualche ms e il contatore avrebbe visto cali che non ci sono.
            let (serial, frozen) = MainActor.assumeIsolated {
                (state.advanceFrame(now: l.timestamp, refresh: refresh), state.frozen)
            }
            // Si ridisegna solo quando c'è un fotogramma nuovo.
            if serial != shownSerial {
                shownSerial = serial
                view.draw()
            }
            if frozen { l.isPaused = true }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            shownSerial = -1
            // Da fermo il display link non batte: si ridisegna qui il fotogramma alla misura nuova.
            if link?.isPaused == true { DispatchQueue.main.async { view.draw() } }
        }

        func draw(in view: MTKView) {
            let output = isOutput
            MainActor.assumeIsolated {
                state.drawFrame(in: view, isOutput: output)
            }
        }
    }
}

/// Un clic sul visore toglie il fuoco ai campi di testo, così la barra spaziatrice torna alla pausa.
final class ViewerMTKView: MTKView {
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        super.mouseDown(with: event)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // All'apertura SwiftUI dà il fuoco al primo campo (il BPM): lo si toglie.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let w = self?.window, w.firstResponder is NSText else { return }
            w.makeFirstResponder(nil)
        }
    }
}

/// Recupera la NSWindow che contiene una vista SwiftUI.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { if let w = nsView.window { onWindow(w) } }
    }
}

struct OutputWindowView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        MetalView(state: state, isOutput: true)
            .background(Color.black)
            .ignoresSafeArea()
            .frame(minWidth: 320, minHeight: 180)
            .background(WindowAccessor { w in
                state.outputWindow = w
                w.backgroundColor = .black
                w.collectionBehavior.insert(.fullScreenPrimary)
            })
            .onTapGesture(count: 2) { state.toggleOutputFullScreen() }
            // Sul proiettore il puntatore sparisce appena il mouse si ferma.
            .onContinuousHover { phase in
                if case .active = phase { NSCursor.setHiddenUntilMouseMoves(true) }
            }
            .onDisappear {
                if state.layout == .split { state.layout = .single }
            }
    }
}
