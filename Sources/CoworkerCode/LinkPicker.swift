import AppKit
import SwiftUI

/// A remembered browser applies to web links in chat. Explicit actions in a
/// context menu still open just that link, without changing the preference.
@MainActor
enum LinkPicker {
    enum Choice: String, CaseIterable {
        case integrated = "Integrated"
        case safari = "Safari"
        case chrome = "Chrome"

        @MainActor var app: Browsers.App? {
            guard self != .integrated else { return nil }
            let id = self == .safari ? "com.apple.Safari" : "com.google.Chrome"
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return Browsers.App(url: url, id: id)
        }
    }

    private static let key = "chatLinkBrowser"
    static var saved: Choice? {
        get { UserDefaults.standard.string(forKey: key).flatMap(Choice.init(rawValue:)) }
        set {
            if let newValue { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    private(set) static var current: NSPopover?
    static var instead: ((URL) -> Void)?

    @discardableResult
    static func choose(_ choice: Choice, for url: URL, remember: Bool) -> Bool {
        guard Browsers.isWeb(url) else { return false }
        let app = choice.app
        guard choice == .integrated || app != nil else { return false }
        if remember { saved = choice }
        if let app { Browsers.open(url, in: app) } else { Browsers.openBuiltIn(url) }
        return true
    }

    static func open(_ url: URL, from source: NSView? = nil, at rect: NSRect? = nil) {
        if let choice = saved {
            if choose(choice, for: url, remember: false) { return }
            saved = nil // The chosen browser was removed.
        }
        if let instead { instead(url); return }
        show(url, from: source, at: rect)
    }

    private static func show(_ url: URL, from source: NSView?, at rect: NSRect?) {
        guard let view = source ?? NSApp.currentEvent?.window?.contentView ?? NSApp.keyWindow?.contentView,
              let window = view.window else { SoundService.beep(); return }
        let at = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let anchor = rect ?? NSRect(x: at.x, y: at.y - 7, width: 1, height: 14)
        let visible = view.visibleRect
        let fallback = NSRect(x: visible.midX, y: visible.midY, width: 1, height: 1)
        current?.close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = false
        let panel = LinkChoices(url: url) { [weak pop] choice, remember in
            pop?.close()
            if !choose(choice, for: url, remember: remember) { SoundService.beep() }
        }
        let host = NSHostingController(rootView: panel)
        pop.contentViewController = host
        pop.contentSize = host.view.fittingSize
        current = pop
        pop.show(relativeTo: visible.intersects(anchor) ? anchor : fallback, of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
    }

    static func shots() -> [LookShots.Page] {
        [LookShots.Page(name: "choices", window: { current?.contentViewController?.view.window }) {
            guard let s = LookDemo.calendar else { return }
            s.items = [TItem(kind: .assistant, text: """
            | Website | Category |
            |---|---|
            | [Horizon](https://example.org) | Design |
            | [Docs](https://example.org/docs) and [News](https://example.org/news) | Reading |
            """)]
            AppModel.shared.selection = .session(s.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                func cell(_ v: NSView) -> CellLinks.V? {
                    if let c = v as? CellLinks.V, c.string == "Horizon", !c.visibleRect.isEmpty { return c }
                    return v.subviews.lazy.compactMap(cell).first
                }
                guard let c = NSApp.windows.compactMap(\.contentView).compactMap(cell).first else { return }
                show(URL(string: "https://example.org")!, from: c, at: c.bounds)
            }
        }]
    }
}

@MainActor
private struct LinkChoices: View {
    let url: URL
    let pick: (LinkPicker.Choice, Bool) -> Void
    @State private var remember = false
    @State private var hover: LinkPicker.Choice?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(url.host.map { "Open " + $0 + " in" } ?? "Open in").font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .help(url.absoluteString)
            ForEach(LinkPicker.Choice.allCases, id: \.self) { choice in
                let app = choice.app
                let available = choice == .integrated || app != nil
                Button { pick(choice, remember) } label: {
                    HStack(spacing: 8) {
                        if let app {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 17, height: 17)
                        } else {
                            Image(systemName: choice == .integrated ? "sidebar.right" : "globe").frame(width: 17)
                        }
                        Text(choice.rawValue)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).frame(height: 27)
                    .background(hover == choice && available ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!available)
                .help(available ? "Open in " + choice.rawValue : choice.rawValue + " is not installed")
                .onHover { if $0 { hover = choice } else if hover == choice { hover = nil } }
            }
            Divider().padding(.vertical, 3)
            Toggle("Remember my choice", isOn: $remember)
                .toggleStyle(.checkbox).controlSize(.small).padding(.horizontal, 8).padding(.bottom, 4)
                .help("For all chat links. Right-click a link to ask every time again.")
        }
        .font(.system(size: 13)).padding(6).frame(width: 184)
    }
}
