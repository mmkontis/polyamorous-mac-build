import SwiftUI
import AppKit
import UniformTypeIdentifiers

// What is seen of the uploads (Uploads.swift): the row above the CLI you use at the sidebar's foot, there only while something
// is on its way, waits for you or has just ended (Minas, 25 Dec 2026: "real-time progress … above the Claude Code usage"), and
// the window with the whole list and the places, from the row or File › Uploads.

struct UploadCommands: Commands {
    static let windowId = "uploads"
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Divider()
            Button("Uploads") { openWindow(id: Self.windowId) }.keyboardShortcut("u", modifiers: [.command, .shift])
        }
    }
}

// MARK: - In words

enum UploadWords {
    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    static func percent(_ s: UploadMeter.Shown) -> String { "\(Int((s.fraction * 100).rounded(.down)))%" }

    /// "12.4 MB/s · 3m left". Both, or as much as there is.
    static func pace(_ s: UploadMeter.Shown, short: Bool = false) -> String? {
        guard s.state == .running, s.speed > 1 else { return nil }
        let speed = bytes(Int64(s.speed)) + "/s"
        guard !short, let left = left(s) else { return speed }
        return speed + " · " + left
    }

    static func left(_ s: UploadMeter.Shown) -> String? {
        guard s.state == .running, s.speed > 1, let left = s.left, left < 30 * 86_400 else { return nil }
        return (left < 60 ? "\(max(1, Int(left.rounded(.up))))s" : Dates.duration(left)) + " left"
    }

    /// The row's second line where there is no pace to tell.
    static func state(_ s: UploadMeter.Shown) -> String {
        switch s.state {
        case .waiting: return "Waiting"
        case .running: return s.note ?? (s.total == 0 && s.filesDone == 0 ? "Looking at the files" : s.sent > 0 ? "Uploading" : "Starting")
        case .paused: return "Paused"
        case .failed: return s.note ?? "Didn't work"
        case .done: return "Uploaded, " + bytes(s.total)
        }
    }

    static func tip(_ s: UploadMeter.Shown) -> String {
        ([s.name, s.total > 0 ? "\(bytes(s.sent)) of \(bytes(s.total))" : nil, s.files > 1 ? "\(s.filesDone) of \(s.files) files" : nil,
          s.behind > 0 ? "\(s.behind) more waiting" : nil, s.note] as [String?]).compactMap { $0 }.joined(separator: "\n")
    }

    static func about(_ j: UploadJob) -> String {
        let files = j.count > 1 ? "\(j.count) files, " : ""
        switch j.state {
        case .done: return files + bytes(j.total) + (j.already == 0 ? "" : j.already == j.count ? ", was there already" : ", \(j.already) were there already") + (j.ended.map { " · " + Dates.ago($0) } ?? "")
        case .waiting: return j.total == 0 ? "Waiting" : "Waiting, \(bytes(j.kept)) of \(bytes(j.total)) there"
        case .running, .paused, .failed: return (j.note.map { $0 + " · " } ?? "") + (j.count > 1 ? "\(j.there) of \(j.count) files, " : "") + "\(bytes(j.kept)) of \(bytes(j.total))"
        }
    }
}

// MARK: - The row above the CLI you use

