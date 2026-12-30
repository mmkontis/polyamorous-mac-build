import SwiftUI

/// The order a CLI's accounts are used in. Made by the app (Router.rank) until you drag one in the Accounts page: then yours counts,
/// first to last, until Auto is switched on again. Kept per CLI, as the accounts' ids.
@MainActor
enum AccountOrder {
    nonisolated static func key(_ p: Provider) -> String { "accountOrder." + p.rawValue }

    /// Your order, nil on Auto.
    nonisolated static func ids(_ p: Provider) -> [String]? { UserDefaults.standard.stringArray(forKey: key(p)).flatMap { $0.isEmpty ? nil : $0 } }

    /// Where an account stands in your order, nil on Auto. One that came later stands after the others.
    nonisolated static func place(_ a: Account) -> Int? { ids(a.provider).map { $0.firstIndex(of: a.id) ?? $0.count } }

    static func set(_ p: Provider, _ ids: [String]?) {
        if let ids, !ids.isEmpty { UserDefaults.standard.set(ids, forKey: key(p)) } else { UserDefaults.standard.removeObject(forKey: key(p)) }
        // Every list of accounts, and the next chat's.
        AppModel.shared.usage.objectWillChange.send()
    }

    /// The accounts as the page shows them: yours in your order wherever they stand with their limits, else the next one first.
    nonisolated static func shown(_ list: [Outlook], _ p: Provider) -> [Outlook] {
        guard let mine = ids(p) else { return list }
        func at(_ o: Outlook) -> Int { mine.firstIndex(of: o.id) ?? mine.count }
        return list.enumerated().sorted { (at($0.element), $0.offset) < (at($1.element), $1.offset) }.map(\.element)
    }

    /// `id` in the place of `target`, the others moved up or down.
    nonisolated static func moved(_ ids: [String], _ id: String, to target: String) -> [String] {
        guard id != target, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else { return ids }
        var out = ids
        out.remove(at: from)
        out.insert(id, at: to)
        return out
    }

    /// The accounts of a CLI as they are used now, without those signed out and second profiles.
    static func current(_ p: Provider) -> [String] { shown(AccountRoom.mine(Router.outlooks(provider: p)).filter { !$0.account.isVPS }, p).map(\.id) }

    /// One place up or down, from the row's menu.
    nonisolated static func stepped(_ ids: [String], _ id: String, by step: Int) -> [String] {
        guard let i = ids.firstIndex(of: id), ids.indices.contains(i + step) else { return ids }
        return moved(ids, id, to: ids[i + step])
    }
}

/// A row that is dragged, from the first pull until it is dropped. The order is kept when it is let go: a pull that ends nowhere
/// changes nothing.
@MainActor
final class AccountDrag: ObservableObject {
    static let shared = AccountDrag()
    @Published private(set) var id: String?
    @Published private(set) var order: [String] = []
    private var timer: Timer?

    func begin(_ id: String, in order: [String]) -> NSItemProvider {
        self.id = id
        self.order = order
        // Let go where nothing takes it: the list is as it was.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons == 0 else { return }
                t.invalidate()
                // A moment for the drop to be performed first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation(.snappy(duration: 0.2)) { self?.end() } }
            }
        }
        return NSItemProvider(object: "account" as NSString)
    }

    func over(_ target: String) {
        guard let id, order.contains(target) else { return }
        let new = AccountOrder.moved(order, id, to: target)
        if new != order { withAnimation(.snappy(duration: 0.2)) { order = new } }
    }

    func drop(_ p: Provider) {
        if id != nil { AccountOrder.set(p, order) }
        end()
    }

    func end() {
        timer?.invalidate(); timer = nil
        if id != nil { id = nil; order = [] }
    }
}

/// A row takes another account dragged over it (the two change places at once), and chats dropped on it.
struct AccountDrop: DropDelegate {
    let account: Account
    var takesChats = true
    @Binding var targeted: Bool
    let chats: ([UUID]) -> Void

    private var drag: AccountDrag { .shared }

    func validateDrop(info: DropInfo) -> Bool { drag.id != nil ? drag.order.contains(account.id) : takesChats && info.hasItemsConforming(to: [.text]) }
    func dropEntered(info: DropInfo) { if drag.id != nil { drag.over(account.id) } else { targeted = true } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        if drag.id != nil { drag.drop(account.provider); return true }
        for item in info.itemProviders(for: [.text]) {
            _ = item.loadObject(ofClass: NSString.self) { text, _ in
                guard let id = (text as? String).flatMap(UUID.init(uuidString:)) else { return }
                Task { @MainActor in chats([id]) }
            }
        }
        return true
    }
}

// MARK: - What is left, in a row

/// Whether the numbers say what is left or what is used. One choice for the page and the settings.
enum LimitNumber {
    static let key = "limitsShowUsed"
    static func percent(_ left: Double, used: Bool) -> Int {
        // Never "0 %" of something that still works, nor "100 %" of something begun.
        let whole = left >= 99.5 ? 100 : left < Router.none ? 0 : min(99, max(1, Int(left.rounded())))
        return used ? 100 - whole : whole
    }
}

/// How a limit stands, which is its color: untouched, some left, nearly gone, gone.
enum LimitTone: Equatable {
    case whole, fine, low, out

    init(_ left: Double, out: Bool = false) { self = out || left < Router.none ? .out : left >= 99.5 ? .whole : left < 20 ? .low : .fine }

    var color: Color {
        switch self {
        case .whole, .fine: return Theme.done
        case .low: return Theme.needsYou
        case .out: return Theme.failed
        }
    }
}

