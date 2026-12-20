import SwiftUI

struct ChartBody: View {
    @ObservedObject var session: BoardSession
    var now: Date
    @Environment(\.boardPalette) private var palette

    private let band: CGFloat = 174
    private let below: CGFloat = 76

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !session.snapshots.isEmpty {
                bridge
                    .padding(.top, 10)
                if TimelineMath.hasFutureReset(session.snapshots, now: now) {
                    TimelineBody(session: session, now: now)
                }
            }
            if !session.hidden.isEmpty {
                Text("已隐藏 \(session.hidden.count) 个，在列表视图里恢复")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.ink3)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, session.hidden.isEmpty ? 10 : 0)
    }

    private var bridge: some View {
        GeometryReader { geo in
            let count = CGFloat(max(session.snapshots.count, 1))
            let column = max(48, (geo.size.width - 22) / count)
            let width = max(geo.size.width, 22 + column * count)
            ScrollView(.horizontal, showsIndicators: width > geo.size.width + 1) {
                HStack(alignment: .top, spacing: 0) {
                    scaleGutter
                        .frame(width: 22, height: band)
                    ForEach(session.snapshots) { snapshot in
                        StripColumn(session: session, snapshot: snapshot, band: band, now: now)
                            .frame(width: column)
                    }
                }
                .frame(width: width, alignment: .leading)
                .background(alignment: .top) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(palette.well)
                        .frame(height: band)
                    gridLines
                        .frame(height: band)
                        .padding(.leading, 18)
                        .padding(.trailing, 6)
                }
            }
        }
        .frame(height: band + below)
    }

    private var scaleGutter: some View {
        ZStack(alignment: .topTrailing) {
            tick("100", y: 29)
            tick("50", y: 29 + 58)
            tick("0", y: 29 + 116)
            BoardIcon(kind: .reset, size: 10)
                .foregroundStyle(palette.ink3)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 9)
                .padding(.trailing, 3)
        }
    }

    private func tick(_ text: String, y: CGFloat) -> some View {
        Text(text)
            .font(.system(size: 8, design: .monospaced))
            .foregroundStyle(palette.ink3)
            .position(x: 8, y: y)
    }

    private var gridLines: some View {
        GeometryReader { proxy in
            let top: CGFloat = 29
            let mid = top + 58
            let low = top + 116
            Path { path in
                for y in [top, mid, low] {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                }
            }
            .stroke(palette.sLine, lineWidth: 1)
        }
    }
}

private struct StripColumn: View {
    @ObservedObject var session: BoardSession
    var snapshot: ProviderSnapshot
    var band: CGFloat
    var now: Date
    @Environment(\.boardPalette) private var palette
    @Environment(\.boardMeasuring) private var measuring
    @Environment(\.isFocused) private var focused
    @State private var hovered = false

    private var tipID: String { snapshot.id }

    var body: some View {
        let best = snapshot.tightest
        let tone = best.map { MeterTone.from(usedPercent: $0.usedPercent) }
        let worth = WorthMath.worth(snapshot, price: session.price(for: snapshot))
        VStack(spacing: 3) {
            VStack(spacing: 4) {
                if let best, let tone {
                    Text(Format.percent(best.remainingPercent))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.tone(tone))
                        .shadow(color: palette.glow(tone), radius: 4)
                        .frame(height: 16)
                } else {
                    LedDot(tone: .hot).frame(height: 16)
                }
                MeterBar(remaining: best?.remainingPercent ?? 0, tone: tone, vertical: true)
                    .padding(.bottom, 2)
                Text(best.flatMap { window in window.resetsAt.map { BoardFormat.briefReset($0, now: now) } } ?? (best == nil ? "" : "—"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.ink2)
                    .lineLimit(1)
                    .frame(height: 14)
            }
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .frame(height: band)
            .background(hovered || focused ? palette.sLine : .clear, in: RoundedRectangle(cornerRadius: 4))
            MarkView(kind: Mark.kind(for: snapshot), tone: tone, side: 16)
                .padding(.top, 2)
            Text(snapshot.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            Text(best?.label ?? "")
                .font(.system(size: 10))
                .foregroundStyle(palette.ink3)
                .lineLimit(1)
                .frame(height: 13)
            Text(worth.map { BoardFormat.money($0.left, currency: $0.currency) } ?? "")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.ink2)
                .lineLimit(1)
                .frame(height: 14)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .focusable(!measuring)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(best: best, worth: worth))
        .boardAnchor(enabled: !measuring, "tip-\(tipID)")
        .onHover { inside in
            hovered = inside
            if inside { showTip(best: best, worth: worth) } else if !focused { session.hideTip(id: tipID) }
        }
        .onChange(of: focused) { _, on in
            if on { showTip(best: best, worth: worth) } else if !hovered { session.hideTip(id: tipID) }
        }
    }

    private func showTip(best: QuotaWindow?, worth: Worth?) {
        if let best {
            var lines = [BoardFormat.resetLine(best)]
            if let worth {
                lines.append("剩余价值 \(BoardFormat.money(worth.left, currency: worth.currency)) / \(BoardFormat.money(worth.total, currency: worth.currency))")
            }
            session.showTip(id: tipID, title: snapshot.name, lines: lines)
        } else {
            session.showTip(id: tipID, title: snapshot.name, lines: [snapshot.error ?? "读取失败"])
        }
    }