struct UploadStrip: View {
    /// Room around it, only while it is there: without it nothing at the foot moves.
    var above: CGFloat = 0, below: CGFloat = 0
    @ObservedObject private var meter = UploadMeter.shared
    @ObservedObject private var room = AccountRoom.shared
    @Environment(\.openWindow) private var openWindow
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            if let s = meter.shown { row(s).padding(.top, above).padding(.bottom, below).transition(.opacity.combined(with: .move(edge: .bottom))) }
        }
        .animation(.snappy(duration: 0.25), value: meter.shown?.job)
        .clipped()
    }

    private func row(_ s: UploadMeter.Shown) -> some View {
        HStack(spacing: 8) {
            Button { openWindow(id: UploadCommands.windowId) } label: {
                HStack(spacing: 8) {
                    Image(systemName: Self.sign(s.state)).font(.system(size: 15)).foregroundStyle(Self.tone(s.state)).offset(x: 2)
                        // As wide as the logos under it, so the words stand in one column.
                        .frame(width: 20 + CGFloat(max(0, room.shown.rooms.count - 1)) * 7, alignment: .leading)
                    ViewThatFits(in: .horizontal) {
                        lines(s, UploadWords.pace(s), bar: 50)
                        lines(s, UploadWords.pace(s, short: true), bar: 30)
                        lines(s, UploadWords.left(s), bar: 24)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(UploadWords.tip(s))
            .accessibilityLabel("Uploads").accessibilityValue("\(s.name), \(s.state == .running ? UploadWords.percent(s) : UploadWords.state(s))")
        }
        .padding(.leading, 6).padding(.trailing, 8)
        .frame(height: AccountStrip.height)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.hover : .clear))
        .overlay(alignment: .topTrailing) { if hovering { UploadButtons(job: s.job, state: s.state, strip: true).padding(.top, 1).padding(.trailing, 4) } }
        .onHover { hovering = $0 }
    }

    private func lines(_ s: UploadMeter.Shown, _ pace: String?, bar: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(s.name).font(.system(size: Slim.font)).foregroundStyle(Theme.text1).truncationMode(.middle)
                Spacer(minLength: 0)
                if s.state != .done, s.total > 0 {
                    Text(UploadWords.percent(s)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2).fixedSize().opacity(hovering ? 0 : 1)
                }
            }
            .lineLimit(1)
            HStack(spacing: 8) {
                if s.state == .running || s.state == .waiting || s.state == .paused {
                    StripBar(left: s.fraction, tint: s.state == .paused ? Theme.text3 : Theme.accent.opacity(0.85)).frame(minWidth: bar, idealWidth: bar, maxWidth: .infinity)
                        .animation(.linear(duration: 0.25), value: s.fraction)
                    Text(pace ?? UploadWords.state(s)).font(.system(size: 11).monospacedDigit()).foregroundStyle(s.note == nil ? Theme.text2 : Theme.needsYou).lineLimit(1).fixedSize()
                } else {
                    Text(UploadWords.state(s)).font(.system(size: 11)).foregroundStyle(s.state == .failed ? Theme.failed : Theme.text2).lineLimit(1)
                }
            }
            .frame(height: 13)
        }
    }

    static func sign(_ s: UploadJob.State) -> String {
        switch s {
        case .waiting, .running: return "arrow.up.circle"
        case .paused: return "pause.circle"
        case .failed: return "exclamationmark.circle"
        case .done: return "checkmark.circle"
        }
    }
    static func tone(_ s: UploadJob.State) -> Color {
        switch s { case .waiting, .running: return Theme.accent; case .paused: return Theme.text2; case .failed: return Theme.failed; case .done: return .green }
    }
}

/// Pause or go on, and ×: in the row under the pointer, and on each line of the window.
struct UploadButtons: View {
    let job: UUID
    let state: UploadJob.State
    var strip = false

