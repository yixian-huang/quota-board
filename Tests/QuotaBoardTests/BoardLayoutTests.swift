import AppKit
import Testing
@testable import QuotaBoard

/// On a macOS desktop, use an empty home so QuotaStore only sees the fixtures.
/// CFFIXED_USER_HOME="$(mktemp -d)" QUOTA_BOARD_LAYOUT_TEST=1 swift test --filter boardFollowsContentHeight
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["QUOTA_BOARD_LAYOUT_TEST"] == "1"))
func boardFollowsContentHeight() async throws {
    let home = try #require(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"])
    let expectedHome = URL(fileURLWithPath: home).resolvingSymlinksInPath()
    try #require(CredentialPaths.home.resolvingSymlinksInPath().path == expectedHome.path)
    try #require(!FileManager.default.fileExists(atPath: expectedHome.appendingPathComponent(".quota-board").path))

    _ = NSApplication.shared
    let session = BoardSession(store: QuotaStore())
    session.viewMode = .list
    let host = PanelController(session: session)
    let panel = NSPanel(
        contentRect: NSRect(origin: .zero, size: host.preferredContentSize),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
    )
    panel.isReleasedWhenClosed = false
    panel.alphaValue = 0
    panel.contentViewController = host
    defer { panel.close() }
    session.onHeight = { [weak panel, weak host] height in
        let size = NSSize(width: BoardMetrics.width, height: height)
        host?.preferredContentSize = size
        panel?.setContentSize(size)
    }

    // Wait for the header and the scrolling content to agree on a stable size.
    func settle(_ expected: (CGFloat) -> Bool) async throws {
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

    let limit = min(BoardMetrics.maxHeight, (NSScreen.main?.visibleFrame.height ?? 800) - 48)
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
