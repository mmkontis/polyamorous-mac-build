import SwiftUI

// What you choose between, as pills. A reply that needs your choice came as one paragraph with every way, its time and its catch in it
// (28 Dec 2026). Now the agent ends with "**Needs you:** a short question?" and each way on a line of its own: its name in bold, then what
// decides. The names are pills that send themselves, each on its line, with the rest beside it. It is plain markdown, so a chat that
// is still being written, an older answer and a terminal show the same as a list.

extension AgentPrompts {
    static let ways = """
    When you can't go on until the user chooses, never write the ways out in a paragraph. End the reply with one short question \
    after **Needs you:**, then each way on a line of its own as a list item: its name in bold, then what decides (time, cost, \
    what is lost), only what you know. For example:
    **Needs you:** Who prints the flyers?
    - **Shop nearby:** 2 days, 90 euros, with a sample first
    - **Online:** 6 days, 40 euros, no sample
    - **Not yet:** the old ones last until March
    Two to four ways, the one you recommend first. A name is 1 to 4 words and reads as the user's answer; at most 12 words after it. \
    \(AppInfo.name) shows each name as a pill that sends it. Ask one thing at a time. A warning or a fact that is not part of the \
    choice stands above it, on a line of its own. This also holds under an output style or report format.
    """
}

struct Way: Equatable, Identifiable {
    var name: String
    var about: String
    var id: String { name }
}

enum Ways {
    struct Split: Equatable {
        /// The reply up to the question, the ways, the list as it was written, and what comes after it.
        var before: String
        var ways: [Way]
        var list: String
        var after: String
    }

    private static let ask = try! NSRegularExpression(pattern: #"^\s*(?:(?:#+|[-*•>]|\d+[.)])\s+)*\**needs you\s*(?::|\**\s*:|\**\s*$)"#, options: [.caseInsensitive])
    private static let item = try! NSRegularExpression(pattern: #"^ {0,3}(?:[-*•]|\d+[.)])\s+\*\*(.+?)\*\*(.*)$"#)
    private static let anyItem = try! NSRegularExpression(pattern: #"^\s*(?:[-*•]|\d+[.)])\s+\S"#)
    private static func fits(_ r: NSRegularExpression, _ l: String) -> NSTextCheckingResult? { r.firstMatch(in: l, range: NSRange(location: 0, length: (l as NSString).length)) }

    /// The choice at the end of a reply: the last "Needs you" with a question, and two to five ways right under it, each with its name in
    /// bold. Anything else stays the text it is: a list of things to do, one without names, a question about something further up.
    static func split(_ text: String) -> Split? {
        guard text.range(of: "needs you", options: [.caseInsensitive, .backwards]) != nil else { return nil }
        let lines = text.components(separatedBy: "\n")
        guard let from = lines.lastIndex(where: { fits(ask, $0) != nil }),
              lines[..<from].filter({ $0.trimmed.hasPrefix("```") }).count % 2 == 0,
              let first = lines[(from + 1)...].firstIndex(where: { fits(anyItem, $0) != nil }) else { return nil }
        // The question is the last words before the list.
        let question = lines[from..<first].last { !$0.trimmed.isEmpty }?.trimmingCharacters(in: CharacterSet(charactersIn: "*_ \t:")) ?? ""
        guard question.hasSuffix("?") || question.hasSuffix(";") || question.hasSuffix("\u{37E}") else { return nil }
        var ways: [Way] = [], end = first
        while end < lines.count {
            let l = lines[end]
            if l.trimmed.isEmpty {
                // A list with air between its lines goes on; else it ends here.
                guard let next = lines[end...].firstIndex(where: { !$0.trimmed.isEmpty }), fits(anyItem, lines[next]) != nil else { break }
                end = next
                continue
            }
            if let m = fits(item, l) {
                let ns = l as NSString, name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: CharacterSet(charactersIn: ":. "))
                guard !name.isEmpty, name.count <= 40, !ways.contains(where: { $0.name == name }) else { return nil }
                ways.append(Way(name: name, about: tidy(ns.substring(with: m.range(at: 2)))))
            } else if l.first?.isWhitespace == true, fits(anyItem, l) == nil, !ways.isEmpty {
                ways[ways.count - 1].about = (ways[ways.count - 1].about + " " + l.trimmed).trimmed
            } else if fits(anyItem, l) != nil {
                return nil
            } else { break }
            end += 1
        }
        guard (2...5).contains(ways.count) else { return nil }
        func join(_ l: ArraySlice<String>) -> String { l.joined(separator: "\n").trimmingCharacters(in: .newlines) }
        return Split(before: join(lines[..<first]), ways: ways, list: join(lines[first..<end]), after: join(lines[end...]))
    }

    /// The words after a name, without what ties them to it.
    private static func tidy(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).replacingOccurrences(of: #"^[:,·\-\u2013\u2014]+\s*"#, with: "", options: .regularExpression)
    }
}

/// The ways, each on its line: the pill that sends its name, and what decides beside it. The first one, which the agent recommends, is filled.
struct WayRows: View {
    var ways: [Way]
    var pick: (String) -> Void
    /// A second click while the first is on its way sends nothing.
    @State private var picked = false

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(ways) { w in
                GridRow {
                    WayPill(name: w.name, about: w.about, main: w == ways.first) {
                        guard !picked else { return }
                        picked = true
                        pick(w.name)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { picked = false }
                    }
                    Text(Self.words(w.about)).font(.system(size: 13)).foregroundStyle(Theme.text2)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 3)
    }

    /// Its bold, code and links.
    static func words(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: ChatTags.plain(s), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct WayPill: View {
    var name: String
    var about: String
    var main = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(main ? Theme.onInk : Theme.text1)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(main ? Theme.ink : Theme.soft)).background(Capsule().fill(!main && hovering ? Theme.hover : .clear))
                .opacity(main && hovering ? 0.88 : 1)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Answer “\(name)”")
        .accessibilityLabel(name).accessibilityHint(about)
    }
}
