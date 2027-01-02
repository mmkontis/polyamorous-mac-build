import SwiftUI

// The message box, the same one at a chat's foot, in the middle of a new chat and in a side chat: one calm row, + at its
// left, what you type after it, one main button at its end. Pictures, quotes and queued messages stand over the words
// only when there are any. Everything about the chat (its folder, its model, how far it goes) is under it (UnderLine).

enum BoxLook {
    static let corner: CGFloat = 14
    /// One row, the least a box is high.
    static let row: CGFloat = 44
    static let button: CGFloat = 28
    /// Half a step off the page, whatever the page's own color is.
    static let fill = Theme.adaptive(light: NSColor(white: 0, alpha: 0.032), dark: NSColor(white: 1, alpha: 0.055))
}

/// +, the words and the end buttons. In one row the words stand between the other two, which keep to the foot as they
/// grow. `tall` (a new chat): the words have a row to themselves. One layout for both, so the text box stays the same
/// one, cursor and all, when a new chat's first message goes out.
struct BoxRow: Layout {
    var tall = false
    static let gap: CGFloat = 4

    private func parts(_ width: CGFloat, _ v: Subviews) -> (text: CGFloat, plus: CGSize, end: CGSize) {
        let plus = v[0].sizeThatFits(.unspecified), end = v[2].sizeThatFits(.unspecified)
        return (max(0, tall ? width - 4 : width - plus.width - end.width - Self.gap * 2), plus, end)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews v: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 480, height: 0)).width
        let p = parts(width, v), text = v[1].sizeThatFits(ProposedViewSize(width: p.text, height: nil)).height, ends = max(p.plus.height, p.end.height)
        return CGSize(width: width, height: tall ? text + Self.gap + ends : max(text, ends))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews v: Subviews, cache: inout ()) {
        let p = parts(b.width, v)
        v[0].place(at: CGPoint(x: b.minX, y: b.maxY), anchor: .bottomLeading, proposal: ProposedViewSize(p.plus))
        v[1].place(at: CGPoint(x: tall ? b.minX + 2 : b.minX + p.plus.width + Self.gap, y: b.minY), proposal: ProposedViewSize(width: p.text, height: nil))
        v[2].place(at: CGPoint(x: b.maxX, y: b.maxY), anchor: .bottomTrailing, proposal: ProposedViewSize(p.end))
    }
}

/// Which Shift is held. macOS says it in the event's low bits (NX_DEVICELSHIFTKEYMASK and NX_DEVICERSHIFTKEYMASK), and SwiftUI passes on
/// only that one is. With both, or none told (a remote screen, a program that types), it counts as the left one: a line break takes nothing away.
enum ShiftSide {
    static let left: UInt = 0x2, right: UInt = 0x4
    static func rightAlone(_ flags: NSEvent.ModifierFlags) -> Bool { flags.rawValue & (left | right) == right }
    @MainActor static var rightAlone: Bool { NSApp.currentEvent.map { $0.type == .keyDown && rightAlone($0.modifierFlags) } ?? false }
}