    var body: some View {
        let c = UploadCenter.shared
        HStack(spacing: 0) {
            switch state {
            case .waiting, .running: button("pause.fill", "Pause") { c.pause(job) }
            case .paused: button("play.fill", "Go on") { c.resume(job) }
            case .failed: button("arrow.clockwise", "Try again. What arrived is not sent twice") { c.resume(job) }
            case .done: EmptyView()
            }
            // In the row, the × of what has ended only puts it away.
            if strip, state == .done || state == .failed { button("xmark", "Hide") { c.dismiss() } }
            else { button("xmark", state == .done ? "Take off the list. The files stay where they are" : "Cancel") { c.remove(job) } }
        }
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.text2).frame(width: 20, height: 19).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

// MARK: - The window

struct UploadsWindow: View {
    @ObservedObject private var center = UploadCenter.shared
    @ObservedObject private var meter = UploadMeter.shared
    @State private var editing: UploadPlace?
    @State private var over = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Uploads").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text1)
                Spacer(minLength: 12)
                if let p = center.place { places(p) }
                if !center.places.isEmpty { Button("Add Files…", action: pick).buttonStyle(InkButtonStyle(height: 26)) }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 14)
            if center.places.isEmpty { first } else if center.jobs.isEmpty { empty } else { list }
        }
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity, alignment: .top)
        .background(Theme.canvas)
        .overlay { if over, !center.places.isEmpty { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2).padding(6).allowsHitTesting(false) } }
        .onDrop(of: [.fileURL], isTargeted: $over) { items in
            guard !center.places.isEmpty else { return false }
            for i in items { _ = i.loadObject(ofClass: URL.self) { u, _ in if let u { Task { @MainActor in center.add([u]) } } } }
            return true
        }
        .sheet(item: $editing) { UploadPlaceSheet(place: $0, new: !center.places.contains($0)) }
    }

    /// Where the next ones go, and every place's own settings.
    private func places(_ now: UploadPlace) -> some View {
        Menu {
            ForEach(center.places) { p in
                Button { center.placeId = p.id } label: { if p.id == now.id { Label(p.name + ", " + p.whereTo, systemImage: "checkmark") } else { Text(p.name + ", " + p.whereTo) } }
            }
            Divider()
            Button("Change \(now.name)…") { editing = now }
            Button("New Destination…") { editing = UploadPlace() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: now.kind.symbol).font(.system(size: 12))
                Text(now.whereTo).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(Theme.text2).padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.soft)).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Where the files you add go").accessibilityLabel("Destination: \(now.name)")
    }

    private var first: some View {
        VStack(spacing: 14) {
            Text("Where should your files go?").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text1)
            HStack(spacing: 8) {
                ForEach(UploadPlace.Kind.allCases) { k in
                    Button { var p = UploadPlace(); p.kind = k; if k == .s3 { p.region = "us-east-1" }; editing = p } label: { Label(k.title, systemImage: k.symbol) }.buttonStyle(SoftButtonStyle(height: 28))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "arrow.up.circle").font(.system(size: 26, weight: .light)).foregroundStyle(Theme.text3)
            Text("Drop files or folders here").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text1)
            Text("They go on after a lost network or a restart, and never replace a file that is there.").font(.system(size: 12.5)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(center.jobs.reversed()) { j in
                    UploadLine(job: j, live: meter.shown?.job == j.id ? meter.shown : nil, place: center.places.count > 1 ? center.places.first { $0.id == j.place }?.name : nil)
                }
            }
            .padding(.horizontal, 14)
            if center.jobs.contains(where: { $0.state == .done }) {
                Button("Clear Finished") { center.clearDone() }.buttonStyle(SoftButtonStyle()).padding(.vertical, 12)
            }
        }
    }

    private func pick() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = true; p.allowsMultipleSelection = true
        p.prompt = "Upload"
        if p.runModal() == .OK { center.add(p.urls) }
    }
}

private struct UploadLine: View {
    let job: UploadJob
    let live: UploadMeter.Shown?
    let place: String?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: UploadStrip.sign(job.state)).font(.system(size: 16)).foregroundStyle(UploadStrip.tone(job.state)).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(job.name).font(.system(size: 13.5)).foregroundStyle(Theme.text1).lineLimit(1).truncationMode(.middle)
                    if let place { Text(place).font(.system(size: 11.5)).foregroundStyle(Theme.text3).lineLimit(1) }
                    Spacer(minLength: 8)
                    if let live, job.state == .running { Text([UploadWords.percent(live), UploadWords.pace(live)].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2).fixedSize() }
                }
                if job.state == .running || job.state == .paused {
                    StripBar(left: live?.fraction ?? (job.total == 0 ? 0 : min(0.99, Double(job.kept) / Double(job.total))), tint: job.state == .paused ? Theme.text3 : Theme.accent.opacity(0.85))
                }
                Text(UploadWords.about(job)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(job.state == .failed ? Theme.failed : Theme.text2)
                    .lineLimit(job.state == .failed ? 3 : 1).fixedSize(horizontal: false, vertical: true)
            }
            UploadButtons(job: job.id, state: job.state).opacity(hovering || job.state != .done ? 1 : 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.hover : .clear))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: job.root)]) }
            if job.count == 1, let k = job.firstKey { Button("Copy Its Name at the Destination") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(k, forType: .string) } }
        }
    }
}

// MARK: - A place

