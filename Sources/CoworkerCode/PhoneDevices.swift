import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

// The phone beside the sleep switch at the sidebar's foot (30 Dec 2026): the phones and browsers that are signed in to this Mac's chats and which
// of them are online, meaning they have the page open now. A click shows them, signs one out, or lets a new one in with a code to scan.
//
// The line to the phone (server/phone/mac/link.mjs) leaves the list in a file whenever one comes or goes. Signing out and letting in ask the
// service itself, with the key that line has in the Keychain.

struct PhoneDevice: Equatable, Identifiable {
    let id: String
    var name: String
    /// "phone" is the app, "web" a browser.
    var kind = "web"
    var seen = Date.distantPast
    var online = false

    /// What it looks like, from the name it gave itself.
    var symbol: String {
        func has(_ p: String) -> Bool { name.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
        if has(#"ipad|\btab(let)?\b"#) { return "ipad" }
        if kind == "phone" || has("iphone|android|galaxy|pixel|phone|SM-") { return "iphone" }
        if has("macbook|on mac|laptop") { return "laptopcomputer" }
        if has("windows|linux|computer|imac") { return "desktopcomputer" }
        return "globe"
    }
}

@MainActor
final class PhoneDevices: ObservableObject {
    static let shared = PhoneDevices()

    struct Shown: Equatable {
        var list: [PhoneDevice] = []
        /// This Mac's own line is open: without it nobody reaches the chats.
        var line = false
        /// An older link says only how many there are.
        var count = 0
        var online: Int { list.filter(\.online).count }
        var words: String { count == 0 ? "No device is connected yet" : "\(online) of \(count) device\(count == 1 ? "" : "s") online" }
    }
    /// What it reads and asks outside the app.
    struct Hands {
        /// Whether this Mac has a line to the phone at all.
        var here: () -> Bool
        /// The link's file and when it was written.
        var written: () -> Date?
        var read: () -> Data?
        /// The service's answer, or what went wrong.
        var ask: (_ what: String, _ body: [String: Any]) async -> Result<[String: Any], Trouble>
    }
    struct Trouble: Error, Equatable { let words: String }
    struct Invite: Equatable { let link: String; let ends: Date; let had: Set<String> }

    /// Test runs and pictures have made-up devices.
    var hands = Lifecycle.developerRun ? PhoneDevices.none : PhoneDevices.real

    @Published private(set) var here = false
    @Published private(set) var shown = Shown()
    @Published private(set) var invite: Invite?
    @Published private(set) var busy = false
    @Published private(set) var trouble: String?
    private var read: (at: Date, looked: Date)?

    /// Every 2 seconds while the sidebar shows. The file is read when it changed, and once a minute for what is too old.
    func look(now: Date = Date()) {
        let is_ = hands.here()
        if is_ != here { here = is_ }
        if let i = invite, i.ends < now { invite = nil }
        guard is_, let at = hands.written(), read?.at != at || now.timeIntervalSince(read?.looked ?? .distantPast) > 60 else { return }
        read = (at, now)
        guard let d = hands.read(), let new = Self.parse(d, now: now) else { return }
        if new != shown { shown = new }
        // The one that was let in is there: its code is used up.
        if let i = invite, new.list.contains(where: { !i.had.contains($0.id) }) { invite = nil }
    }

    /// The link writes at least every ten minutes: what is older says nothing about now. Those online come first, then who was there last.
    nonisolated static func parse(_ d: Data, now: Date = Date()) -> Shown? {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let n = j["devices"] as? Int else { return nil }
        func date(_ v: Any?) -> Date { (v as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast }
        let fresh = now.timeIntervalSince(date(j["at"])) < 12 * 60, line = fresh && j["line"] as? Bool == true
        let list = (j["list"] as? [[String: Any]] ?? []).compactMap { x -> PhoneDevice? in
            guard let id = x["id"] as? String, let name = x["name"] as? String else { return nil }
            return PhoneDevice(id: id, name: name.trimmed.isEmpty ? "Browser" : name, kind: x["kind"] as? String ?? "web", seen: date(x["seen"]), online: line && x["on"] as? Bool == true)
        }
        return Shown(list: list.sorted { $0.online != $1.online ? $0.online : $0.seen > $1.seen }, line: line, count: n)
    }

    func signOut(_ d: PhoneDevice) async {
        guard await ask("signout", ["id": d.id]) != nil else { return }
        // The link writes the new list a moment later.
        shown.list.removeAll { $0.id == d.id }
        shown.count = max(0, shown.count - 1)
    }

    /// A way in that works once, for one device.
    func letIn() async {
        guard let a = await ask("links", ["name": "Phone", "hours": 1]) else { return }
        guard let code = a["code"] as? String, code.range(of: #"^[\w-]{20,80}$"#, options: .regularExpression) != nil else { trouble = "That didn't work. Try again."; return }
        invite = Invite(link: Self.site + "/#link=" + code, ends: Date().addingTimeInterval(3600), had: Set(shown.list.map(\.id)))
    }
    func forgetInvite() { invite = nil; trouble = nil }

    private func ask(_ what: String, _ body: [String: Any]) async -> [String: Any]? {
        guard !busy else { return nil }
        busy = true; trouble = nil
        defer { busy = false }
        switch await hands.ask(what, body) {
        case .success(let a): return a
        case .failure(let t): trouble = t.words; return nil
        }
    }

    // MARK: the real ones

    nonisolated static let site = "https://code.humanlike.co"
    static let none = Hands(here: { false }, written: { nil }, read: { nil }, ask: { _, _ in .failure(Trouble(words: "No answer. Try again.")) })
    private static let real = Hands(here: { PhoneLink.installed },
                                    written: { (try? FileManager.default.attributesOfItem(atPath: PhoneLink.file.path))?[.modificationDate] as? Date },
                                    read: { try? Data(contentsOf: PhoneLink.file) }, ask: { await PhoneDevices.request($0, $1) })

    nonisolated private static func request(_ what: String, _ body: [String: Any]) async -> Result<[String: Any], Trouble> {
        // The key stays the link's: read when it is needed, and kept nowhere.
        let k = await Shell.run("/usr/bin/security", ["find-generic-password", "-s", "polyamorous-link", "-a", "mac", "-w"], timeout: 15)
        guard k.status == 0, !k.out.trimmed.isEmpty, let url = URL(string: site + "/v2/" + what) else { return .failure(Trouble(words: "This Mac's key isn't in its Keychain")) }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("Bearer " + k.out.trimmed, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (d, a) = try? await URLSession.shared.data(for: r) else { return .failure(Trouble(words: "No answer. Is this Mac online?")) }
        guard (a as? HTTPURLResponse)?.statusCode == 200, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return .failure(Trouble(words: "That didn't work. Try again.")) }
        return .success(j)
    }

    /// The code a phone's camera reads.
    nonisolated static func picture(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out), i = NSImage(size: rep.size)
        i.addRepresentation(rep)
        return i
    }

    /// For pictures and tests: made-up devices, or none of all this.
    func demo(_ list: [PhoneDevice]?, line: Bool = true, invite: Bool = false, ask: @escaping (String, [String: Any]) async -> Result<[String: Any], Trouble> = { _, _ in .success(["code": String(repeating: "demo-", count: 8)]) }) {
        guard Lifecycle.developerRun else { return }
        let l = list ?? []
        hands = list == nil ? Self.none : Hands(here: { true }, written: { nil }, read: { nil }, ask: ask)
        here = list != nil
        shown = Shown(list: l, line: line, count: l.count)
        trouble = nil
        self.invite = invite ? Invite(link: Self.site + "/#link=" + String(repeating: "demo-", count: 8), ends: Date().addingTimeInterval(3600), had: []) : nil
    }
    static var demoList: [PhoneDevice] {
        [PhoneDevice(id: "1", name: "Samsung Galaxy S21 Ultra", kind: "phone", seen: Date(), online: true), PhoneDevice(id: "2", name: "Chrome on Mac", seen: Date(), online: true),
         PhoneDevice(id: "3", name: "iPad", seen: Date().addingTimeInterval(-7_500)), PhoneDevice(id: "4", name: "Edge on Windows", seen: Date().addingTimeInterval(-200_000))]
    }
}

extension Theme {
    /// Somebody is there.
    static let online = adaptive(light: hex(0x1F9D4D), dark: hex(0x4CC96B))
}

// MARK: - The icon

struct PhoneButton: View {
    @ObservedObject private var phones = PhoneDevices.shared
    @State private var open = false

    var body: some View {
        QuietIcon(symbol: "iphone", size: 13, on: open, help: "Your devices: " + phones.shown.words) { open.toggle() }
            .overlay(alignment: .topTrailing) { if phones.shown.online > 0 { RailDot(color: Theme.online, size: 6).padding(.top, 3).padding(.trailing, 4) } }
            .popover(isPresented: $open, arrowEdge: .top) { DevicesPanel().modifier(AsWindow()) }
            .onChange(of: open) { _, now in if !now { phones.forgetInvite() } }
            .onReceive(NotificationCenter.default.publisher(for: SidebarShots.open)) { open = $0.object as? String == "devices" }
    }
}

// MARK: - What a click shows

struct DevicesPanel: View {
    @ObservedObject private var phones = PhoneDevices.shared

    var body: some View {
        let s = phones.shown
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Devices").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1)
                Spacer()
                Text(!s.line ? "This Mac isn't connected" : s.online > 0 ? "\(s.online) online" : "None online").font(.system(size: 11)).foregroundStyle(!s.line ? Theme.needsYou : s.online > 0 ? Theme.online : Theme.text3)
            }
            .padding(.horizontal, 8).padding(.bottom, 6)
            if s.list.isEmpty {
                Text(s.count > 0 ? "\(s.count) signed in" : "None yet").font(.system(size: 12)).foregroundStyle(Theme.text3).padding(.horizontal, 8).padding(.vertical, 6)
            } else if s.list.count > 7 {
                ScrollView { rows(s.list) }.frame(height: 7 * DeviceRow.height)
            } else { rows(s.list) }
            Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 8).padding(.vertical, 6)
            if let i = phones.invite { DeviceCode(link: i.link) } else {
                DevicesAction(symbol: "qrcode", title: "Connect a device") { Task { await phones.letIn() } }.disabled(phones.busy)
            }
            if let t = phones.trouble { Text(t).font(.system(size: 11)).foregroundStyle(Theme.failed).padding(.horizontal, 8).padding(.top, 4) }
        }
        .padding(.horizontal, 8).padding(.vertical, 12)
        .frame(width: 270)
        .animation(.snappy(duration: 0.2), value: s)
    }