    private func accessibilityText(best: QuotaWindow?, worth: Worth?) -> String {
        guard let best else { return "\(snapshot.name) \(snapshot.error ?? "")" }
        var text = "\(snapshot.name) \(BoardFormat.resetLine(best))"
        if let worth {
            text += "，剩余价值 \(BoardFormat.money(worth.left, currency: worth.currency))"
        }
        return text
    }
}

private struct TimelineBody: View {
    @ObservedObject var session: BoardSession
    var now: Date
    @Environment(\.boardPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("重置时间线")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(palette.ink3)
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        ForEach(session.snapshots) { snapshot in
                            TimelineLane(session: session, snapshot: snapshot, now: now)
                        }
                    }
                    laneGrid
                        .padding(.leading, 72)
                        .padding(.trailing, 54)
                        .allowsHitTesting(false)
                }
                axis
                    .padding(.leading, 72)
                    .padding(.trailing, 54)
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var laneGrid: some View {
        GeometryReader { proxy in
            ForEach(Array(TimelineMath.ticks.enumerated()), id: \.offset) { index, tick in
                Rectangle()
                    .fill(index == 0 ? palette.ink3 : palette.sLine)
                    .frame(width: 1)
                    .position(x: proxy.size.width * TimelineMath.position(minutes: tick.minutes) / 100, y: proxy.size.height / 2)
            }
        }
    }

    private var axis: some View {
        GeometryReader { proxy in
            ForEach(Array(TimelineMath.ticks.enumerated()), id: \.offset) { index, tick in
                Text(tick.label)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(palette.ink3)
                    .position(x: axisX(index: index, count: TimelineMath.ticks.count, width: proxy.size.width, minutes: tick.minutes), y: 9)
            }
        }
        .frame(height: 18)
    }

    private func axisX(index: Int, count: Int, width: CGFloat, minutes: Double) -> CGFloat {
        let raw = width * TimelineMath.position(minutes: minutes) / 100
        if index == 0 { return 12 }
        if index == count - 1 { return max(12, width - 14) }
        return raw
    }
}

private struct TimelineLane: View {
    @ObservedObject var session: BoardSession
    var snapshot: ProviderSnapshot
    var now: Date
    @Environment(\.boardPalette) private var palette
    @Environment(\.boardMeasuring) private var measuring
    @Environment(\.isFocused) private var focused
    @State private var hovered = false

    private var tipID: String { "lane-\(snapshot.id)" }
    private var dots: [TimelineMath.Dot] { TimelineMath.dots(snapshot.windows, now: now) }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                MarkView(kind: Mark.kind(for: snapshot), tone: snapshot.tightest.map { MeterTone.from(usedPercent: $0.usedPercent) }, side: 12)
                Text(snapshot.name)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.ink2)
                    .lineLimit(1)
            }
            .frame(width: 64, alignment: .leading)
            track
            Text(nextLabel)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .frame(width: 46, alignment: .trailing)
        }
        .frame(height: 20)
        .background(hovered || focused ? palette.sLine : .clear, in: RoundedRectangle(cornerRadius: 3))
        .contentShape(Rectangle())
        .focusable(!measuring)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .boardAnchor(enabled: !measuring, "tip-\(tipID)")
        .onHover { inside in
            hovered = inside
            if inside { showTip() } else if !focused { session.hideTip(id: tipID) }
        }
        .onChange(of: focused) { _, on in
            if on { showTip() } else if !hovered { session.hideTip(id: tipID) }
        }
    }

    private var nextLabel: String {
        guard let date = snapshot.windows.compactMap(\.resetsAt).filter({ $0 > now }).min() else { return "" }
        return BoardFormat.briefReset(date, now: now)
    }

    @ViewBuilder private var track: some View {
        if snapshot.windows.isEmpty {
            HStack(spacing: 5) {
                LedDot(tone: .hot)
                Text("读取失败")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.ink3)
                Spacer(minLength: 0)
            }
        } else if dots.isEmpty {
            Text("没有重置时间")
                .font(.system(size: 10))
                .foregroundStyle(palette.ink3)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            GeometryReader { proxy in
                Rectangle()
                    .fill(palette.sLine)
                    .frame(height: 1)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                ForEach(Array(dots.enumerated()), id: \.offset) { _, dot in
                    Circle()
                        .fill(palette.tone(dot.tone))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(palette.well, lineWidth: 2))
                        .shadow(color: palette.glow(dot.tone), radius: 3)
                        .position(x: proxy.size.width * dot.position / 100, y: proxy.size.height / 2)
                }
            }
        }
    }

    private var orderedLines: [String] {
        if snapshot.windows.isEmpty { return [snapshot.error ?? "读取失败"] }
        return snapshot.windows.sorted { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }.map { BoardFormat.resetLine($0) }
    }

    private var accessibilityText: String {
        "\(snapshot.name)：\(orderedLines.joined(separator: "；"))"
    }

    private func showTip() {
        session.showTip(id: tipID, title: snapshot.name, lines: orderedLines)
    }
}
