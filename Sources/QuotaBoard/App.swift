import AppKit
import Network
import UserNotifications

private nonisolated(unsafe) var retainedDelegate: AppDelegate?

@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--self-test") {
            exit(Int32(SelfTest.run()))
        }
        if CommandLine.arguments.contains("--snapshot") {
            do {
                let data = try LocalSnapshotServer.read().encoded()
                FileHandle.standardOutput.write(data + Data([10]))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Quota Board 本机快照不可用，请确认菜单栏程序正在运行。\n".utf8))
                exit(1)
            }
        }
        if CommandLine.arguments.contains("--dump") {
            Task {
                let listed = AccountStore.load().apply(await QuotaService.fetchAll()).visible
                let snapshots = BillingOverrides.apply(listed, manual: BillingStore.load())
                for snapshot in snapshots {
                    print(snapshot.dumpLine)
                }
                fflush(stdout)
                exit(0)
            }
            dispatchMain()
        }

        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let delegate = AppDelegate()
            retainedDelegate = delegate
            app.delegate = delegate
            app.run()
        }
    }
}

@MainActor
final class QuotaStore {
    private var fetched: [ProviderSnapshot] = []
    private var manual: [String: Date] = BillingStore.load()
    private var accounts = AccountStore.load()
    var snapshots: [ProviderSnapshot] = []
    var hidden: [ProviderSnapshot] = []
    var isRefreshing = false
    var lastUpdated: Date?
    var onChange: (() -> Void)?
    private var nextRead: Task<Void, Never>?
    private var readAgainSoon = false
    private var networkUp: Bool?
    private var pathMonitor: NWPathMonitor?
    private var wakeObserver: NSObjectProtocol?

    func start() {
        restoreCache()
        watchSystem()
        schedule(after: 0)
    }

    func refresh(userInitiated: Bool = false) async {
        guard !isRefreshing else {
            if userInitiated { readAgainSoon = true }
            return
        }
        isRefreshing = true
        publish()
        let baseline = fetched
        let fresh = await QuotaService.fetchAll(
            force: userInitiated,
            onUpdate: { @MainActor snapshot in
                self.integrate(snapshot, baseline: baseline)
            },
            onCodex: { @MainActor snapshots in
                self.integrateCodex(snapshots, baseline: baseline)
            }
        )
        fetched = mergeSnapshots(previous: baseline, fresh: fresh)
        lastUpdated = Date()
        isRefreshing = false
        overlay()
        publish()
        saveCache()
        let delay = readAgainSoon ? 2 : RefreshPlan.delay(snapshots)
        readAgainSoon = false
        let failedCount = fetched.filter { $0.error != nil }.count
        Log.app.info("read \(fetched.count) cards, \(failedCount) with errors; next read in \(Int(delay))s")
        schedule(after: delay)
    }

    private func integrate(_ snapshot: ProviderSnapshot, baseline: [ProviderSnapshot]) {
        var next = fetched
        if let index = next.firstIndex(where: { $0.id == snapshot.id }) {
            next[index] = snapshot
        } else {
            next.append(snapshot)
        }
        fetched = mergeSnapshots(previous: baseline, fresh: next)
        overlay()
        publish()
    }

    private func integrateCodex(_ snapshots: [ProviderSnapshot], baseline: [ProviderSnapshot]) {
        let kept = fetched.filter { !QuotaStore.isCodexBatch($0) }
        fetched = mergeSnapshots(previous: baseline, fresh: kept + snapshots)
        overlay()
        publish()
    }

    func setManualBilling(key: String, day: Date) -> Bool {
        var next = manual
        next[key] = Calendar.current.startOfDay(for: day)
        guard write(next) else { return false }
        manual = next
        overlay()
        publish()
        return true
    }

    func clearManualBilling(key: String) -> Bool {
        var next = manual
        next.removeValue(forKey: key)
        guard write(next) else { return false }
        manual = next
        overlay()
        publish()
        return true
    }

    func setAccountName(key: String, name: String) -> Bool {
        guard let name = AccountDirectory.normalize(name) else { return false }
        var next = accounts
        next.names[key] = name
        guard write(next) else { return false }
        accounts = next
        overlay()
        publish()
        return true
    }

    func clearAccountName(key: String) -> Bool {
        var next = accounts
        next.names.removeValue(forKey: key)
        guard write(next) else { return false }
        accounts = next
        overlay()
        publish()
        return true
    }

