import AppKit
import SwiftUI

private final class ChromeHook: @unchecked Sendable {
    weak var controller: PanelController?

    init(controller: PanelController) {
        self.controller = controller
    }

    func fire() {
        MainActor.assumeIsolated { controller?.applyChrome() }
    }
}

@MainActor
final class PanelController: NSHostingController<BoardView> {
    let session: BoardSession
    private var escapeMonitor: Any?
    private var appearanceObservation: NSKeyValueObservation?
    private var chromeHook: ChromeHook?

    init(session: BoardSession) {
        self.session = session
        super.init(rootView: BoardView(session: session))
        sizingOptions = [.preferredContentSize]
        preferredContentSize = NSSize(width: BoardMetrics.width, height: 480)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.layer?.masksToBounds = true
        applyChrome()
        installEscape()
        let hook = ChromeHook(controller: self)
        chromeHook = hook
        appearanceObservation = view.observe(\.effectiveAppearance) { _, _ in
            hook.fire()
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        appearanceObservation = nil
        chromeHook = nil
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    func applyChrome() {
        let appearance: NSAppearance? = switch session.theme {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        if view.appearance?.name != appearance?.name {
            view.appearance = appearance
        }
        // The plate draws the rounded card. A filled window background would square the corners.
        view.window?.isOpaque = false
        view.window?.backgroundColor = .clear
    }

    /// Escape closes a menu first. A bare escape dismisses the board, except while
    /// a field editor is open, where it belongs to that field.
    var onEscape: (() -> Void)?

    private func installEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                if self.session.consumeEscape() { return true }
                if self.view.window?.firstResponder is NSTextView { return false }
                self.onEscape?()
                return true
            }
            return consumed ? nil : event
        }
    }
}
