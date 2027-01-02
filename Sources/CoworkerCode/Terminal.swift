import AppKit
import SwiftUI
import SwiftTerm

// The terminal (Minas, 11 Dec 2026: "ctrl and ` should open terminal in side chat"): a Terminal tab in the side
// panel, a real xterm (SwiftTerm) running your login shell in the open chat's folder. Ctrl+` opens it with the cursor
// in it and, pressed again, hides the panel. Each chat has its own shell, kept running while you look elsewhere;
// closing the tab, or `exit`, ends it.

@MainActor
final class TerminalStore: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    static let shared = TerminalStore()

    private var views: [String: CoworkerTerminalView] = [:]
    /// Bumped when a shell ends, so the tab shows a new one or closes.
    @Published private(set) var version = 0
    /// Ctrl+` asked for the terminal: it takes the keyboard as soon as it is on screen.
    private var focusKey: String?

    /// Whose shell the tab shows: the open chat's, else one shared by the other pages.
    static var currentKey: String { AppModel.shared.selectedSession?.id.uuidString ?? "pages" }

    /// Where a new shell starts: the open chat's folder, else the current project's, else home.
    static var currentFolder: String {
        let m = AppModel.shared
        let candidates = [m.selectedSession?.cwd, m.workspaces.current?.path, Paths.home]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) } ?? NSHomeDirectory()
    }

    /// The shell for `key`, started in `folder` the first time (or after the last one ended).
    func view(for key: String, folder: String) -> CoworkerTerminalView {
        if let v = running(key) { return v }
        let v = CoworkerTerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        v.key = key
        v.processDelegate = self
        // The screenshot window is intentionally behind every other window.
        if CommandLine.arguments.contains("--look-shots") { v.suspendsRenderingWhenNotVisible = false }
        v.applyTheme()
        let shell = Self.shell
        v.startProcess(executable: shell, args: ["-l"], environment: Self.environment(shell: shell),
                       execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: folder)
        views[key] = v
        return v
    }

    static var shell: String {
        let s = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        return !s.isEmpty && FileManager.default.isExecutableFile(atPath: s) ? s : "/bin/zsh"
    }

    /// SwiftTerm's own (TERM, COLORTERM, LANG, HOME, USER) and what git, ssh and temp files need. The login shell
    /// sets PATH from your profile.
    static func environment(shell: String) -> [String] {
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        let mine = ProcessInfo.processInfo.environment
        for k in ["PATH", "TMPDIR", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING"] { if let v = mine[k] { env.append("\(k)=\(v)") } }
        env.append("SHELL=\(shell)")
        env.append("TERM_PROGRAM=CoworkerCode")
        return env
    }

    /// The shell the Terminal tab shows now, if it has started.
    var currentView: CoworkerTerminalView? { views[Self.currentKey] }

    func running(_ key: String) -> CoworkerTerminalView? {
        guard let v = views[key], v.process?.running == true else { return nil }
        return v
    }

    /// Ends `key`'s shell (its tab closed).
    func close(_ key: String) {
        if focusKey == key { focusKey = nil }
        guard let v = views.removeValue(forKey: key) else { return }
        if v.process?.running == true { v.terminate() }
        v.removeFromSuperview()
    }

    /// Puts the keyboard in the terminal on screen, once it is there.
    func focusIfWanted(_ v: CoworkerTerminalView) {
        let m = AppModel.shared
        guard focusKey == Self.currentKey, v === currentView, m.showDock, m.dockTab == .terminal, let w = v.window else { return }
        focusKey = nil
        BoxCursor.stop()
        w.makeFirstResponder(v)
    }

    /// A press on the Terminal tab: it opens with the keyboard in it.
    static func show() {
        shared.focusKey = currentKey
        AppModel.shared.openDock(.terminal)
        focusSoon()
    }

    /// Already on screen (the panel was open on it): no new view will ask for the keyboard.
    private static func focusSoon() {
        DispatchQueue.main.async {
            if let v = shared.views[currentKey], v.window != nil { shared.focusIfWanted(v) }
        }
    }

    /// A click at `at` is the terminal's: beside its text or on the panel's top line, or the one that opened it.
    func takes(_ w: NSWindow, _ at: NSPoint) -> Bool {
        let m = AppModel.shared
        guard m.showDock, m.dockTab == .terminal, ChatWindows.shared.chat(of: w) == nil else { return false }
        if focusKey == Self.currentKey { return true }
        guard let v = currentView, v.window === w, v.convert(v.bounds, to: nil).insetBy(dx: -PanelInset.edge, dy: -6).contains(at) else { return false }
        if w.firstResponder !== v { w.makeFirstResponder(v) }
        return true
    }

    // MARK: Ctrl+`

    /// Opens the Terminal tab with the keyboard in it; on the Terminal tab already, hides the panel and gives the
    /// keyboard back to the chat.
    static func toggle() {
        let m = AppModel.shared
        if m.showDock, m.dockTab == .terminal {
            shared.focusKey = nil
            withAnimation(.snappy(duration: 0.2)) { m.showDock = false }
            if let s = m.selectedSession { ComposerBus.shared.focus(s.id) }
            return
        }
        withAnimation(.snappy(duration: 0.2)) { show() }
    }

    private static var monitor: Any?

    /// Ctrl+` anywhere in the window, before the chat's input or the terminal itself see it. The key is matched by
    /// place (left of 1 on US keyboards, beside the left Shift on European ones) and by the backtick it types, so it
    /// works with a Greek input source too.
    static func installShortcut() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = e.modifierFlags.intersection([.control, .command, .option, .shift])
            if mods == .control, isBacktick(keyCode: e.keyCode, characters: e.charactersIgnoringModifiers) {
                MainActor.assumeIsolated { toggle() }
                return nil
            }
            // Remember only whether there is an unfinished line. Never collect the user's keystrokes.
            MainActor.assumeIsolated {
                if let v = e.window?.firstResponder as? CoworkerTerminalView, !mods.contains(.command) {
                    v.editingLine = ![36, 76].contains(e.keyCode) && !(mods == .control && e.keyCode == 8)
                }
            }
            return e
        }
    }

    nonisolated static func isBacktick(keyCode: UInt16, characters: String?) -> Bool {
        keyCode == 50 || characters == "`"
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    /// `exit`: the shell is gone, and so is its tab when it is the one showing (as in VS Code).
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard let v = source as? CoworkerTerminalView, let key = v.key, views[key] === v else { return }
        views[key] = nil
        let m = AppModel.shared
        if key != Self.currentKey {
            m.forgetTerminal(key)
        } else if m.dockTabs.contains(.terminal) {
            let typing = v.window?.firstResponder === v
            m.closeDockTab(.terminal)
            if typing, let s = m.selectedSession { ComposerBus.shared.focus(s.id) }
        }
        version &+= 1
    }
}