    func hideAccount(key: String) -> Bool {
        var next = accounts
        next.hidden.insert(key)
        guard write(next) else { return false }
        accounts = next
        overlay()
        publish()
        return true
    }

    func restoreAccount(key: String) -> Bool {
        var next = accounts
        next.hidden.remove(key)
        guard write(next) else { return false }
        accounts = next
        overlay()
        publish()
        return true
    }

    var sort: BoardSort { accounts.sort }

    func setSort(_ sort: BoardSort) -> Bool {
        var next = accounts
        next.sort = sort
        guard write(next) else { return false }
        accounts = next
        overlay()
        publish()
        return true
    }

    private func write(_ entries: [String: Date]) -> Bool {
        (try? BillingStore.save(entries)) != nil
    }

    private func write(_ directory: AccountDirectory) -> Bool {
        (try? AccountStore.save(directory)) != nil
    }

    private func overlay() {
        let listed = accounts.apply(fetched)
        snapshots = BillingOverrides.apply(listed.visible, manual: manual)
        hidden = listed.hidden
    }

    /// Codex cards and gateway failure cards arrive together and are replaced together.
    nonisolated static func isCodexBatch(_ snapshot: ProviderSnapshot) -> Bool {
        snapshot.id == "codex" || snapshot.id.hasPrefix("codex-") || snapshot.id.hasPrefix("upstream-")
    }

