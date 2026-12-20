import SwiftUI

struct AccountCard: View {
    @ObservedObject var session: BoardSession
    var snapshot: ProviderSnapshot
    var now: Date
    @Environment(\.boardPalette) private var palette
    @Environment(\.boardMeasuring) private var measuring

    private var key: String { snapshot.billingIdentity }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headline
            if session.namingKey == key {
                NameEditor(session: session, key: key)
            } else if session.accountErrorKey == key, let accountError = session.accountError {
                SignalRow(kind: .error, text: accountError)
            }
            if snapshot.windows.isEmpty, let error = snapshot.error {
                SignalRow(kind: .fault, text: error)
            } else {
                if !snapshot.windows.isEmpty {
                    DialView(windows: snapshot.windows, now: now)
                }
                if let note = snapshot.note, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if snapshot.isStale, let error = snapshot.error {
                    SignalRow(kind: .stale, text: "沿用上次读数 · \(error)")
                }
            }
            if session.editingKey == key {
                BillingEditor(session: session, snapshot: snapshot)
            } else {
                billingRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headline: some View {
        HStack(spacing: 6) {
            MarkView(kind: Mark.kind(for: snapshot), tone: nil, side: 16)
            Text(snapshot.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            if let plan = snapshot.plan {
                Text(plan)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.ink3)
                    .lineLimit(1)
            }
            KeyCap(more: true, help: "更多", role: .flat, down: session.float == .card(key)) {
                session.toggleCardMenu(key)
            }
            .boardAnchor(enabled: !measuring, "card-\(key)")
            Spacer(minLength: 8)
            if let tightest = snapshot.tightest {
                Readout(
                    text: Format.percent(tightest.remainingPercent),
                    tone: MeterTone.from(usedPercent: tightest.usedPercent)
                )
            }
        }
        .frame(height: 24)
    }

    private var billingRow: some View {
        let face = Format.billingFace(snapshot.billing)
        let worth = WorthMath.worth(snapshot, price: session.price(for: snapshot))
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("账单日")
                .font(.system(size: 11))
                .foregroundStyle(palette.ink3)
            Text(face.text)
                .font(.system(size: 11))
                .foregroundStyle(palette.ink3)
                .monospacedDigit()
            Spacer(minLength: 8)
            if let worth {
                HStack(spacing: 0) {
                    Text(BoardFormat.money(worth.left, currency: worth.currency))
                        .foregroundStyle(palette.ink2)
                    Text(" / \(BoardFormat.money(worth.total, currency: worth.currency))")
                        .foregroundStyle(palette.ink3)
                }
                .font(.system(size: 11, design: .monospaced))
            }
        }
        .padding(.top, 2)
    }
}

private struct DialView: View {
    @Environment(\.boardPalette) private var palette
    var windows: [QuotaWindow]
    var now: Date

    private var showsPercent: Bool { windows.count > 1 }
    private var spans: [ResetSpan] {
        ResetLayout.spans(windows) { Format.shortReset($0, now: now) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                    Text(window.label)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.ink2)
                        .lineLimit(1)
                        .frame(height: 14, alignment: .leading)
                }
            }
            .frame(width: 66, alignment: .leading)
            VStack(spacing: 9) {
                ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                    MeterBar(
                        remaining: window.remainingPercent,
                        tone: MeterTone.from(usedPercent: window.usedPercent)
                    )
                    .frame(height: 14)
                }
            }
            .frame(maxWidth: .infinity)
            if showsPercent {
                VStack(alignment: .trailing, spacing: 9) {
                    ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                        Text(Format.percent(window.remainingPercent))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.tone(MeterTone.from(usedPercent: window.usedPercent)))
                            .shadow(color: palette.glow(MeterTone.from(usedPercent: window.usedPercent)), radius: 3)
                            .frame(height: 14, alignment: .trailing)
                    }
                }
                .frame(width: 30, alignment: .trailing)
            }
            VStack(spacing: 9) {
                ForEach(Array(spans.enumerated()), id: \.offset) { _, span in
                    resetCell(span)
                        .frame(height: CGFloat(span.rows) * 14 + CGFloat(max(span.rows - 1, 0)) * 9)
                }
            }
            .frame(width: 72, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }

    private func resetCell(_ span: ResetSpan) -> some View {
        HStack(spacing: 3) {
            if span.rows > 1 {
                BracketMark()
                    .stroke(palette.sLine, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                    .frame(width: 6)
            }
            Text(span.text)
                .font(.system(size: 10))
                .foregroundStyle(palette.ink3)
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
}

private struct NameEditor: View {
    @ObservedObject var session: BoardSession
    var key: String
    @FocusState private var focused: Bool
    @Environment(\.boardPalette) private var palette
    @Environment(\.boardMeasuring) private var measuring

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                TextField("账号名称", text: $session.draftName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.ink)
                    .focused($focused)
                    .onSubmit { session.saveName(key) }
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(palette.well, in: RoundedRectangle(cornerRadius: 4))
                KeyCap(title: "保存", role: .commit) { session.saveName(key) }
                if session.snapshots.first(where: { $0.billingIdentity == key })?.nameIsManual == true {
                    KeyCap(title: "清除", role: .soft) { session.clearName(key) }
                }
                KeyCap(title: "取消", role: .soft) { session.cancelName() }
            }
            if let nameError = session.nameError {
                SignalRow(kind: .error, text: nameError)
            }
        }
        .onAppear { if !measuring { focused = true } }
    }
}

private struct BillingEditor: View {
    @ObservedObject var session: BoardSession
    var snapshot: ProviderSnapshot
    @Environment(\.boardPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("账单日")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.ink3)
                DatePicker("", selection: $session.draftDate, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .frame(maxWidth: .infinity, alignment: .leading)
                KeyCap(title: "保存", role: .commit) { session.saveBilling(snapshot.billingIdentity) }
                if snapshot.billing?.manual == true {
                    KeyCap(title: "清除", role: .soft) { session.clearBilling(snapshot.billingIdentity) }
                }
                KeyCap(title: "取消", role: .soft) { session.cancelBilling() }
            }
            if let editError = session.editError {
                SignalRow(kind: .error, text: editError)
            }
        }
    }
}
