import SwiftUI
import AppKit

/// The pages of `--look-shots DIR uploads`: the row above the CLI you use in each of its states, and the window. UPLOAD_LIVE=<file or
/// folder>: also a real upload to the first place in the data folder, with a picture of the row every second.
@MainActor
enum UploadShots {
    private static var own: NSWindow?

    static func pages() -> [LookShots.Page] {
        typealias Page = LookShots.Page
        let m = AppModel.shared, d = UserDefaults.standard, c = UploadCenter.shared
        func row(_ s: UploadMeter.Shown?, wide: Double = 290) {
            own?.close(); own = nil
            m.railPage = .chats; m.projectFocus = nil
            m.selection = .session(LookDemo.calendar.id)
            RailWay.edge.set()
            d.set(wide, forKey: "sidebarWidth")
            UploadMeter.shared.show(s)
        }
        typealias S = UploadMeter.Shown
        let id = UUID(), gb: Int64 = 1_000_000_000
        let film = S(job: id, state: .running, name: "Harbor launch film.mov", sent: 1_640_000_000, total: 39 * gb / 10, speed: 18_400_000)
        var all: [Page] = [
            Page(name: "row") { row(film) },
            Page(name: "row-least") { row(film, wide: 210) },
            Page(name: "row-wide") { row(film, wide: 322) },
            Page(name: "row-folder") { row(S(job: id, state: .running, name: "Harbor photos", sent: 212_000_000, total: 840_000_000, speed: 6_100_000, behind: 2, files: 418, filesDone: 97)) },
            Page(name: "row-network") { row(S(job: id, state: .running, name: film.name, sent: film.sent, total: film.total, note: "Waiting for the network")) },
            Page(name: "row-paused") { row(S(job: id, state: .paused, name: film.name, sent: film.sent, total: film.total)) },
            Page(name: "row-failed") { row(S(job: id, state: .failed, name: film.name, sent: film.sent, total: film.total, note: "This key may not write there")) },
            Page(name: "row-done") { row(S(job: id, state: .done, name: film.name, sent: film.total, total: film.total)) },
            Page(name: "row-full") { row(film, wide: 322); Look.shared.bar = .full; Look.shared.behind = .gray },
            Page(name: "row-none") { row(nil) },
        ]
        let r2 = UploadPlace(name: "Cloudflare R2", kind: .r2, server: "account", bucket: "harbor-backup"), drive = UploadPlace(name: "Google Drive", kind: .drive, link: "root")
        func job(_ name: String, _ s: UploadJob.State, _ kept: Double, _ total: Int64, files: Int = 1, note: String? = nil, already: Int = 0) -> UploadJob {
            var j = UploadJob(place: r2.id, root: "/tmp/" + name, isFolder: files > 1, name: name)
            j.state = s; j.count = files; j.total = total; j.kept = Int64(Double(total) * kept); j.there = Int(Double(files) * kept); j.note = note; j.already = already
            if s == .done { j.ended = Date().addingTimeInterval(-540) }
            return j
        }
        func window(_ name: String, _ size: NSSize = NSSize(width: 620, height: 480), _ make: @escaping () -> AnyView, _ then: @escaping () -> Void) -> Page {
            Page(name: name, wait: 1.2, window: { own }) {
                then()
                own?.close()
                let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false; w.title = "Uploads"
                w.contentView = NSHostingView(rootView: make())
                w.orderFront(nil)
                own = w
            }
        }
        let list = { AnyView(UploadsWindow()) }
        all += [
            window("window", NSSize(width: 620, height: 480), list) {
                let live = job(film.name, .running, 0.42, film.total)
                c.pretend([r2], [job("Contracts 2026.zip", .done, 1, 88_400_000), job("Harbor site", .done, 1, 412_000_000, files: 1_204, already: 1_180), job("Old footage.mxf", .failed, 0.3, 6 * gb, note: "This key may not write there"),
                                 job("Podcast takes", .paused, 0.61, 3 * gb, files: 46), live, job("Harbor photos", .waiting, 0, 0)])
                UploadMeter.shared.show(S(job: live.id, state: .running, name: live.name, sent: live.kept, total: live.total, speed: 18_400_000))
            },
            window("window-first", NSSize(width: 620, height: 360), list) { c.pretend([], []); UploadMeter.shared.show(nil) },
            window("window-empty", NSSize(width: 620, height: 360), list) { c.pretend([r2, drive], []); UploadMeter.shared.show(nil) },
        ]
        for k in UploadPlace.Kind.allCases {
            var p = UploadPlace(); p.kind = k; if k == .s3 { p.region = "us-east-1" }
            all.append(window("place-\(k.rawValue)", NSSize(width: 480, height: 420), { AnyView(UploadPlaceSheet(place: p, new: true)) }) {})
        }
        // UPLOAD_ONLY=row,window*: only these, and those that begin so.
        let only = (ProcessInfo.processInfo.environment["UPLOAD_ONLY"] ?? "").split(separator: ",").map(String.init)
        if !only.isEmpty { all = all.filter { p in only.contains { $0.hasSuffix("*") ? p.name.hasPrefix($0.dropLast()) : p.name == $0 } } }
        if let path = ProcessInfo.processInfo.environment["UPLOAD_LIVE"], NSApp.appearance?.name == .aqua {
            all.append(Page(name: "live", wait: Double(ProcessInfo.processInfo.environment["UPLOAD_SECONDS"] ?? "") ?? 30) {
                row(nil)
                c.add([URL(fileURLWithPath: path)])
                let args = CommandLine.arguments, w = NSApp.windows.first { $0.isVisible && $0.frame.width > 600 && !($0 is NSPanel) }
                guard let i = args.firstIndex(of: "--look-shots"), i + 1 < args.count, let w else { return }
                Task {
                    for n in 1...600 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        if let s = UploadMeter.shared.shown { print("live \(n): \(s.state.rawValue) \(UploadWords.percent(s)) \(UploadWords.pace(s) ?? UploadWords.state(s))") }
                        Shots.capture(w, String(format: "%@/uploads-live-%03d.png", args[i + 1], n))
                        if c.jobs.allSatisfy({ !$0.active }) { break }
                    }
                }
            })
        }
        return all
    }
}
