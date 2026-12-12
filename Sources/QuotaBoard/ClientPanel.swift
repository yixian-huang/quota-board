import AppKit
import Carbon.HIToolbox

/// The chord that shows or hides the board. Control-Option-Q stays out of the
/// system shortcuts, and the footer prints the same label.
@MainActor
enum SummonChord {
    static let label = "⌃⌥Q"
    static let keyCode = UInt32(kVK_ANSI_Q)
    static let modifiers = UInt32(controlKey | optionKey)
    /// False when the system refused the chord, so the footer does not advertise it.
    static var installed = false
}

/// Where the board sits. An on-screen status item keeps it underneath; a folded
/// item (Thaw, the notch overflow) has no anchor, so the board opens in the middle
/// of the visible screen instead of following the icon off screen.
enum ClientPlacement {
    static let gap: CGFloat = 6

    static func frame(size: NSSize, anchor: NSRect?, visible: NSRect) -> NSRect {
        let origin: NSPoint
        if let anchor {
            origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - gap - size.height)
        } else {
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        }
        return NSRect(origin: clamp(origin, size: size, visible: visible), size: size)
    }

    /// Keeps a window the user has dragged when a later reading changes its height.
    static func frame(size: NSSize, around center: NSPoint, visible: NSRect) -> NSRect {
        let origin = NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        return NSRect(origin: clamp(origin, size: size, visible: visible), size: size)
    }

    static func visibleFrame(around point: NSPoint) -> NSRect {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    }

    private static func clamp(_ origin: NSPoint, size: NSSize, visible: NSRect) -> NSPoint {
        let maxX = visible.maxX - size.width
        let maxY = visible.maxY - size.height
        return NSPoint(
            x: min(max(visible.minX, origin.x), max(visible.minX, maxX)),
            y: min(max(visible.minY, origin.y), max(visible.minY, maxY))
        )
    }
}

/// Borderless panels refuse key focus unless a subclass asks for it. Billing
/// dates and the escape key need a key window.
private final class ClientWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The board as its own window. The menu-bar click and the summon chord use the
/// same one, so a hidden icon can still open it.
@MainActor
final class ClientPanel: NSObject {
    let controller: PanelController
    private let window: ClientWindow
    private var anchor: NSRect?
    private var anchored = false
    private var shown = false
    private var outsideMonitor: Any?
    private var localMonitor: Any?
    /// Screen rect of the status item, when a click there should toggle instead of dismiss.
    var statusItemRect: (() -> NSRect?)?
    /// `fromPointer` is a click outside the card. The summon chord and escape are not.
    var onDismiss: (_ fromPointer: Bool) -> Void = { _ in }

    init(session: BoardSession) {
        controller = PanelController(session: session)
        window = ClientWindow(
            contentRect: NSRect(x: 0, y: 0, width: BoardMetrics.width, height: 480),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.isFloatingPanel = true
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
    }

    var isShown: Bool { shown }

    func show(anchor: NSRect?) {
        self.anchor = anchor
        anchored = anchor != nil
        window.isMovable = anchor == nil
        window.isMovableByWindowBackground = anchor == nil
        place(size: controller.preferredContentSize)
        installMonitors()
        window.alphaValue = 1
        window.orderFrontRegardless()
        window.makeKey()
        shown = true
    }

    /// Follow a still-visible status item. A folded icon keeps the board where it is.
    func follow(anchor: NSRect) {
        guard shown, anchored else { return }
        self.anchor = anchor
        place(size: window.frame.size)
    }

    func apply(size: NSSize) {
        controller.preferredContentSize = size
        guard shown else { return }
        if anchored {
            place(size: size)
            return
        }
        let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
        let visible = ClientPlacement.visibleFrame(around: center)
        window.setFrame(ClientPlacement.frame(size: size, around: center, visible: visible), display: true)
    }

    func hide(fromPointer: Bool = false) {
        guard shown else { return }
        shown = false
        removeMonitors()
        window.orderOut(nil)
        onDismiss(fromPointer)
    }

    private func place(size: NSSize) {
        let point = anchor.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let visible = ClientPlacement.visibleFrame(around: point)
        let frame = ClientPlacement.frame(size: size, anchor: anchored ? anchor : nil, visible: visible)
        window.setFrame(frame, display: shown)
    }

    private func installMonitors() {
        if outsideMonitor == nil {
            outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.closeIfClickIsOutside() }
                }
            }
        }
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.closeIfClickIsOutside(event) }
                return event
            }
        }
    }

    private func removeMonitors() {
        if let outsideMonitor {
            NSEvent.removeMonitor(outsideMonitor)
            self.outsideMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func closeIfClickIsOutside(_ event: NSEvent? = nil) {
        guard shown else { return }
        let point = event.map(screenPoint) ?? NSEvent.mouseLocation
        if window.frame.contains(point) { return }
        if let status = statusItemRect?(), status.contains(point) { return }
        hide(fromPointer: true)
    }

    private func screenPoint(_ event: NSEvent) -> NSPoint {
        guard let host = event.window else { return NSEvent.mouseLocation }
        return host.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
    }
}

/// One process-wide chord. Carbon delivers it while the app is in the background,
/// without Accessibility permission.
@MainActor
final class SummonKey {
    var onPress: () -> Void = {}
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func install() {
        guard hotKey == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let status = InstallEventHandler(target, { _, _, user in
            guard let user else { return noErr }
            let key = Unmanaged<SummonKey>.fromOpaque(user).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { key.onPress() }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else {
            Log.app.notice("summon hotkey handler failed: \(status)")
            return
        }
        let hotKeyID = EventHotKeyID(signature: 0x5142_7264, id: 1)
        var ref: EventHotKeyRef?
        let registered = RegisterEventHotKey(
            SummonChord.keyCode,
            SummonChord.modifiers,
            hotKeyID,
            target,
            OptionBits(kEventHotKeyExclusive),
            &ref
        )
        guard registered == noErr, let ref else {
            Log.app.notice("summon hotkey was not registered: \(registered)")
            return
        }
        hotKey = ref
        SummonChord.installed = true
    }
}
