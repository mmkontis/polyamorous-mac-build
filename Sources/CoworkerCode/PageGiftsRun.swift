import Foundation

/// Developer check (--page-gifts DIR [HOW MANY]): which pages the app would put into the chats saved in DIR, the newest first, and which pictures it leaves out. Only reads.
enum PageGiftsRun {
    private struct Kept: Decodable { var items: [TItem]; var cwd: String?; var title: String? }

    static func run(_ dir: String, _ most: Int) {
        let fm = FileManager.default
        func when(_ p: String) -> Date { ((try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date) ?? .distantPast }
        let files = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".json") }.map { dir + "/" + $0 }.map { ($0, when($0)) }.sorted { $0.1 > $1.1 }.prefix(most)
        var read = 0, gifts = 0, lines = 0, tagged = 0, gone = 0, stays = 0, slowest = 0.0, first = 0.0, firsts = 0.0, pics = 0.0
        for (f, _) in files {
            autoreleasepool {
                guard let d = fm.contents(atPath: f), let k = try? JSONDecoder.iso.decode(Kept.self, from: d), !k.items.isEmpty else { return }
                read += 1
                let cwd = k.cwd ?? "/"
                let rows = TranscriptWindow.rows(k.items), book = PageBook()
                // Processor time, so that a busy Mac doesn't count: opening the chat at its end, then all of it.
                func cost(_ go: () -> Void) -> Double { let a = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); go(); return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - a) / 1e9 }
                let opening = Array(rows.suffix(40)), at = PageBook()
                let one = cost { _ = at.runs(opening, in: k.items, cwd) }
                at.trails = [:]
                let mine = cost { _ = at.runs(opening, in: k.items, cwd) }
                if one > 0.03 { print(String(format: "FIRST %.0f ms, %.0f for pictures", one * 1000, mine * 1000) + " \(k.items.count) items, \(at.trails.count) pictures | \((k.title ?? "").prefix(40))") }
                firsts += one; first = max(first, one); pics += mine
                _ = book.runs(rows, in: k.items, cwd)
                let t = ProcessInfo.processInfo.systemUptime, out = book.runs(rows, in: k.items, cwd)
                slowest = max(slowest, ProcessInfo.processInfo.systemUptime - t)
                if k.items.contains(where: { $0.kind == .assistant && !Artifacts.split($0.text).refs.compactMap { SeenPage($0) }.isEmpty }) { tagged += 1 }
                if out.values.contains(where: \.line) { lines += 1 }
                // The pictures of a turn whose answer shows something: left out, or still there.
                var part: [TranscriptRow] = []
                func turn() {
                    var shown = ShownInTurn()
                    for case .item(let i) in part where i.kind == .assistant { shown.add(book.shown(i).all) }
                    let gift = part.compactMap { out[$0.id]?.given }.first
                    guard !shown.isEmpty || gift != nil else { return }
                    let what = (shown.files.sorted() + shown.pages.filter(\.file.isEmpty).map(\.address) + (gift.map { ["given " + ($0.file.isEmpty ? $0.address : ($0.file as NSString).lastPathComponent)] } ?? [])).joined(separator: " ")
                    for case .tools(let calls) in part {
                        for c in calls where c.meta["images"]?.isEmpty == false {
                            let away = out[TranscriptRow.tools(calls).id]?.again.contains(c.id) == true, t = book.trail(c, k.items, cwd)
                            if away { gone += 1 } else { stays += 1 }
                            print("\(away ? "AGAIN" : "STAYS") \(PageShots.picture(c) ?? c.toolName ?? "") | shown: \(what.prefix(300)) | from: \((t.files.sorted() + t.pages.map { $0.file.isEmpty ? $0.address : "=" + $0.file }).joined(separator: " ").prefix(400)) | \((k.title ?? "").prefix(40)) | \(c.meta["images"] ?? "")")
                        }
                    }
                }
                for r in rows { if case .item(let x) = r, x.kind == .user { turn(); part = [] }; part.append(r) }
                turn()
                for g in out.values.compactMap(\.given) {
                    gifts += 1
                    let home = rows.lastIndex { out[$0.id]?.given != nil } ?? 0
                    print("GIVES \(g.file.isEmpty ? g.address : Paths.tilde(g.file)) | \(g.there ? "there" : "gone") | row \(home) of \(rows.count) | \((k.title ?? "").prefix(50)) | \((f as NSString).lastPathComponent.prefix(8))")
                }
            }
        }
        print(String(format: "%d chats read: the agent gave a page in %d, a line stands in %d, the app gives one in %d. Of the pictures in turns that show something, %d are left out and %d stay. Slowest look %.1f ms; the first one at a chat %.0f ms at most, %.0f ms all together, %.0f of it for the pictures", read, tagged, lines, gifts, gone, stays, slowest * 1000, first * 1000, firsts * 1000, pics * 1000))
    }
}
