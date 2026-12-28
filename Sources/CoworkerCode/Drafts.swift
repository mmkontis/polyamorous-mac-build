import Foundation

/// What was typed in each session's text box and not sent yet (text, quotes, attached pictures), kept on disk so
/// switching sessions, closing the app or a crash never loses it. Sending empties it. Drafts untouched for 30 days go.
@MainActor
final class DraftStore {
    static let shared = DraftStore()

    struct Draft: Codable, Equatable {
        var text: String
        var quotes: [String] = []
        var images: [String] = []
        var at = Date()
        var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && quotes.isEmpty && images.isEmpty }
    }

    private var drafts: [UUID: Draft] = [:]
    private var pending: DispatchWorkItem?
    var file: URL { Paths.support.appendingPathComponent("drafts.json") }

    init() {
        if let d = try? Data(contentsOf: file), let m = try? JSONDecoder.iso.decode([UUID: Draft].self, from: d) {
            let cutoff = Date().addingTimeInterval(-30 * 86400)
            drafts = m.filter { $0.value.at > cutoff && !$0.value.isEmpty }
        }
    }

    func get(_ id: UUID) -> Draft? { drafts[id] }

    func set(_ id: UUID, text: String, quotes: [String], images: [String]) {
        let d = Draft(text: text, quotes: quotes, images: images)
        if d.isEmpty {
            guard drafts[id] != nil else { return }
            drafts[id] = nil
        } else {
            if let old = drafts[id], old.text == d.text, old.quotes == d.quotes, old.images == d.images { return }
            drafts[id] = d
        }
        saveSoon()
    }

    /// Written here, one after the other: on the main thread a full disk held up your typing (26 Dec 2026).
    private static let disk = DispatchQueue(label: "co.humanlike.coworker-code.drafts", qos: .userInitiated)

    /// Typing writes at most every 0.6 seconds; quitting writes at once (`flush`).
    private func saveSoon() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    /// `wait`: until it is on the disk, for a quit.
    func flush(wait: Bool = false) {
        pending?.cancel()
        pending = nil
        let all = drafts, to = file
        Self.disk.async {
            guard let d = try? JSONEncoder.iso.encode(all) else { return }
            try? d.write(to: to, options: .atomic)
        }
        if wait { Self.disk.sync {} }
    }
}
