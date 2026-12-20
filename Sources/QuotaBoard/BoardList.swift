import SwiftUI

struct ListBody: View {
    @ObservedObject var session: BoardSession
    var now: Date
    @Environment(\.boardPalette) private var palette

    private var columnCount: Int { session.snapshots.count > 1 ? 2 : 1 }

    private var rows: [[ProviderSnapshot]] {
        guard columnCount == 2 else { return session.snapshots.map { [$0] } }
        var built: [[ProviderSnapshot]] = []
        var index = 0
        while index < session.snapshots.count {
            let end = min(index + 2, session.snapshots.count)
            built.append(Array(session.snapshots[index..<end]))
            index = end
        }
        return built
    }

    var body: some View {
        VStack(spacing: 0) {
            if !session.snapshots.isEmpty {
                VStack(spacing: 12) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(row) { snapshot in
                                accountTile(snapshot, now: now)
                            }
                            if row.count < columnCount {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
                .padding(10)
            }
            if !session.hidden.isEmpty {
                if !session.snapshots.isEmpty {
                    Groove(dark: palette.sGroove, light: palette.sGrooveHi)
                }
                hiddenBlock
                    .padding(.top, session.snapshots.isEmpty ? 10 : 14)
                    .padding(.bottom, 10)
                    .padding(.horizontal, 10)
            }
        }
    }

    private func accountTile(_ snapshot: ProviderSnapshot, now: Date) -> some View {
        AccountCard(session: session, snapshot: snapshot, now: now)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(palette.sLine, lineWidth: 1)
            )
    }

    private var hiddenBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("已隐藏")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(palette.ink3)
            ForEach(session.hidden) { snapshot in
                HStack(spacing: 6) {
                    Text(snapshot.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.ink2)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    KeyCap(title: "恢复", role: .soft) { session.restore(snapshot.billingIdentity) }
                }
            }
            if session.accountErrorKey == "hidden", let accountError = session.accountError {
                SignalRow(kind: .error, text: accountError)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
