import AppKit
import SwiftUI
import Testing
@testable import QuotaBoard

/// On a macOS desktop, use an empty temporary home. Neither test shows a window.
/// CFFIXED_USER_HOME="$(mktemp -d)" QUOTA_BOARD_LAYOUT_TEST=1 swift test --filter BoardLayoutTests
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["QUOTA_BOARD_LAYOUT_TEST"] == "1"))
struct BoardLayoutTests {
    let session: BoardSession
    let panel: NSPanel

    init() throws {
        let home = try #require(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"])
        let expectedHome = URL(fileURLWithPath: home).resolvingSymlinksInPath()
        let temporary = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/tmp")]
        try #require(temporary.contains { expectedHome.path.hasPrefix($0.resolvingSymlinksInPath().path + "/") })
        try #require(CredentialPaths.home.resolvingSymlinksInPath().path == expectedHome.path)
        try #require(!FileManager.default.fileExists(atPath: expectedHome.appendingPathComponent(".quota-board").path))

        _ = NSApplication.shared
        session = BoardSession(store: QuotaStore())
        session.viewMode = .list
        session.store.onChange = { [weak session] in session?.syncFromStore() }
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: BoardMetrics.width, height: 480),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
    }

    private func mount(_ host: NSViewController) {
        host.preferredContentSize = panel.frame.size
        panel.contentViewController = host
        session.onHeight = { [weak panel, weak host] height in
            let size = NSSize(width: BoardMetrics.width, height: height)
            host?.preferredContentSize = size
            panel?.setContentSize(size)
        }
    }

    // Wait for the header and the scrolling content to agree on a stable size.
    private func settle(_ expected: (CGFloat) -> Bool = { _ in true }) async throws {
        let host = try #require(panel.contentViewController)
        var previous: CGFloat = 0
        var stable = 0
        for _ in 0..<100 {
            host.view.layoutSubtreeIfNeeded()
            let height = host.view.fittingSize.height
            if height == previous, height == session.preferredHeight, height == panel.frame.height, expected(height) {
                stable += 1
                if stable == 3 { return }
            } else {
                stable = 0
            }
            previous = height
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Panel did not settle, last height \(previous)")
    }

    private var limit: CGFloat { min(BoardMetrics.maxHeight, (NSScreen.main?.visibleFrame.height ?? 800) - 48) }

    @Test func boardFollowsContentHeight() async throws {
        mount(PanelController(session: session))
        defer { panel.close() }
        let cards = (1...12).map { boardCard("codex-\($0)", plan: "Plus", used: Double($0)) }
        try await settle { $0 == 200 }
        session.snapshots = [cards[0]]
        try await settle { $0 > 200 && $0 < limit }
        let single = session.preferredHeight
        session.beginName(cards[0].billingIdentity)
        try await settle { $0 > single }
        session.cancelName()
        session.snapshots = cards
        try await settle { $0 == limit }
        session.viewMode = .chart
        try await settle { $0 > single && $0 < limit }
        session.viewMode = .list
        session.snapshots = [cards[0]]
        try await settle { $0 == single }
        session.snapshots = []
        try await settle { $0 == 200 }
        #expect(!panel.isVisible)
    }

    @Test func billingDraftSurvivesRefreshWhileScrolledToLastAccount() async throws {
        var saveFrame: CGRect = .zero
        let calendar = Calendar(identifier: .gregorian)
        let board = BoardView(session: session)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.calendar, calendar)
            .overlayPreferenceValue(AnchorMapKey.self) { anchors in
                GeometryReader { proxy in
                    if let save = anchors["billing-save"] {
                        Color.clear.onChange(of: proxy[save], initial: true) { _, frame in saveFrame = frame }
                    }
                }
                .allowsHitTesting(false)
            }
        let host = NSHostingController(rootView: board)
        mount(host)
        defer {
            panel.close()
            let file = BillingStore.fileURL()
            try? FileManager.default.removeItem(at: file)
            _ = rmdir(file.deletingLastPathComponent().path)
        }

        let key = "acct:synthetic"
        let april = try #require(BillingStore.day("2032-04-18", calendar: calendar))
        let june = try #require(BillingStore.day("2032-06-18", calendar: calendar))
        let december = try #require(BillingStore.day("2032-12-18", calendar: calendar))
        let original = BillingAnchor(at: april, renews: false, manual: false)
        let updated = BillingAnchor(at: june, renews: false, manual: false)
        var cards = (1...28).map { boardCard("codex-\($0)", plan: "Plus", used: Double($0)) }
        cards[27] = cards[27].replacing(billing: original, billingKey: key)
        let store = session.store
        store.integrateCodex(cards, baseline: [])
        session.beginBilling(key)
        try await settle { $0 == limit }

        let scroll = try #require(host.view.descendant(NSScrollView.self))
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        func viewport() -> CGRect { clip.convert(clip.bounds, to: host.view) }
        func scrollToEnd() {
            clip.scroll(to: NSPoint(x: 0, y: document.isFlipped ? document.bounds.height - clip.bounds.height : 0))
            scroll.reflectScrolledClipView(clip)
        }
        #expect(document.bounds.height > clip.bounds.height)
        #expect(!saveFrame.isEmpty && !viewport().intersects(saveFrame))
        scrollToEnd()
        try await settle()
        #expect(viewport().contains(saveFrame))

        // A completed edit without focus survives a refresh. Cancelling writes nothing.
        let unfocused = try #require(host.view.descendant(NSDatePicker.self))
        #expect(panel.firstResponder !== unfocused)
        unfocused.dateValue = december
        try #require(unfocused.sendAction(unfocused.action, to: unfocused.target))
        let changed = boardCard("codex-28", plan: "Plus", used: 54).replacing(billing: updated, billingKey: key)
        store.integrateCodex(cards.dropLast() + [changed], baseline: cards)
        try await settle()
        #expect(session.snapshots.last == changed)
        #expect(session.editingKey == key)
        #expect(session.draftDate == december)
        #expect(unfocused.dateValue == december)
        session.cancelBilling()
        try await settle()
        #expect(!FileManager.default.fileExists(atPath: BillingStore.fileURL().path))

        session.beginBilling(key)
        try await settle()
        scrollToEnd()
        try await settle()
        let picker = try #require(host.view.descendant(NSDatePicker.self))
        #expect(picker.dateValue == june)
        try #require(panel.makeFirstResponder(picker))
        func typeDigit(_ digit: String, code: UInt16) throws {
            // Only the offscreen picker receives these keystrokes.
            try #require(panel.firstResponder === picker)
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: digit, charactersIgnoringModifiers: digit,
                isARepeat: false, keyCode: code
            ))
            picker.keyDown(with: event)
        }
        try typeDigit("1", code: 18)
        #expect(session.draftDate == june)

        // Change both the sort position and display ID between the two digits of "12".
        store.isRefreshing = true
        session.syncFromStore()
        try await settle()
        let moved = boardCard("codex-relisted", plan: "Plus", used: 77, resetsAt: Date().addingTimeInterval(3600))
            .replacing(billing: original, billingKey: key)
        store.integrateCodex([moved] + cards.dropLast(), baseline: cards)
        store.isRefreshing = false
        session.syncFromStore()
        try await settle()
        #expect(session.snapshots.first == moved)
        #expect(session.listSnapshots.last == moved)
        #expect(viewport().contains(saveFrame))
        try typeDigit("2", code: 19)
        #expect(session.draftDate == december)

        store.integrateCodex([moved] + cards.prefix(2), baseline: cards)
        try await settle { $0 < limit }
        #expect(panel.firstResponder === picker)
        #expect(viewport().contains(saveFrame))
        session.saveBilling(key)
        try await settle()
        #expect(session.editingKey == nil)
        #expect(session.listSnapshots.first?.billingIdentity == key)
        #expect(session.listSnapshots.first?.billing?.manual == true)
        #expect(BillingStore.load() == [key: december])
        #expect(!panel.isVisible && !panel.isKeyWindow)
    }
}

private extension NSView {
    func descendant<T: NSView>(_ type: T.Type) -> T? {
        if let view = self as? T { return view }
        for child in subviews {
            if let view = child.descendant(type) { return view }
        }
        return nil
    }
}
