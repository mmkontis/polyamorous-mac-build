import SwiftUI

/// Where a chat runs, in the line under its text box, beside its project (31 Dec 2026). It stood in a pill right over the text box, with a
/// button of its own that was pressed by mistake: one stray click, and the chat was off the cloud. Now a click only opens a small menu, here
/// and on the cloud of the chat's top line, and taking it to this Mac is a second one.
@MainActor
enum CloudPlace {
    typealias Place = CloudHandoff.Place

    /// Its word there. Nothing for a chat that simply runs on this Mac. `waits`: the cloud's hours of the day are used up.
    static func word(_ p: Place, waits: Bool = false) -> String? {
        switch p {
        case .mac: return nil
        case .readying: return "Moving to cloud"
        case .next: return waits ? "Cloud from " + CloudHandoff.opens() : "Cloud"
        // It said Cloud here too, while everything the chat did ran on this Mac.
        case .here: return waits ? "Cloud from " + CloudHandoff.opens() : "This Mac, then cloud"
        case .cloud: return "Cloud"
        case .back: return "Coming back"
        }
    }

    /// The menu's second row: what takes it to this Mac, and whether it can still be pressed.
    static func bring(_ p: Place) -> (title: String, on: Bool) {
        switch p {
        case .readying, .here: return ("Stay on this Mac", true)
        case .back: return ("Coming to this Mac…", false)
        case .mac, .next, .cloud: return ("Bring to this Mac", true)
        }
    }

    /// What there is to say about it beyond where it is: how far the copying is, or what is wrong there.
    static func news(_ p: Place, _ banner: String?) -> String? {
        guard p == .readying || p == .cloud || p == .back, let b = banner?.trimmed.nilIfEmpty, !b.hasPrefix("Working in the cloud"), b != CloudHandoff.preparing else { return nil }
        return b
    }
}

/// The word itself, one of those under the text box.
struct PlaceChip: View {
    @ObservedObject var session: AgentSession
    let place: CloudHandoff.Place
    let word: String
    /// No room for the word: only its sign.
    var words = true
    @State private var open = WindowShots.on("place")

    var body: some View {
        FootWord(symbol: CloudButton.symbol(place), mark: CloudMarks.sign(session, place), text: word, wide: words ? .infinity : nil, open: open, help: CloudButton.help(place), label: "Where it runs: " + word) { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .top) { PlaceRows(session: session) { open = false } }
            .rightClickMenu { CloudButton.menu(session) }
    }
}

/// Cloud, or this Mac; and which of the project's keys its chats have there.
struct PlaceRows: View {
    @ObservedObject var session: AgentSession
    let done: () -> Void

    var body: some View {
        let cloud = CloudHandoff.shared, place = cloud.place(session) ?? .mac, bring = CloudPlace.bring(place)
        VStack(spacing: 1) {
            FloatingMenuRow(title: place == .here ? "Cloud from next message" : "Cloud", symbol: "cloud", trailing: place == .back ? nil : "checkmark", action: done)
            FloatingMenuRow(title: bring.title, symbol: "laptopcomputer", disabled: !bring.on) {
                done()
                cloud.recall(session)
            }
            if let w = AppModel.shared.project(of: session), !w.isAssistant {
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6)
                FloatingMenuRow(title: "Cloud Keys", symbol: "key") { done(); CloudKeysDesk.open(w) }
            }
        }
        .padding(5).frame(width: 206)
    }
}

/// Over the text box, only while there is something to say about a chat's way there. Nothing in it can be pressed.
struct CloudNews: View {
    let place: CloudHandoff.Place
    let said: String
    var mark: PageWork? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let mark { LiveMark(page: mark, size: LiveMark.small).frame(height: 14) } else { Image(systemName: CloudButton.symbol(place)).font(.system(size: 11, weight: .medium)) }
            Text(said).font(.system(size: 12).monospacedDigit()).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(Theme.text2)
        .padding(.horizontal, 10).frame(minHeight: 26)
        .background(Capsule().fill(Theme.hover))
        .padding(.horizontal, 20).padding(.bottom, 6)
        .frame(maxWidth: 880, alignment: .leading)
    }
}
