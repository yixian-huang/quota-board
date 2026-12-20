import SwiftUI

struct ResetsPlaceholder: View {
    @Environment(\.boardPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("重置预告还没接上")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.ink)
            Text("这一页先占着。汇总服务接上之前，这里不会列出预告。")
                .font(.system(size: 12))
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Text("Quota Board 不直接读取 x.com。")
                .font(.system(size: 10))
                .foregroundStyle(palette.ink3)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 16)
    }
}

private struct ResetsBody: View {
    @ObservedObject var session: BoardSession
    var reduceMotion: Bool
    @Environment(\.boardPalette) private var palette

    var body: some View {
        let split = FeedLogic.split(session.feed.items)
        VStack(alignment: .leading, spacing: 0) {
            if session.feed.phase == .loading, session.feed.items.isEmpty {
                EmptyPane(text: "正在读取重置预告…", scanning: !reduceMotion)
            } else if session.feed.phase == .failed, session.feed.items.isEmpty, let error = session.feed.error {
                SignalRow(kind: .fault, text: error)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 14)
            } else {
                if session.feed.phase == .failed, let error = session.feed.error {
                    SignalRow(kind: .stale, text: "沿用上次同步 · \(error)")
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                }
                if session.feed.items.isEmpty {
                    EmptyPane(text: "暂时没有重置预告", scanning: false)
                }
                if !split.upcoming.isEmpty {
                    noticeSection("即将重置", items: split.upcoming, first: session.feed.phase != .failed)
                }
                if !split.past.isEmpty {
                    noticeSection("已过", items: split.past, first: split.upcoming.isEmpty && session.feed.phase != .failed)
                }
                Text("重置预告由第三方汇总服务提供，Quota Board 不直接读取 x.com。")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.ink3)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }
        }
    }

    private func noticeSection(_ title: String, items: [FeedItem], first: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !first {
                Groove(dark: palette.sGroove, light: palette.sGrooveHi)
            }
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(palette.ink3)
                .padding(.top, first ? 10 : 14)
                .padding(.bottom, 6)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                NoticeCard(session: session, item: item)
                    .padding(.bottom, index == items.count - 1 ? 0 : 8)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
    }
}

private struct NoticeCard: View {
    @ObservedObject var session: BoardSession
    var item: FeedItem
    @Environment(\.boardPalette) private var palette

    private var upcoming: Bool { FeedLogic.pending(item) }
    private var when: Date? { item.effectiveAt ?? item.scheduledAt }

    var body: some View {
        let hits = FeedLogic.affected(item, snapshots: session.snapshots)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                MarkView(kind: Mark.Kind.fromFeed(item.provider), tone: nil, side: 16)
                Text(item.providerTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    LedDot(tone: item.status.tone)
                    Text(item.status.title)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.ink2)
                }
                Spacer(minLength: 8)
                if let label = readout {
                    Readout(text: label, tone: nil, compact: true, struck: item.status == .cancelled)
                }
            }
            .frame(minHeight: 24)
            Text(item.summary)
                .font(.system(size: 12))
                .foregroundStyle(upcoming ? palette.ink : palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            if hits.isEmpty {
                Text("不影响你的账号")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.ink3)
            } else {
                Text("\(item.status == .cancelled ? "原定影响" : "影响") \(hits.map(\.name).joined(separator: "、")) · \(item.windowTitle())")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Text(sourceLine)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.ink3)
                    .lineLimit(1)
                Spacer(minLength: 8)
                KeyCap(title: "原帖", role: .soft) { session.open(item.sourceURL) }
            }
        }
        .padding(.vertical, 8)
    }

    private var readout: String? {
        guard let when else { return nil }
        if upcoming, let scheduled = item.scheduledAt { return Format.shortReset(scheduled) }
        return BoardFormat.stamp(when)
    }

    private var sourceLine: String {
        let who = item.authorHandle.map { "\(item.authorName) @\($0)" } ?? item.authorName
        return "\(who) · \(item.platformTitle) · \(BoardFormat.ago(item.postedAt))"
    }
}