/// `over`: what stands over the words (each part shows itself only when it has something). `beside`: before the end buttons.
struct MessageBox<Over: View, Beside: View>: View {
    @Binding var text: String
    let hint: String
    var most: CGFloat = 200
    var tall = false
    /// The chat it writes in: not on its own list of chats (ChatTags.swift).
    var chat: UUID? = nil
    @ObservedObject var tray: ImageTray
    var focused: FocusState<Bool>.Binding
    let busy: Bool
    let canSend: Bool
    var sendHelp = "Send (Return). New line: Shift-Return"
    /// Right Shift-Return starts a sub-chat in the background. Option-Return opens a side chat in the panel.
    /// With no draft or no matching action the editor keeps its usual line break.
    var aside: (() -> Void)?
    var onSide: (() -> Void)?
    /// `queue`: ⌘Return.
    let send: (_ queue: Bool) -> Void
    let stop: () -> Void
    @ViewBuilder var over: Over
    @ViewBuilder var beside: Beside
    @State private var dropping = false
    @StateObject private var pick = ChatPick()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            over
            BoxRow(tall: tall) {
                AttachButton(tray: tray)
                words
                HStack(spacing: 4) { beside; buttons }
            }
        }
        .padding((BoxLook.row - BoxLook.button) / 2)
        // A click anywhere on the box puts the cursor in it.
        .background(shape.fill(BoxLook.fill).contentShape(shape).onTapGesture { focused.wrappedValue = true })
        .background(TrayAnchor(tray: tray))
        .overlay(shape.strokeBorder(Theme.ink.opacity(dropping ? 0.7 : focused.wrappedValue ? 0.17 : 0.1), lineWidth: dropping ? 2 : 1).allowsHitTesting(false))
        .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { tray.drop($0) }
        // While something is in it, ⌘Return and Esc are this box's, not a waiting question's (ComposerBus.typing).
        .onAppear { ComposerBus.shared.wrote(filled, in: tray) }
        .onChange(of: filled) { _, on in ComposerBus.shared.wrote(on, in: tray) }
        .onDisappear { ComposerBus.shared.wrote(false, in: tray); pick.close() }
        // @ and a chat's name: the list of chats. After this change, when the cursor stands where it left it.
        .onChange(of: text) { was, now in
            if now.isEmpty { pick.fresh() }
            guard pick.open || now.contains("@") else { return }
            let typed = abs(now.utf16.count - was.utf16.count) == 1
            DispatchQueue.main.async { pick.look(in: tray, chat: chat, typed: typed) }
        }
        .onChange(of: focused.wrappedValue) { _, on in if !on { pick.close() } }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { _ in
            if pick.open { DispatchQueue.main.async { pick.moved() } }
        }
    }

    private var filled: Bool { canSend || !text.isEmpty }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: BoxLook.corner, style: .continuous) }

    private var words: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(hint).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.tail).padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
            }
            GrowingEditor(text: $text, most: most, least: 16)
                .focused(focused)
                .accessibilityLabel("Message").accessibilityHint(hint)
                .onKeyPress(keys: [.upArrow, .downArrow, .tab, .escape], phases: [.down, .repeat]) { press in
                    guard pick.takesKeys, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
                    switch press.key {
                    case .upArrow: pick.step(-1)
                    case .downArrow: pick.step(1)
                    case .tab: DispatchQueue.main.async { pick.take() }
                    default: pick.leave()
                    }
                    return .handled
                }
                .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")], phases: .down) { press in
                    // The Return that takes a letter still being put together (Japanese) is no Send.
                    if BoxCursor.box(tray)?.hasMarkedText() == true { return .ignored }
                    if press.modifiers.contains(.option) {
                        guard press.modifiers.isDisjoint(with: [.command, .control, .shift]), let onSide, canSend else { return .ignored }
                        DispatchQueue.main.async(execute: onSide)
                        return .handled
                    }
                    // Keypad Enter also works with Option. Leave its other uses to the editor.
                    guard press.key == .return else { return .ignored }
                    if pick.takesReturn, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) {
                        DispatchQueue.main.async { pick.take() }
                        return .handled
                    }
                    if press.modifiers.contains(.shift) {
                        // The left one breaks the line, the right one starts a sub-chat (Minas, 26 Dec 2026).
                        guard ShiftSide.rightAlone, let aside, canSend else { return .ignored }
                        DispatchQueue.main.async(execute: aside)
                        return .handled
                    }
                    // ⌘Return while it works: queued for after this turn (Queue.swift). Return: it reads it now.
                    let queue = press.modifiers.contains(.command)
                    // SwiftUI can dispatch this key inside a view update. Submit after it unwinds.
                    DispatchQueue.main.async { send(queue) }
                    return .handled
                }
        }
        // One line of it stands in the middle of the buttons' row.
        .padding(.vertical, (BoxLook.button - 16) / 2)
    }

    /// One main button, in ink: Stop while it works and nothing is typed, else Send. With something typed while it works,
    /// Stop stays beside it.
    @ViewBuilder private var buttons: some View {
        if busy {
            BoxButton(symbol: "stop.fill", size: 10, main: !canSend, help: "Stop this turn", label: "Stop", action: stop)
        }
        if canSend || !busy {
            BoxButton(symbol: "arrow.up", size: 12, main: canSend, help: sendHelp, label: "Send") { send(false) }.disabled(!canSend)
        }
    }
}

/// A round button at the box's end; the main one in ink.
private struct BoxButton: View {
    let symbol: String
    let size: CGFloat
    let main: Bool
    let help: String
    let label: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .bold))
                .foregroundStyle(main ? Theme.onInk : enabled ? Theme.text1 : Theme.text3)
                .frame(width: 26, height: 26).background(Circle().fill(main ? Theme.ink : Theme.soft))
                .frame(width: BoxLook.button, height: BoxLook.button).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(label)
    }
}