    private func rows(_ l: [PhoneDevice]) -> some View { VStack(spacing: 0) { ForEach(l) { DeviceRow(device: $0) } } }
}

private struct DevicesAction: View {
    let symbol: String, title: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 28)
                Text(title).font(.system(size: 12.5))
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovering ? Theme.text1 : Theme.text2)
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
    }
}

struct DeviceRow: View {
    let device: PhoneDevice
    static let height: CGFloat = 42
    @State private var hovering = false
    /// Signing out takes a second click: the device needs a new code to come back.
    @State private var sure = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.symbol).font(.system(size: 14)).foregroundStyle(device.online ? Theme.text1 : Theme.text2)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.text1.opacity(0.06)))
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).font(.system(size: 12.5)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.tail)
                TimelineView(.everyMinute) { t in
                    Text(device.online ? "Online" : "Online \(Dates.ago(device.seen, now: t.date))").font(.system(size: 11)).foregroundStyle(device.online ? Theme.online : Theme.text3).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if hovering {
                Button { if sure { Task { await PhoneDevices.shared.signOut(device) } } else { sure = true } } label: {
                    Text(sure ? "Sure?" : "Sign out").font(.system(size: 11, weight: .medium)).foregroundStyle(sure ? Theme.failed : Theme.text2)
                        .padding(.horizontal, 8).frame(height: 20).background(Capsule().fill(Theme.text1.opacity(0.07))).contentShape(Capsule())
                }
                .buttonStyle(.plain).help("It needs a new code to come back")
            }
        }
        .padding(.horizontal, 8).frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0; if !$0 { sure = false } }
        .help(device.name)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Sign out") { Task { await PhoneDevices.shared.signOut(device) } }
    }
}