/// One limit in a row: a bar, the number and when it resets. Used up it is a thin red line and the time it is back, untouched a tick.
struct LimitCell: View {
    let window: LimitWindow?
    /// It can't run for this limit, also with a percent left (the reserve).
    var out: Bool
    /// The other limit is what stops it: this one is as it is, only fainter.
    var faint: Bool
    var bar: CGFloat
    var size: CGFloat
    /// Which limit it is, where no heading says so.
    var name: String?
    let now: Date
    @AppStorage(LimitNumber.key) private var used = false

    init(_ o: Outlook, _ l: StripLimit, now: Date, bar: CGFloat = 56, size: CGFloat = 12, named: Bool = false) {
        let stop = Self.stops(o, now: now)
        var w = CLIRoom.window(o, l, now: now)
        // Told by the CLI while the last reading still shows room: its word counts.
        if stop == l, let t = o.snapshot?.limitedUntil, t > now { w?.resetsAt = t }
        window = w
        out = stop == l || o.state == .limited && w.map { Router.spent($0) } == true
        faint = stop != nil && !out
        (self.now, self.bar, self.size) = (now, bar, size)
        name = named ? (l == .five ? "5h" : "Week") : nil
    }

    /// The limit an account that is out waits for: its week when that is used up or resets when the CLI said it is back.
    static func stops(_ o: Outlook, now: Date) -> StripLimit? {
        guard o.state == .limited else { return nil }
        let week = CLIRoom.window(o, .week, now: now), five = CLIRoom.window(o, .five, now: now)
        if let week, Router.spent(week) { return .week }
        if let five, Router.spent(five) { return .five }
        guard let t = o.snapshot?.limitedUntil, t > now else { return five != nil ? .five : .week }
        return five == nil || t.timeIntervalSince(now) > 5.5 * 3600 || week?.resetsAt.map({ abs($0.timeIntervalSince(t)) < 300 }) == true ? .week : .five
    }

    var body: some View {
        HStack(spacing: size < 12 ? 6 : 8) {
            if let w = window {
                if let name { Text(name).font(.system(size: size - 1)).foregroundStyle(Theme.text3).fixedSize().frame(width: 32, alignment: .leading) }
                let tone = LimitTone(w.left, out: out)
                line(w, tone).frame(width: bar, height: 5)
                Text("\(LimitNumber.percent(tone == .out ? 0 : w.left, used: used))%")
                    .foregroundStyle(tone == .fine ? Theme.text1 : tone.color)
                    .frame(width: size * 3.1, alignment: .trailing)
                if tone == .whole {
                    Image(systemName: "checkmark").font(.system(size: size - 3, weight: .semibold)).foregroundStyle(tone.color).accessibilityHidden(true)
                } else if let r = w.resetsAt {
                    Text(StripWords.until(r, now)).foregroundStyle(Theme.text3)
                }
            }
        }
        .font(.system(size: size).monospacedDigit()).lineLimit(1)
        .opacity(faint ? 0.55 : 1)
        .help(words)
        .accessibilityElement(children: .ignore).accessibilityLabel(words)
    }

    private func line(_ w: LimitWindow, _ tone: LimitTone) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                if tone == .out {
                    Capsule().fill(tone.color).frame(height: 1.5)
                } else {
                    Capsule().fill(Theme.text1.opacity(0.1))
                    Capsule().fill(tone.color).frame(width: max(4, g.size.width * min(1, (used ? w.used : w.left) / 100)))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var words: String {
        guard let w = window else { return "" }
        let name = w.isShort ? "5 hours" : "Week"
        let back = w.resetsAt.map { ", resets \(Dates.clock($0))" } ?? ""
        return out || w.left < Router.none ? "\(name): nothing left\(back)" : "\(name): \(LimitNumber.percent(w.left, used: false))% left, \(LimitNumber.percent(w.left, used: true))% used\(back)"
    }
}

/// Auto, or your order: what stands beside a CLI's name in the Accounts page.
struct AutoOrderButton: View {
    let provider: Provider
    /// Given by the page: read here, the button stayed as it was when a drag changed the order.
    let auto: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(auto ? "What expires first goes first" : "Your order").font(.caption).foregroundStyle(Theme.text3).fixedSize()
            Button { AccountOrder.set(provider, auto ? AccountOrder.current(provider) : nil) } label: {
                HStack(spacing: 5) {
                    Image(systemName: auto ? "checkmark" : "arrow.up.arrow.down").font(.system(size: 9.5, weight: .semibold))
                    Text("Auto").font(.caption.weight(.medium))
                }
                .foregroundStyle(auto ? Theme.text1 : Theme.text2)
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule().fill(Theme.text1.opacity(auto ? 0.12 : hovering ? 0.08 : 0)))
                .overlay(Capsule().strokeBorder(Theme.text1.opacity(auto ? 0 : 0.18)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(auto ? "An account whose week ends within a day goes first, then the one with the most left for the time until its reset. Drag a row to make the order yours."
                  : "Accounts are used from the top down. Click to have the app make the order again.")
            .accessibilityLabel("Automatic order").accessibilityValue(auto ? "On" : "Off, your own order")
        }
    }
}

/// Whether the numbers say what is left or what is used.
struct LeftOrUsed: View {
    @AppStorage(LimitNumber.key) private var used = false

    var body: some View {
        HStack(spacing: 0) { side("Left", false); side("Used", true) }
            .padding(2)
            .background(Capsule().fill(Theme.text1.opacity(0.06)))
            .help("Show how much of each limit is left, or how much is used")
    }

    private func side(_ name: String, _ on: Bool) -> some View {
        Button { used = on } label: {
            Text(name).font(.caption.weight(.medium)).foregroundStyle(used == on ? Theme.text1 : Theme.text3)
                .padding(.horizontal, 9).frame(height: 20)
                .background(Capsule().fill(Theme.text1.opacity(used == on ? 0.12 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(used == on ? .isSelected : [])
    }
}