    /// One pending read at a time. The suspending clock does not count system sleep;
    /// waking schedules its own read.
    private func schedule(after seconds: TimeInterval) {
        nextRead?.cancel()
        nextRead = Task { [weak self] in
            if seconds > 0 {
                do {
                    try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(5), clock: .suspending)
                } catch {
                    return
                }
            }
            await self?.refresh()
        }
    }

    /// Read soon. A read already under way is followed by another one, since it may have started offline.
    private func readSoon(after seconds: TimeInterval) {
        if isRefreshing {
            readAgainSoon = true
        } else {
            schedule(after: seconds)
        }
    }

    private func watchSystem() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                Log.app.info("woke from sleep")
                self?.readSoon(after: 5)
            }
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(up) }
        }
        monitor.start(queue: DispatchQueue(label: "QuotaBoard.network"))
        pathMonitor = monitor
    }

    private func networkChanged(_ up: Bool) {
        let wasDown = networkUp == false
        networkUp = up
        if up, wasDown {
            Log.app.info("network is back")
            readSoon(after: 2)
        }
    }

    private func restoreCache() {
        guard let cache = BoardCacheStore.load() else { return }
        UpstreamMemory.seed(cache.upstreams)
        fetched = cache.launchSnapshots
        lastUpdated = cache.savedAt
        overlay()
        publish()
    }

    private func saveCache() {
        let cache = BoardCache(savedAt: lastUpdated ?? Date(), snapshots: fetched, upstreams: UpstreamMemory.contents)
        do {
            try BoardCacheStore.save(cache)
        } catch {
            Log.app.notice("saving the last reading failed: \(Log.describe(error))")
        }
    }

    private func publish() {
        onChange?()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = QuotaStore()
    private var snapshotServer: LocalSnapshotServer?
    private var statusItem: NSStatusItem?
    private var client: ClientPanel?
    private let summonKey = SummonKey()
    private let reminders = ReminderCoordinator()
    private let noticePresenter = NoticePresenter()
    private var panel: PanelController?
    private var session: BoardSession?
    private var endingExpandedInterface = false
    private var anchorWasVisible = false
    private var retractScheduled = false
    /// Coalesces the icon reassignment until a Thaw fold stops resizing the item.
    private var menuIconRestore: DispatchWorkItem?
    private var menuIconWasShown = false
    private var menuIconWidth: CGFloat = 0
    private var panelSizeGeneration = 0
    private var anchorObservers: [NSObjectProtocol] = []
    private weak var watchedAnchor: NSWindow?
    /// The click that dismisses the board is delivered again as the button
    /// action, or as a new expanded-interface session. Ignore shows briefly.
    private var suppressShowUntil: TimeInterval = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.isVisible = true
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        item.button?.imagePosition = .imageLeft
        item.button?.imageHugsTitle = true
        item.button?.title = "读取中"
        item.button?.image = Mark.icon(.board, side: 14)
        item.button?.toolTip = "Quota Board（\(SummonChord.label)）"
        item.button?.setAccessibilityLabel("Quota Board")
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        statusItem = item
        if NoticeSupport.available {
            noticePresenter.onOpen = { [weak self] in self?.showClient() }
            UNUserNotificationCenter.current().delegate = noticePresenter
        }

        // Creating NSHostingController collapses a freshly created status item to
        // zero height on macOS 27. Build the panel after the bar has a real frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.bootAfterStatusItemReady()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        snapshotServer?.stop()
    }

    private func bootAfterStatusItemReady() {
        let session = BoardSession(store: store)
        self.session = session
        do {
            snapshotServer = try LocalSnapshotServer()
        } catch {
            Log.app.notice("Local snapshot service unavailable")
        }
        store.onChange = { [weak self] in
            if let store = self?.store {
                self?.snapshotServer?.publish(store.snapshots, asOf: store.lastUpdated, refreshing: store.isRefreshing)
            }
            self?.renderTitle()
            self?.session?.syncFromStore()
            self?.reminders.consider(self?.store.snapshots ?? [])
        }
        session.onReminder = { [weak self] in
            self?.reminders.consider(self?.store.snapshots ?? [])
        }
        installPanel()
        store.start()
        renderTitle()
        watchAnchor()
        statusItem?.isVisible = true
    }

    private func installPanel() {
        guard client == nil, let session else { return }
        summonKey.onPress = { [weak self] in
            self?.toggleClient(fromPointer: false)
        }
        summonKey.install()
        let client = ClientPanel(session: session)
        client.statusItemRect = { [weak self] in
            self?.statusItemScreenRect()
        }
        client.onDismiss = { [weak self] fromPointer in
            self?.clientDidDismiss(fromPointer: fromPointer)
        }
        self.client = client
        panel = client.controller
        panel?.onEscape = { [weak self] in
            self?.closeClient()
        }
        session.onChrome = { [weak self] _ in
            self?.panel?.applyChrome()
        }
        session.onHeight = { [weak self] height in
            self?.applyPanelSize(height)
        }
        statusItem?.isVisible = true
        watchAnchor()
    }

    private func ensurePanel() {
        if client == nil { installPanel() }
    }

    /// A size applied during the SwiftUI update is dropped while the board is open.
    /// The generation skips a stale retry when a newer height is already queued.
    private func applyPanelSize(_ height: CGFloat) {
        panelSizeGeneration += 1
        let generation = panelSizeGeneration
        let size = NSSize(width: BoardMetrics.width, height: height)
        client?.apply(size: size)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panelSizeGeneration == generation else { return }
            self.client?.apply(size: size)
        }
    }

    private func clientDidDismiss(fromPointer: Bool) {
        if fromPointer { suppressShowFromThisClick() }
        statusItem?.button?.highlight(false)
        session?.panelClosed()
        anchorWasVisible = false
        if !endingExpandedInterface {
            cancelExpandedInterfaceSession()
        }
    }

    @objc private func togglePopover() {
        toggleClient(fromPointer: true)
    }

    private func toggleClient(fromPointer: Bool) {
        ensurePanel()
        guard let client else { return }
        if client.isShown {
            if fromPointer { suppressShowFromThisClick() }
            closeClient()
            cancelExpandedInterfaceSession()
            return
        }
        guard !showSuppressed else { return }
        showClient()
    }

    /// macOS 27 asks the delegate to present an expanded interface, but folding
    /// the overflow list does not end that session. Selectors stay unresolved
    /// so this still builds against an SDK that predates the API.
    private func adoptExpandedInterfaceIfAvailable() {
        let setter = NSSelectorFromString("setExpandedInterfaceDelegate:")
        guard let item = statusItem, item.responds(to: setter) else { return }
        item.perform(setter, with: self)
    }

    @objc(statusItem:didBeginExpandedInterfaceSession:)
    func statusItem(_ statusItem: NSStatusItem, didBeginExpandedInterfaceSession session: NSObject) {
        guard !showSuppressed else { return }
        showClient()
    }

    @objc(statusItemDidEndExpandedInterfaceSession:animated:)
    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated _: Bool) {
        closeClient()
    }

    private func showClient() {
        ensurePanel()
        guard let client, !client.isShown else { return }
        anchorWasVisible = anchorIsShown()
        session?.panelOpened()
        client.show(anchor: anchorWasVisible ? statusItemScreenRect() : nil)
        statusItem?.button?.highlight(true)
        watchAnchor()
    }

    private func statusItemScreenRect() -> NSRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func watchAnchor() {
        guard let button = statusItem?.button else { return }
        button.postsFrameChangedNotifications = true
        guard let window = button.window else { return }
        if watchedAnchor === window, !anchorObservers.isEmpty { return }
        for token in anchorObservers {
            NotificationCenter.default.removeObserver(token)
        }
        anchorObservers.removeAll()
        watchedAnchor = window
        let signals: [(Notification.Name, AnyObject)] = [
            (NSWindow.didChangeOcclusionStateNotification, window),
            (NSWindow.didMoveNotification, window),
            (NSWindow.didResizeNotification, window),
            (NSView.frameDidChangeNotification, button),
        ]
        for (name, object) in signals {
            let token = NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.anchorGeometryChanged() }
            }
            anchorObservers.append(token)
        }
    }

    /// Thaw and the macOS 27 overflow fold the status item through a narrow width.
    /// `imageHugsTitle` keeps the image rect from that pass until `image` is
    /// assigned again, and a non-template logo is not redrawn on a pure move.
    private func anchorGeometryChanged() {
        retractIfAnchorHidden()
        let shown = anchorIsShown()
        let width = statusItem?.button?.bounds.width ?? 0
        let becameShown = shown && !menuIconWasShown
        let widened = shown && width > menuIconWidth + 0.5
        menuIconWasShown = shown
        menuIconWidth = width
        if client?.isShown == true, anchorWasVisible, shown, let anchor = statusItemScreenRect() {
            client?.follow(anchor: anchor)
        }
        guard becameShown || widened else { return }
        scheduleMenuIconRestore()
    }

    private func scheduleMenuIconRestore() {
        menuIconRestore?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.menuIconRestore = nil
            guard self.anchorIsShown() else { return }
            self.applyMenuFace()
        }
        menuIconRestore = work
        // The last move notification can still be mid-fold. Assign after it stops.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func retractIfAnchorHidden() {
        guard client?.isShown == true else { return }
        if anchorIsShown() {
            anchorWasVisible = true
            return
        }
        guard anchorWasVisible, !retractScheduled else { return }
        retractScheduled = true
        // Closing inside the move notification is ignored. Wait until the fold settles.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.retractScheduled = false
            guard self.client?.isShown == true, !self.anchorIsShown() else { return }
            self.anchorWasVisible = false
            self.closeClient()
            self.cancelExpandedInterfaceSession()
        }
    }

    /// Folding the overflow list parks the button across the notch. Occlusion
    /// flips while the icon is still on screen, so the menu-bar bands decide.
    private func anchorIsShown() -> Bool {
        guard let frame = statusItem?.button?.window?.frame, frame.width > 1, frame.height > 1 else { return false }
        for screen in NSScreen.screens where frame.intersects(screen.frame) {
            let visible = menuBands(screen).reduce(CGFloat(0)) { $0 + frame.intersection($1).width }
            if visible >= frame.width * 0.75 { return true }
        }
        return false
    }

    private func menuBands(_ screen: NSScreen) -> [NSRect] {
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
           left.width > 1, right.width > 1 {
            return [left, right]
        }
        let height = max(screen.safeAreaInsets.top, 24)
        return [NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height)]
    }

    private func closeClient() {
        guard client?.isShown == true else { return }
        endingExpandedInterface = true
        client?.hide()
        endingExpandedInterface = false
    }

    private func suppressShowFromThisClick() {
        let until = ProcessInfo.processInfo.systemUptime + 0.4
        if until > suppressShowUntil { suppressShowUntil = until }
    }

    private var showSuppressed: Bool {
        ProcessInfo.processInfo.systemUptime < suppressShowUntil
    }

    private func cancelExpandedInterfaceSession() {
        let getter = NSSelectorFromString("expandedInterfaceSession")
        let cancel = NSSelectorFromString("cancel")
        guard let item = statusItem, item.responds(to: getter),
              let session = item.perform(getter)?.takeUnretainedValue() as? NSObject,
              session.responds(to: cancel) else { return }
        endingExpandedInterface = true
        session.perform(cancel)
        endingExpandedInterface = false
    }

    private func renderTitle() {
        let spoken = MenuTitle.text(for: store.snapshots)
        applyMenuFace()
        statusItem?.isVisible = true
        statusItem?.button?.setAccessibilityLabel("Quota Board \(spoken)")
    }

    /// A new image is required. Assigning the same object does not make
    /// `imageHugsTitle` rebuild a rect it computed at zero width.
    private func applyMenuFace() {
        guard let button = statusItem?.button else { return }
        let face = MenuBarTitle.face(store.snapshots)
        button.image = face.kind.map { Mark.icon($0, side: 14, appearance: button.effectiveAppearance) }
        button.title = face.title
        button.needsDisplay = true
    }
}