/// SwiftTerm's view in the app's colors, light or dark as the window is.
final class CoworkerTerminalView: LocalProcessTerminalView {
    var key: String?
    var editingLine = false
    let startedAt = Date()
    var sawPrompt = false

    override func paste(_ sender: Any) {
        editingLine = true
        super.paste(sender)
    }

    func applyTheme() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        nativeBackgroundColor = dark ? NSColor(white: 0.082, alpha: 1) : .white
        nativeForegroundColor = dark ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.11, alpha: 1)
        caretColor = NSColor.controlAccentColor
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in if let self { TerminalStore.shared.focusIfWanted(self) } } }
    }
}

/// The Terminal tab: the open chat's shell.
struct DockTerminal: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = TerminalStore.shared

    var body: some View {
        let _ = store.version
        let key = TerminalStore.currentKey
        TerminalHost(key: key, folder: TerminalStore.currentFolder)
            .id(key)
            .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 4)
            .background(Color(nsColor: NSColor(name: nil) { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.082, alpha: 1) : .white
            }))
    }
}

/// Holds a chat's terminal view; the same view moves in when the tab shows again, so the shell keeps its screen.
struct TerminalHost: NSViewRepresentable {
    let key: String
    let folder: String

    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        attach(box)
        return box
    }

    func updateNSView(_ box: NSView, context: Context) { attach(box) }

    private func attach(_ box: NSView) {
        // SwiftUI can update an outgoing view while animating the tab away. It must never respawn a closed PTY.
        let m = AppModel.shared
        guard key == TerminalStore.currentKey, m.showDock, m.dockTab == .terminal, m.dockTabs.contains(.terminal) else { return }
        let t = TerminalStore.shared.view(for: key, folder: folder)
        guard t.superview !== box else { return }
        box.subviews.forEach { $0.removeFromSuperview() }
        t.removeFromSuperview()
        t.frame = box.bounds
        t.autoresizingMask = [.width, .height]
        box.addSubview(t)
    }
}

/// --terminal-test: Ctrl+` pressed for real (an event through the app's queue), a command run in the shell and its
/// output read back from the screen, the folder it started in, the keyboard in it, and Ctrl+` again hiding it.
enum TerminalTest {
    @MainActor static func run() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            let m = AppModel.shared
            if let s = m.sessions.roots.first(where: { !$0.side && !$0.isDraft && FileManager.default.fileExists(atPath: $0.cwd) }) {
                m.selection = .session(s.id)
            }
            try? await Task.sleep(for: .seconds(1))
            var ok = true
            func check(_ pass: Bool, _ name: String, _ detail: String = "") {
                print((pass ? "PASS  " : "FAIL  ") + name + (pass || detail.isEmpty ? "" : ": " + detail))
                ok = ok && pass
            }
            func pressCtrlBacktick() {
                guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }),
                      let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, characters: "`", charactersIgnoringModifiers: "`",
                                               isARepeat: false, keyCode: 50) else { return }
                NSApp.postEvent(e, atStart: false)
            }
            pressCtrlBacktick()
            try? await Task.sleep(for: .seconds(2.5))
            check(m.showDock && m.dockTab == .terminal, "Ctrl+` opens the Terminal tab")
            guard let v = TerminalStore.shared.currentView else { check(false, "a shell started"); exit(1) }
            check(v.window?.firstResponder === v, "the keyboard is in the terminal")
            v.send(txt: "echo cc-term-$((6*7)); pwd\r")
            try? await Task.sleep(for: .seconds(3))
            v.selectAll()
            let text = v.getSelection() ?? ""
            check(text.contains("cc-term-42"), "the shell runs a command", String(text.suffix(300)))
            let folder = TerminalStore.currentFolder
            check(text.contains((folder as NSString).lastPathComponent), "it starts in the chat's folder", folder)
            if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"], let w = v.window {
                Shots.capture(w, dir + "/terminal.png")
            }
            pressCtrlBacktick()
            try? await Task.sleep(for: .seconds(1))
            check(!m.showDock, "Ctrl+` again hides the panel")
            exit(ok ? 0 : 1)
        }
    }
}
