import Foundation

/// What a sidebar row shows because of the page that is open: it is the open page, or the open chat sits under it, or
/// its sub-sessions are folded away. Each row listens to its own mark. Before, every row listened to the whole app, so
/// opening a chat drew the entire list again (half of the time a switch took, 23 Dec 2026).
@MainActor
final class RowMark: ObservableObject {
    /// This row is the open page.
    fileprivate(set) var on = false
}

/// Published itself when the rows of the list change with it: a fold, or the open chat showing under a folded one.
@MainActor
final class RowMarks: ObservableObject {
    static let shared = RowMarks()

    private var marks: [SidebarItem: RowMark] = [:]
    private var open: SidebarItem?
    /// The open chat and the chats above it.
    private var path: Set<UUID> = []

    func mark(_ item: SidebarItem) -> RowMark {
        if let m = marks[item] { return m }
        let m = RowMark()
        m.on = item == open
        marks[item] = m
        return m
    }

    /// The open chat is this one, or one under it.
    func isOnPath(_ id: UUID) -> Bool { path.contains(id) }

    /// Another page is open: the rows of the old one and the new one, and of the chats above both, draw again.
    func select(_ item: SidebarItem?, in store: SessionStore) {
        guard item != open else { return }
        let was = open, before = path
        open = item
        path = []
        // Opened, it is read: with Unread First the list has another order.
        if SidebarSort.current == .unread { SidebarOrder.shared.noteActivity() }
        if case .session(let id)? = item { DoneToasts.shared.seen(id) }
        if case .session(let id)? = item {
            var cur = store.session(id)
            while let c = cur, path.insert(c.id).inserted { cur = store.session(c.parentId) }
        }
        for i in [was, item] { if let i, let m = marks[i] { m.objectWillChange.send(); m.on = i == open } }
        for id in before.union(path) { marks[.session(id)]?.objectWillChange.send() }
        // A chat under a folded one shows while it is open: the list has a row more, or one less.
        // So does the open one while Recent is hidden.
        if !ColumnFold.shared.recentHidden.isEmpty || before.symmetricDifference(path).contains(where: { store.session($0)?.parentId.map(folds) == true }) { objectWillChange.send() }
    }

    /// Something else a row works out for itself changed (it was read): it and the chats above it draw again.
    func touch(_ id: UUID, in store: SessionStore) {
        var cur = store.session(id), hops = 0
        while let c = cur, hops < 64 { marks[.session(c.id)]?.objectWillChange.send(); cur = store.session(c.parentId); hops += 1 }
    }

    /// Whether a chat folds its sub-sessions away (AppModel.isFolded, handed in: this runs while the app is made).
    var folds: (UUID) -> Bool = { _ in false }

    /// Sub-sessions were folded or shown.
    func foldsChanged() { objectWillChange.send() }

    /// Marks of chats that are gone.
    func prune(_ store: SessionStore) {
        marks = marks.filter { k, _ in if case .session(let id) = k { return store.session(id) != nil }; return true }
    }
}