/// The code for a new device, and the same as a link for one without a camera.
private struct DeviceCode: View {
    let link: String
    @State private var copied = false
    var body: some View {
        VStack(spacing: 8) {
            if let i = PhoneDevices.picture(link) {
                Image(nsImage: i).interpolation(.none).resizable().frame(width: 148, height: 148)
                    .padding(8).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white))
                    .accessibilityLabel("A code to scan with the phone")
            }
            Text("Scan it with the phone's camera.\nIt lets in one device, for an hour.").font(.system(size: 11)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string)
                copied = true
            } label: {
                Text(copied ? "Copied" : "Copy link").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text1)
                    .padding(.horizontal, 10).frame(height: 22).background(Capsule().fill(Theme.text1.opacity(0.07))).contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity).padding(.top, 4)
    }
}

// MARK: - Checks

@MainActor
enum PhoneDevicesTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let now = Date(), ms = now.timeIntervalSince1970 * 1000
        func file(_ at: Double, line: Bool = true) -> Data {
            Data(#"{"devices":3,"at":\#(at),"line":\#(line),"list":[{"id":"a","kind":"web","name":"Chrome on Mac","seen":\#(ms - 60_000),"on":false},{"id":"b","kind":"phone","name":"Samsung Galaxy S21 Ultra","seen":\#(ms - 900_000),"on":true},{"id":"c","kind":"web","name":" ","seen":\#(ms - 30_000),"on":false}]}"#.utf8)
        }
        let s = PhoneDevices.parse(file(ms), now: now)
        check("devices: who is online comes first, then who was there last", s?.list.map(\.id) == ["b", "c", "a"] && s?.online == 1 && s?.line == true && s?.words == "1 of 3 devices online", "\(String(describing: s))")
        check("devices: one without a name is a browser", s?.list[1].name == "Browser", "")
        let old = PhoneDevices.parse(file(ms - 13 * 60_000), now: now), cut = PhoneDevices.parse(file(ms, line: false), now: now)
        check("devices: a list too old, or from a line that is cut, says nobody is online", old?.online == 0 && old?.line == false && old?.list.count == 3 && cut?.online == 0 && cut?.line == false, "")
        let before = PhoneDevices.parse(Data(#"{"devices":4}"#.utf8))
        check("devices: an older link still says how many", before?.count == 4 && before?.list.isEmpty == true && PhoneDevices.parse(Data("{}".utf8)) == nil, "")
        let signs = [("Samsung Galaxy S21 Ultra", "phone"), ("Alex's S24", "phone"), ("Chrome on Android", "web"), ("iPad", "web"), ("Galaxy Tab S9", "phone"), ("Safari on Mac", "web"), ("Edge on Windows", "web"), ("Chrome on a computer", "web"), ("Browser", "web")]
            .map { PhoneDevice(id: "x", name: $0.0, kind: $0.1).symbol }
        check("devices: each has the icon of what it is", signs == ["iphone", "iphone", "iphone", "ipad", "ipad", "laptopcomputer", "desktopcomputer", "desktopcomputer", "globe"], "\(signs)")
        check("devices: and macOS has all of them", (signs + ["qrcode"]).allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }, "")
        // The picture says what a phone has to open, read back as a camera would.
        let link = PhoneDevices.site + "/#link=" + String(repeating: "aB3-_", count: 8), i = PhoneDevices.picture(link)
        let seen = i?.tiffRepresentation.flatMap { CIImage(data: $0) }.map { c in
            let white = c.transformed(by: CGAffineTransform(translationX: 40, y: 40)).composited(over: CIImage(color: .white).cropped(to: c.extent.insetBy(dx: -40, dy: -40).offsetBy(dx: 40, dy: 40)))
            return CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)?.features(in: white).compactMap { ($0 as? CIQRCodeFeature)?.messageString } ?? []
        }
        check("devices: the code says the link", seen == [link], "\(seen ?? [])")
        check("devices: a test run knows none of yours", !PhoneDevices.shared.hands.here(), "")
    }

    /// The icon in the window, and what signing out and letting in do, with made-up devices. `x`, `y`: the icon's middle.
    static func clicks(_ x: CGFloat, _ y: CGFloat, click: (String, CGFloat, CGFloat, () -> Bool) async -> Void, check: (String, Bool, String) -> Void) async {
        let p = PhoneDevices.shared
        func panel() -> NSWindow? { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } }
        var asked: [String] = []
        p.demo(PhoneDevices.demoList) { what, body in asked.append(what + " " + (body["id"] as? String ?? "")); return .success(what == "links" ? ["code": String(repeating: "aB3-_", count: 8)] : [:]) }
        try? await Task.sleep(for: .milliseconds(500))
        await click("devices: a click on the phone shows them", x, y) { panel() != nil }
        await p.signOut(p.shown.list[0])
        check("devices: signed out, it is off the list", p.shown.list.map(\.id) == ["2", "3", "4"] && p.shown.count == 3 && asked == ["signout 1"], "\(asked)")
        await p.letIn()
        check("devices: a new one is let in with a link of its own", p.invite?.link.hasSuffix("/#link=" + String(repeating: "aB3-_", count: 8)) == true, p.invite?.link ?? "none")
        // As a person closes it: the window's own close() goes round the popover, which then doesn't tell the icon.
        await click("devices: a second click closes them, and the code is forgotten", x, y) { p.invite == nil && panel() == nil }
        p.demo(PhoneDevices.demoList) { _, _ in .failure(PhoneDevices.Trouble(words: "No answer.")) }
        await p.signOut(p.shown.list[0])
        check("devices: without an answer nothing changes, and it is said", p.shown.list.count == 4 && p.trouble == "No answer." && !p.busy, "")
        p.demo(nil)
        try? await Task.sleep(for: .milliseconds(300))
    }
}
