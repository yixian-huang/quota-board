import AppKit
import SwiftUI

/// The client window is a wide board, not a menu-bar strip. Two account columns
/// fit under a capped height; anything beyond that scrolls inside the screen.
enum BoardMetrics {
    static let width: CGFloat = 800
    static let maxHeight: CGFloat = 560
    /// Header, toolbar, footer, and the padding around them.
    static let chrome: CGFloat = 108
}

private struct AnchorMapKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct Measures: Equatable {
    var bus: CGFloat = 0
    var body: CGFloat = 0
}

private final class ProbeCache: @unchecked Sendable {
    var value: CGFloat = -1
}

private struct MeasureHeight: Layout, @unchecked Sendable {
    var cache: ProbeCache
    var onChange: (CGFloat) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        guard width > 300, let child = subviews.first else {
            return CGSize(width: width, height: 0)
        }
        // Nil height asks for the list's own height. The scroll view's proposal
        // is the viewport, which is what locked the panel at its first guess.
        let measured = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
        let next = measured.height.rounded()
        if next > 1, abs(self.cache.value - next) > 0.5 {
            self.cache.value = next
            let report = onChange
            DispatchQueue.main.async { report(next) }
        }
        return CGSize(width: width, height: max(measured.height, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

private struct BoardMeasuringKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var boardMeasuring: Bool {
        get { self[BoardMeasuringKey.self] }
        set { self[BoardMeasuringKey.self] = newValue }
    }
}

extension View {
    @ViewBuilder func boardAnchor(enabled: Bool, _ id: String) -> some View {
        if enabled {
            anchorPreference(key: AnchorMapKey.self, value: .bounds) { [id: $0] }
        } else {
            self
        }
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct BoardView: View {
    @ObservedObject var session: BoardSession
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heights = Measures()
    @State private var bodyProbe = ProbeCache()

    private var palette: BoardPalette { BoardPalette.make(dark: colorScheme == .dark) }

    private var busTotal: BusTotal? {
        guard session.page == .quota else { return nil }
        return WorthMath.bus(session.snapshots) { session.price(for: $0) }
    }

    private var scrollLimit: CGFloat {
        let room = BoardMetrics.maxHeight - BoardMetrics.chrome - heights.bus
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        return max(120, min(room, screen - 48 - BoardMetrics.chrome - heights.bus))
    }

    private var scrollHeight: CGFloat {
        let body = heights.body
        if body < 1 { return min(120, scrollLimit) }
        return min(body, scrollLimit)
    }

    private var panelHeight: CGFloat {
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let fitted = BoardMetrics.chrome + heights.bus + scrollHeight
        return min(screen - 48, BoardMetrics.maxHeight, max(200, fitted))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            boardBody(now: context.date)
        }
    }

    private func boardBody(now: Date) -> some View {
        VStack(spacing: 8) {
            header
            toolbar
            screen(now: now)
            footer(now: now)
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 8, trailing: 12))
        .frame(width: BoardMetrics.width, height: panelHeight)
        .background { plate }
        .coordinateSpace(name: "board")
        .overlayPreferenceValue(AnchorMapKey.self) { anchors in
            GeometryReader { proxy in
                floatLayer(anchors: anchors, proxy: proxy)
            }
            .allowsHitTesting(session.float != nil)
        }
        .environment(\.boardPalette, palette)
        .onPreferenceChange(ScrollOffsetKey.self) { session.noteScroll($0) }
        .onChange(of: panelHeight) { _, height in session.reportHeight(height) }
        .onChange(of: busTotal == nil) { _, absent in
            if absent, heights.bus != 0 { heights.bus = 0 }
        }
        .onAppear { session.reportHeight(panelHeight) }
    }

    private var plate: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(LinearGradient(
                stops: [
                    .init(color: palette.plateTop, location: 0),
                    .init(color: palette.plate, location: 0.4),
                    .init(color: palette.plateBottom, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            ))
            .overlay(alignment: .top) {
                palette.bevel.frame(height: 1).padding(.horizontal, 10)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.plateEdge, lineWidth: 1)
            }
    }

    private var header: some View {
        HStack(spacing: 7) {
            MarkView(kind: .board, side: 16, onScreen: false)
            Text("Quota Board")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.plateInk)
            Spacer(minLength: 8)
            KeyCap(look: session.theme, help: "外观：\(session.theme.title)", role: .icon, down: session.float == .look) {
                session.toggleLook()
            }
            .anchorPreference(key: AnchorMapKey.self, value: .bounds) { ["look": $0] }
            KeyCap(
                icon: .refresh,
                help: "刷新",
                role: .icon,
                locked: session.refreshing,
                spinning: session.refreshing && !reduceMotion
            ) {
                session.refresh()
            }
        }
        .frame(height: 22)
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                KeyCap(title: "剩余额度", role: .segment(session.page == .quota)) { session.setPage(.quota) }
                KeyCap(title: "重置预告", badge: session.upcomingNotices, role: .segment(session.page == .resets)) {
                    session.setPage(.resets)
                }
            }
            .padding(2)
            .background(palette.slot, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onMoveCommand { direction in
                guard direction == .left || direction == .right else { return }
                session.setPage(session.page == .quota ? .resets : .quota)
            }
            Spacer(minLength: 8)
            if session.page == .quota {
                HStack(spacing: 2) {
                    KeyCap(icon: .list, help: "列表视图", role: .segment(session.viewMode == .list)) {
                        session.setView(.list)
                    }
                    KeyCap(icon: .chart, help: "图表视图", role: .segment(session.viewMode == .chart)) {
                        session.setView(.chart)
                    }
                }
                .padding(2)
                .background(palette.slot, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                KeyCap(
                    title: session.sort == .name ? "按名称" : "按到期",
                    icon: .chevron,
                    help: "排序",
                    role: .plate,
                    down: session.float == .sort
                ) {
                    session.toggleSort()
                }
                .anchorPreference(key: AnchorMapKey.self, value: .bounds) { ["sort": $0] }
            }
        }
        .frame(height: 24)
    }

    private func screen(now: Date) -> some View {
        VStack(spacing: 0) {
            if let busTotal {
                BusHeader(total: busTotal)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { newHeight in
                        rememberBus(newHeight)
                    }
            }
            ScrollView {
                screenBody(now: now)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(
                            key: ScrollOffsetKey.self,
                            value: proxy.frame(in: .named("board")).minY
                        )
                    })
            }
            .frame(height: scrollHeight)
        }
        .background {
            MeasureHeight(cache: bodyProbe, onChange: rememberBody) {
                screenBody(now: now)
                    .environment(\.boardMeasuring, true)
            }
            .hidden()
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
        .background { screenFill }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .bottom) {
            palette.lip.frame(height: 1).offset(y: 1)
        }
        .environment(\.boardPalette, palette.screened())
        .environment(\.colorScheme, .dark)
    }

    private var screenFill: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(LinearGradient(colors: [palette.screenTop, palette.screen], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .top) {
                LinearGradient(colors: [Color.white.opacity(0.05), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 120)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.black.opacity(palette.dark ? 0.75 : 0.55), lineWidth: 1)
            }
    }

    @ViewBuilder private func screenBody(now: Date) -> some View {
        if session.page == .resets {
            ResetsPlaceholder()
        } else if session.snapshots.isEmpty && session.hidden.isEmpty {
            EmptyPane(
                text: session.refreshing ? "正在读取本机登录…" : "还没有额度数据",
                scanning: session.refreshing && !reduceMotion
            )
        } else if session.viewMode == .chart {
            ChartBody(session: session, now: now)
        } else {
            ListBody(session: session, now: now)
        }
    }

    private func footer(now: Date) -> some View {
        let date = session.page == .quota ? session.lastUpdated : session.feed.updated
        return HStack(spacing: 8) {
            Text(date.map { Format.updated($0, now: now) } ?? "等待第一次读取")
                .font(.system(size: 11))
                .foregroundStyle(palette.plateInk3)
                .monospacedDigit()
            Spacer(minLength: 8)
            if SummonChord.installed {
                Text(SummonChord.label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.plateInk2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(palette.plateEdge, lineWidth: 1)
                    )
                    .help("快捷键：唤出或收起")
            }
            KeyCap(title: "退出", role: .plate) { session.quit() }
        }
        .frame(height: 20)
    }

    private func rememberBus(_ height: CGFloat) {
        let next = height.rounded()
        guard next > 1, abs(heights.bus - next) > 0.5 else { return }
        heights.bus = next
    }

    private func rememberBody(_ height: CGFloat) {
        let next = height.rounded()
        guard next > 1, abs(heights.body - next) > 0.5 else { return }
        heights.body = next
    }
}

