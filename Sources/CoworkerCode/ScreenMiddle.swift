import SwiftUI
import AppKit

// The live screen of a chat (ScreenCard.swift) as a large card in the middle of the window, with the window dimmed behind it. It goes on
// live there, also when the chat's own line is scrolled away. A click beside it, its × or Esc puts it away.

@MainActor
final class ScreenMiddle: ObservableObject {
    static let shared = ScreenMiddle()
    struct Shown: Equatable {
        var chat: UUID
        /// A chat's own window it stands in (ChatWindow.swift), nil for the main one.
        var window: UUID?
        /// What it was at when it was opened.
        var seen: ScreenSeen
    }
    @Published private(set) var now: Shown?

    func show(_ chat: UUID, _ seen: ScreenSeen, window: UUID? = nil) {
        withAnimation(LayerAnimView.still ? nil : .snappy(duration: 0.2)) { now = Shown(chat: chat, window: window, seen: seen) }
    }

    func close() {
        guard let was = now else { return }
        withAnimation(LayerAnimView.still ? nil : .snappy(duration: 0.16)) { now = nil }
        ScreenWatch.of(was.chat).left()
    }

    /// Another chat or page in the main window: what stood over the one before goes with it.
    func leaveMain() { if now?.window == nil { close() } }

    func isOf(_ chat: UUID) -> Bool { now?.chat == chat }

    /// It stands over this window.
    func covers(_ w: NSWindow?) -> Bool {
        guard let now, let w else { return false }
        if let own = now.window { return ChatWindows.shared.chat(of: w) == own }
        return CloseKey.isMain(w)
    }

    /// A good part of the window and never all of it, in the shape of the page; its bar always has room for an address.
    static func size(in room: CGSize, shape: CGFloat) -> CGSize {
        let s = max(0.2, shape), wide = max(280, min(room.width * 0.86, room.width - 48)), tall = max(160, min(room.height * 0.86, room.height - 72) - ScreenFrame.bar)
        let page = min(wide, tall / s), width = max(min(360, wide), page)
        return CGSize(width: width.rounded(), height: min(tall, page * s).rounded() + ScreenFrame.bar)
    }
}

/// Over a whole window: the card when it stands in this one.
struct ScreenMiddleHost: View {
    var window: UUID?
    @ObservedObject private var middle = ScreenMiddle.shared

    var body: some View {
        if let n = middle.now, n.window == window { ScreenMiddleCard(shown: n).id(n.chat).transition(.opacity) }
    }
}

private struct ScreenMiddleCard: View {
    let shown: ScreenMiddle.Shown
    @ObservedObject private var watch: ScreenWatch
    @State private var seen: ScreenSeen
    @Environment(\.colorScheme) private var scheme

    init(shown: ScreenMiddle.Shown) {
        self.shown = shown
        _watch = ObservedObject(wrappedValue: .of(shown.chat))
        _seen = State(initialValue: shown.seen)
    }

    var body: some View {
        GeometryReader { g in
            let size = ScreenMiddle.size(in: g.size, shape: ScreenFrame.shape(seen, watch))
            ZStack {
                Color.black.opacity(scheme == .dark ? 0.55 : 0.3).contentShape(Rectangle())
                    .onTapGesture { ScreenMiddle.shared.close() }
                    .accessibilityHidden(true)
                ScreenFrame(seen: seen, watch: watch, size: size, middle: true)
                    // A click on it, also one that just misses its ×, is none beside it.
                    .contentShape(Rectangle()).onTapGesture {}
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
                    .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .ignoresSafeArea()
        .task {
            while !Task.isCancelled {
                // At another page by now, or done: then the last one stays.
                let at = AppModel.shared.sessions.session(shown.chat).flatMap { ScreenAtWork.of($0) }
                if let at, at != seen { seen = at }
                let took = at == nil ? 0 : await watch.look(seen, pixels: 2400)
                try? await Task.sleep(for: .seconds(max(1, took * 5)))
            }
        }
    }
}
