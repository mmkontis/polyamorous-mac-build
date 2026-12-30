import SwiftUI
import AppKit

// A new chat (docs/quiet/SPEC.md): nothing sent yet. In the middle of the page the question, the message box right under
// it, then up to three next steps as plain lines. The box is the one that stands at the chat's foot: ChatPage only puts
// it elsewhere, so what is typed in it, its pictures, its quotes and the cursor stay when the first message goes out and
// it glides down.

enum NewChat {
    /// The message box's width in the middle of the page; at the foot it is as wide as the chat.
    static let width: CGFloat = 680

    /// Nothing was sent in it. A side chat, a comparison's run and the Assistant's one thread keep their box at the foot.
    @MainActor static func inMiddle(_ s: AgentSession) -> Bool {
        s.rowCount == 0 && !s.side && s.kind != .fan && s.id != AppModel.shared.assistantThread?.id
    }

    struct Place: Equatable { var question, box, below: CGFloat }
    /// Between the three, on top of the room the box keeps around itself (4 over it, 6 under its line of words).
    static let overBox: CGFloat = 16, underBox: CGFloat = 4
    /// An empty box, two rows high, with the room over it.
    static let empty: CGFloat = 80

    /// The tops of the three, from the page's top. The box's top stays put while you type: it grows downward, and only
    /// moves up when what is under it would run off the page. An empty box has its middle a little over the page's, where
    /// the eye puts it.
    static func place(page: CGFloat, question: CGFloat, box: CGFloat, below: CGFloat, head: CGFloat = 44) -> Place {
        var top = (page * 0.43 - empty / 2).rounded()
        top = min(top, page - 16 - box - (below > 0 ? underBox + below : 0))
        top = max(top, head + question + overBox)
        return Place(question: top - overBox - question, box: top, below: top + box + underBox)
    }
}

/// A chat's page: the transcript, then the limit's line and the message box at its foot. In a new chat the box stands in
/// the middle instead, between the question and the next steps.
struct ChatPage: Layout {
    enum Part { case rows, banner, box, question, steps }
    struct Key: LayoutValueKey { static let defaultValue = Part.rows }
    let middle: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 640, height: 480))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        func part(_ p: Part) -> LayoutSubview? { subviews.first { $0[Key.self] == p } }
        func put(_ v: LayoutSubview?, _ y: CGFloat, width: CGFloat) {
            v?.place(at: CGPoint(x: b.midX, y: b.minY + y), anchor: .top, proposal: ProposedViewSize(width: width, height: nil))
        }
        let full = ProposedViewSize(width: b.width, height: nil), narrow = min(b.width, NewChat.width + 40)
        let box = part(.box)?.sizeThatFits(full).height ?? 0, banner = part(.banner)?.sizeThatFits(full).height ?? 0
        // The transcript is as tall as it will be with the box at the foot, so it doesn't move when the box does.
        part(.rows)?.place(at: b.origin, proposal: ProposedViewSize(width: b.width, height: max(0, b.height - box - banner)))
        let under = ProposedViewSize(width: narrow, height: nil)
        let question = part(.question)?.sizeThatFits(under).height ?? 0, steps = part(.steps)?.sizeThatFits(under).height ?? 0
        let at = NewChat.place(page: b.height, question: question, box: box, below: banner + steps)
        put(part(.question), at.question, width: narrow)
        put(part(.steps), at.below + banner, width: narrow)
        put(part(.banner), middle ? at.below : b.height - box - banner, width: middle ? narrow : b.width)
        put(part(.box), middle ? at.box : b.height - box, width: b.width)
    }
}

/// The next steps for this folder (SuggestionStore), as plain lines: a click puts one in the message box, and its reason
/// is in the tooltip. When no account can run, that is what the line says.
struct NextStepLines: View {
    @ObservedObject var session: AgentSession
    @ObservedObject private var store = SuggestionStore.shared
    @ObservedObject private var room = AccountRoom.shared

    var body: some View {
        let cwd = session.cwd
        VStack(alignment: .leading, spacing: 0) {
            if let words = room.shown.missing(session.provider) {
                NextStepLine(title: words, tint: Theme.needsYou, help: "Open Accounts") { AppModel.shared.selection = .accounts }
            } else {
                ForEach(store.items(for: cwd).prefix(3), id: \.self) { s in
                    NextStepLine(title: s.title, help: s.detail.trimmed.isEmpty ? s.prompt : s.detail + "\n\n" + s.prompt) { ComposerBus.shared.insert(s.prompt, into: session.id) }
                }
            }
        }
        // Under the first letter of what you type.
        .padding(.leading, 35).padding(.trailing, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu { Button("Write New Steps") { refresh(true) }.disabled(store.loading.contains(cwd)) }
        .onAppear { refresh() }
        .onChange(of: cwd) { _, _ in refresh() }
    }

    private func refresh(_ force: Bool = false) {
        store.refreshIfNeeded(cwd: session.cwd, sessions: AppModel.shared.sessions.sessions, force: force)
    }
}

struct NextStepLine: View {
    let title: String
    var tint: Color? = nil
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let tint { Circle().fill(tint).frame(width: 7, height: 7) }
                Text(title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
            }
            .foregroundStyle(hovering || tint != nil ? Theme.text1 : Theme.text2)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