struct UploadPlaceSheet: View {
    @State var place: UploadPlace
    let new: Bool
    @State private var secret = ""
    /// Drive's sign-in, just made here.
    @State private var signedIn: String?
    @State private var status = ""
    @State private var busy = false
    @State private var missing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(new ? "New Destination" : place.name).font(.title3.weight(.semibold))
            if new {
                Picker("", selection: $place.kind) { ForEach(UploadPlace.Kind.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden()
                    .onChange(of: place.kind) { _, k in place.region = k == .s3 ? "us-east-1" : "auto"; status = ""; missing = false; secret = "" }
            }
            Form {
                TextField("Name", text: $place.name, prompt: Text(place.kind.title))
                switch place.kind {
                case .r2:
                    TextField("Account ID", text: $place.server, prompt: Text("32 letters and digits, or the S3 API address"))
                    bucket
                case .s3:
                    TextField("Region", text: $place.region, prompt: Text("us-east-1"))
                    TextField("Address", text: $place.server, prompt: Text("Only for a service other than Amazon"))
                    bucket
                case .drive:
                    TextField("Folder link", text: $place.link, prompt: Text("https://drive.google.com/drive/folders/…"))
                    TextField("OAuth client ID", text: $place.keyId, prompt: Text("…apps.googleusercontent.com"))
                    SecureField("Client secret", text: $secret, prompt: Text(new ? "" : "Saved"))
                case .link:
                    TextField("Address", text: $place.link, prompt: Text("https://example.com/files/{name}"))
                    Picker("Method", selection: $place.method) { Text("PUT").tag("PUT"); Text("POST").tag("POST") }
                    TextField("Key's header", text: $place.header)
                    SecureField("Key", text: $secret, prompt: Text(new ? "Bearer …" : "Saved"))
                }
            }
            .formStyle(.columns)
            Text(hint).font(.caption).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(Theme.failed).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if !new { Button("Remove", role: .destructive) { UploadCenter.shared.forget(place); dismiss() }.help("Only this Mac forgets it. What was uploaded stays there") }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if missing { Button("Make the Bucket") { connect(make: true) }.disabled(busy) }
                Button(busy ? "Connecting…" : place.kind == .drive ? "Sign In…" : "Connect") { connect(make: false) }.keyboardShortcut(.defaultAction).disabled(busy)
            }
        }
        .padding(22).frame(width: 480)
    }

    @ViewBuilder private var bucket: some View {
        TextField("Bucket", text: $place.bucket)
        TextField("Folder", text: $place.folder, prompt: Text("backup"))
        TextField("Access key ID", text: $place.keyId)
        SecureField("Secret access key", text: $secret, prompt: Text(new ? "" : "Saved"))
    }

    private var hint: String {
        switch place.kind {
        case .r2: return "In Cloudflare: R2 › Manage API tokens › a token that may read and write objects. The secret is kept in this Mac's Keychain."
        case .s3: return "A key that may read, write and list the bucket. The secret is kept in this Mac's Keychain."
        case .drive: return "The client is a Desktop app one from Google Cloud › Credentials, in a project with the Drive API on. Google's page opens in your browser."
        case .link: return "With {name} each file has its own address. An address that speaks tus goes on after a break; any other starts the file again."
        }
    }

    private func connect(make: Bool) {
        busy = true; status = ""; missing = false
        let p = place.clean, typed = secret.trimmed
        Task {
            defer { busy = false }
            do {
                var full = typed.isEmpty ? (new ? "" : p.secret) : typed
                if p.kind == .drive {
                    guard UploadNames.driveFolder(p.link) != nil else { throw UploadTrouble.plain("That is no link to a Drive folder") }
                    if typed.isEmpty, let k = try? JSONDecoder().decode(DriveKeys.self, from: Data(full.utf8)) { full = k.secret }
                    if let s = signedIn { full = s } else { full = try await DriveSignIn.run(client: p.keyId, secret: full); signedIn = full }
                }
                try await UploadCenter.connect(p, secret: full, make: make)
                guard UploadCenter.shared.keep(p, secret: full) else { throw UploadTrouble.plain("The Keychain didn't take the secret") }
                dismiss()
            } catch {
                if case UploadTrouble.refused(_, "NoSuchBucket", _) = error { missing = true }
                status = error.localizedDescription
            }
        }
    }
}
