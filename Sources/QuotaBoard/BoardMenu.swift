import SwiftUI

extension BoardView {
    @ViewBuilder func floatLayer(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        ZStack(alignment: .topLeading) {
            if session.float != nil {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { session.closeFloats() }
            }
            if let tip = session.tip, let anchor = anchors["tip-\(tip.id)"] {
                TipCard(tip: tip)
                    .offset(tipOffset(proxy[anchor], in: proxy.size))
                    .allowsHitTesting(false)
            }
            if let float = session.float {
                menu(float, anchors: anchors, proxy: proxy)
            }
        }
    }

    @ViewBuilder private func menu(_ float: BoardFloat, anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        let rows = menuRows(float)
        let anchorID: String = switch float {
        case .look: "look"
        case .sort: "sort"
        case .card(let key): "card-\(key)"
        }
        if let anchor = anchors[anchorID] {
            let origin = menuOrigin(float, rect: proxy[anchor], rows: rows, in: proxy.size)
            MenuList(onScreen: menuOnScreen(float), rows: rows)
                .offset(x: origin.x, y: origin.y)
        }
    }

    private func menuOnScreen(_ float: BoardFloat) -> Bool {
        if case .card = float { return true }
        return false
    }

    private func menuOrigin(_ float: BoardFloat, rect: CGRect, rows: [MenuRow], in size: CGSize) -> CGPoint {
        let height = menuHeight(rows)
        let width: CGFloat = if case .look = float { 196 } else { 168 }
        let alignRight: Bool = if case .card = float { false } else { true }
        var x = alignRight ? rect.maxX - width : rect.minX
        var y = rect.maxY + 4
        if y + height > size.height - 8 { y = max(8, rect.minY - height - 4) }
        x = min(max(8, x), max(8, size.width - width - 8))
        return CGPoint(x: x, y: y)
    }

    private func menuRows(_ float: BoardFloat) -> [MenuRow] {
        switch float {
        case .look:
            var rows = PanelTheme.allCases.map { theme in
                MenuRow(id: theme.rawValue, title: theme.title, checked: session.theme == theme) {
                    session.pickTheme(theme)
                }
            }
            rows.append(MenuRow(id: "sep", title: "", separator: true) {})
            if session.canOpenAtLogin {
                rows.append(MenuRow(id: "login", title: "登录时打开", checked: session.opensAtLogin) {
                    session.toggleOpenAtLogin()
                })
            }
            rows.append(MenuRow(id: "remind", title: "每周剩 2 天提醒", checked: session.weeklyReminder) {
                session.toggleWeeklyReminder()
            })
            return rows
        case .sort:
            return [
                MenuRow(id: "expiry", title: "按到期", checked: session.sort == .expiry) { session.pickSort(.expiry) },
                MenuRow(id: "name", title: "按名称", checked: session.sort == .name) { session.pickSort(.name) },
            ]
        case .card(let key):
            guard let snapshot = session.snapshots.first(where: { $0.billingIdentity == key }) else { return [] }
            return cardRows(snapshot)
        }
    }

    private func cardRows(_ snapshot: ProviderSnapshot) -> [MenuRow] {
        let key = snapshot.billingIdentity
        var rows = [
            MenuRow(id: "billing", title: snapshot.billing == nil ? "设置账单日" : "修改账单日") {
                session.beginBilling(key)
            },
        ]
        if Mark.kind(for: snapshot) == .codex {
            rows.append(MenuRow(id: "rename", title: "改名") { session.beginName(key) })
            if snapshot.nameIsManual {
                rows.append(MenuRow(id: "clear-name", title: "清除名称") { session.clearName(key) })
            }
            rows.append(MenuRow(id: "sep", title: "", separator: true) {})
            rows.append(MenuRow(id: "hide", title: "移除") { session.hide(key) })
        }
        return rows
    }

    private func menuHeight(_ rows: [MenuRow]) -> CGFloat {
        let items = rows.filter { !$0.separator }.count
        let separators = rows.filter(\.separator).count
        return CGFloat(items) * 22 + CGFloat(separators) * 10 + 8
    }

    private func tipOffset(_ rect: CGRect, in size: CGSize) -> CGSize {
        let width: CGFloat = min(280, size.width - 16)
        var x = rect.midX - width / 2
        x = min(max(8, x), max(8, size.width - width - 8))
        let above = rect.minY > 78
        let y = above ? rect.minY - 70 : rect.maxY + 6
        return CGSize(width: x, height: y)
    }
}

extension PanelTheme: CaseIterable {
    static var allCases: [PanelTheme] { [.system, .light, .dark] }
}

private struct TipCard: View {
    @Environment(\.boardPalette) private var palette
    var tip: BoardTip

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tip.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.sInk)
            ForEach(Array(tip.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.sInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: 280, alignment: .leading)
        .background(palette.screen, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.sLine, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }
}
