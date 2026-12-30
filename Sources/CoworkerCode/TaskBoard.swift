import SwiftUI
import AppKit

// What the Tasks tab and the panel's home make of a project's Linear issues: the groups they stand in, the chat that
// works on each, and a task's first lines. The reading and writing is LinearHub's (LinearTasks.swift).

/// A task with its sub-tasks, as a list draws it.
struct TaskNode: Equatable, Identifiable {
    var issue: LinearIssue
    var kids: [LinearIssue] = []
    var id: String { issue.id }
}

/// Tasks under one heading. `folded` ones (Later) are one line until they are opened.
struct TaskGroup: Equatable, Identifiable {
    var title: String
    var tasks: [TaskNode]
    var folded = false
    var id: String { title }

    /// The panel's home shows what is under way and what is next: at most `most` tasks between the two.
    static func soon(_ groups: [TaskGroup], most: Int = 4) -> [TaskGroup] {
        var left = most, out: [TaskGroup] = []
        for g in groups where !g.folded && left > 0 {
            out.append(TaskGroup(title: g.title, tasks: Array(g.tasks.prefix(left))))
            left -= min(left, g.tasks.count)
        }
        return out
    }

    /// How many tasks there are in all, sub-tasks not counted (they are inside theirs).
    static func count(_ groups: [TaskGroup]) -> Int { groups.reduce(0) { $0 + $1.tasks.count } }
}

/// Which chat works on which task. A chat started on one says so in its first message ("Work on Linear issue HAR-41"),
/// and in its title until it gets a short name: that is where it is remembered, across launches, with nothing beside it
/// to go out of step.
@MainActor
enum TaskChats {
    static let ask = "Work on Linear issue "
    /// Each chat's task ("" for none), read once: a chat's first message doesn't change.
    private static var read: [UUID: String] = [:]

    /// The issue a first message or a title names: "Work on Linear issue HAR-41: …", "HAR-41: …".
    nonisolated static func issue(in text: String) -> String? {
        let t = text.hasPrefix(ask) ? text.dropFirst(ask.count) : Substring(text.prefix(40))
        guard let colon = t.firstIndex(of: ":") else { return nil }
        let id = t[..<colon], parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let first = parts[0].first, first.isLetter, first.isUppercase, parts[0].allSatisfy({ $0.isLetter || $0.isNumber }),
              !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber) else { return nil }
        return String(id)
    }

    static func issue(of s: AgentSession) -> String? {
        if let known = read[s.id] { return known.isEmpty ? nil : known }
        let id = issue(in: s.title) ?? issue(in: s.outline.firstOwnAsk)
        if id != nil || s.rowCount > 0 { read[s.id] = id ?? "" }
        return id
    }

    /// The chat of each task that has one: the one working now, else the newest.
    static func byIssue(_ sessions: [AgentSession]) -> [String: AgentSession] {
        var out: [String: AgentSession] = [:]
        for s in sessions where !s.side && s.archivedAt == nil {
            guard let id = issue(of: s) else { continue }
            if let have = out[id] {
                let a = Working.isWorking(s), b = Working.isWorking(have)
                guard a != b ? a : s.created > have.created else { continue }
            }
            out[id] = s
        }
        return out
    }
}

enum TaskText {
    /// The first lines of an issue's text in plain words: no pictures, headings' or lists' marks, or links' addresses.
    static func opening(_ md: String, lines most: Int = 5, letters: Int = 420) -> String {
        var out: [String] = [], left = letters, more = false
        for raw in md.components(separatedBy: "\n") {
            var l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("![") || l.hasPrefix("<") || l.hasPrefix("```") || l.allSatisfy({ "-*_=|: ".contains($0) }) { continue }
            l = l.replacingOccurrences(of: #"^(#{1,6}|>|[-*+]( \[[ xX]\])?)\s+"#, with: "", options: .regularExpression)
            l = TurnFold.plain(l)
            guard !l.isEmpty else { continue }
            if out.count == most || left <= 0 { more = true; break }
            if l.count > left { l = l.prefix(left).trimmingCharacters(in: .whitespaces); more = true }
            left -= l.count
            out.append(l)
            if more { break }
        }
        return out.joined(separator: "\n") + (more ? "…" : "")
    }
}

/// A task's own circle while a chat works on it: part of it goes round. Core Animation turns it in the render server, as
/// the marks in Working.swift, so it costs the window nothing. With Reduce Motion it stands still.
struct SpinRing: NSViewRepresentable {
    func makeNSView(context: Context) -> Ring { Ring() }
    func updateNSView(_ v: Ring, context: Context) {}

    final class Ring: NSView {
        private let arc = CAShapeLayer(), track = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for l in [track, arc] {
                l.fillColor = nil
                l.lineWidth = 1.5
                l.lineCap = .round
                layer?.addSublayer(l)
            }
            arc.strokeEnd = 0.3
        }
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); draw() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); draw() }
        /// A layer taken out of a window loses its animation.
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); draw() }

        private func draw() {
            guard window != nil, bounds.width > 0 else { return }
            let path = CGPath(ellipseIn: bounds.insetBy(dx: 0.75, dy: 0.75), transform: nil)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                track.strokeColor = NSColor(Theme.text3).withAlphaComponent(0.3).cgColor
                arc.strokeColor = NSColor(Theme.text2).cgColor
            }
            for l in [track, arc] { l.frame = bounds; l.path = path }
            guard arc.animation(forKey: "spin") == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0; spin.toValue = -2 * Double.pi
            spin.duration = 1.1; spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        }
    }
}