private struct BusHeader: View {
    @Environment(\.boardPalette) private var palette
    var total: BusTotal

    var body: some View {
        let tone = MeterTone.from(usedPercent: total.usedPercent)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("剩余价值")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(palette.ink3)
                    Text(BoardFormat.money(total.left, currency: total.currency))
                        .font(.system(size: 30, weight: .medium, design: .monospaced))
                        .tracking(-0.6)
                        .foregroundStyle(palette.tone(tone))
                        .shadow(color: palette.glow(tone), radius: 7)
                        .lineLimit(1)
                }
                VStack(alignment: .trailing, spacing: 3) {
                    Text("共 \(BoardFormat.money(total.total, currency: total.currency)) 每月")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.ink2)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    MeterBar(remaining: total.ratio * 100, tone: tone, thickness: 10)
                    HStack {
                        ForEach(["0", "25", "50", "75", "100"], id: \.self) { tick in
                            Text(tick)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(palette.ink3)
                                .frame(maxWidth: .infinity, alignment: tick == "0" ? .leading : (tick == "100" ? .trailing : .center))
                        }
                    }
                }
            }
            Text(note)
                .font(.system(size: 10))
                .foregroundStyle(palette.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) {
            Groove(dark: palette.sGroove, light: palette.sGrooveHi)
        }
    }

    private var note: String {
        var text = "按月费 × 最紧一档的剩余比例估算"
        if total.excluded > 0 {
            text += " · 不含没有月费或读不到的 \(total.excluded) 个账号"
        }
        return text
    }
}

struct EmptyPane: View {
    @Environment(\.boardPalette) private var palette
    var text: String
    var scanning: Bool
    @State private var sweep = false

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(palette.ink2)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .overlay {
                if scanning {
                    GeometryReader { proxy in
                        LinearGradient(colors: [.clear, palette.sLine, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: proxy.size.width * 0.4)
                            .offset(x: sweep ? proxy.size.width : -proxy.size.width * 0.4)
                            .onAppear {
                                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                                    sweep = true
                                }
                            }
                    }
                    .allowsHitTesting(false)
                }
            }
            .clipped()
    }
}
