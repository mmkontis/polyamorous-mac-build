import SwiftUI

struct RootView: View {
    /// One for good: a new one each time told every view in the window that its surroundings had changed.
    private static let links = OpenURLAction { url in FileLinks.open(url) ? .handled : .systemAction }
    @EnvironmentObject var model: AppModel
    @AppStorage("sidebarWidth") private var savedWidth = RailView.panelWidth
    /// The list as wide as you made it, and never too narrow for the top line's buttons over it.
    private var sidebarWidth: CGFloat { max(savedWidth, leastWidth) }
    private var leastWidth: CGFloat { WindowTopBar.listLeast }
    @State private var peek = false                 // the hidden list panel shown over the page from the left edge
    @State private var peekHide: DispatchWorkItem?
    @State private var edgeWait: DispatchWorkItem?
    /// The pointer is on what came out. The edge under it tells that the pointer left it only afterwards.
    @State private var onPeek = false
    /// Where the top line's own buttons end, from the window's left edge (WindowTopBar): with the list hidden the
    /// page's title starts after them.
    @State private var barEnd: CGFloat = WindowTopBar.least - 14
    @ObservedObject private var look = Look.shared

    var body: some View {
        // The rail and the list at the left, under the top line (window buttons, the sidebar toggle, the arrows);
        // the page beside them reaches up to the window's top edge, as before the rail. The top line spanned the
        // whole window for a while, which left a wide empty band over the page (8 Dec 2026). With the list hidden
        // the page's own top line goes on over the rail to the window's left edge, so the window buttons stand on it
        // and no edge runs through them. (In two sheets with a gap the page then starts under the line, as before.)
        HStack(spacing: 0) {
            if model.showRail {
                RailView().modifier(OnInk()).padding(.top, WindowTopBar.height).transition(.move(edge: .leading).combined(with: .opacity))
            }
            panelArea
        }
        .animation(.snappy(duration: 0.2), value: model.showRail)
        .overlay(alignment: .topLeading) {
            if joined, !listShown, model.showRail {
                PageFill(chat: showsChat).frame(width: RailView.shownWidth, height: Self.overRail)
                    .overlay(alignment: .bottom) { Hairline() }
                    .allowsHitTesting(false).transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) {
            // With the list hidden it stands on the page.
            WindowTopBar(listShown: listShown) { barEnd = $0 }.modifier(OnInk(on: listShown || !joined))
                // From the left also while the list slides and the line is narrower than its buttons: centered they ran over the window's.
                .frame(width: listShown ? RailView.shownWidth + (model.sidebarDrag ?? sidebarWidth) : nil, height: WindowTopBar.height, alignment: .leading)
                .frame(maxWidth: listShown ? nil : .infinity, alignment: .leading)
        }
        // A chat that is done while you are in another one (DoneToasts.swift).
        .overlay(alignment: .topTrailing) { DoneToastStack() }
        // The window's own see-through sidebar material behind the rail and the list, one surface as before the rail
        // came (a solid black rail and a dark list beside it read as two heavy blocks, 8 Dec 2026), with the open
        // chat's project color washed over it.
        .background {
            ZStack {
                SidebarBackdrop(fullScreen: model.fullScreen, width: joined ? RailView.shownWidth + sidebarWidth : nil)
                if look.projectColor, !look.behind.tinted { projectTint }
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea(.container, edges: .top)
        // Links in SwiftUI text: files to the side panel (FileLinks), the web to the browser.
        .environment(\.openURL, Self.links)
        .toolbar(.hidden, for: .windowToolbar)
        .onAppear { ChatWindows.shared.restore() }
        .sheet(isPresented: $model.showAddAccount) { AddAccountSheet() }
        // Icon and Color… for a project (ProjectStyle.swift), from its menus on the rail and in the Chats list.
        .sheet(isPresented: Binding(get: { model.iconPickerFor != nil }, set: { if !$0 { model.iconPickerFor = nil } })) {
            if let id = model.iconPickerFor {
                ProjectIconPicker(workspaceId: id) { model.iconPickerFor = nil }.environmentObject(model.workspaces)
            }
        }
        .overlay(alignment: .topLeading) { edgePeek }
        .overlay {
            if model.showSearch { SearchPalette().transition(.opacity) }
        }
        .animation(.snappy(duration: 0.15), value: model.showSearch)
        .overlay {
            if model.bugMode {
                RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.red.opacity(0.45), lineWidth: 2)
                    .ignoresSafeArea().allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.bugMode)
        .overlay {
            if model.quitConfirm { QuitConfirmCard().transition(.scale(scale: 0.96).combined(with: .opacity)) }
        }
        .background { OnboardingGate() }   // first run: keeps this window back while the wizard's own window runs (Onboarding.swift)
        .animation(.snappy(duration: 0.18), value: peek)
        .animation(.snappy(duration: 0.18), value: model.railOut)
        .onChange(of: model.showSidebar) { _, _ in peek = false; model.railOut = false }
        // Gone from under the pointer, they don't tell that it left.
        .onChange(of: peek || model.railOut) { _, out in if !out { onPeek = false } }
        .onAppear { DockSwipe.shared.install(); BugClicks.shared.install(); FocusOnClick.install(); CrossSelect.shared.install(); FullArtifactEsc.install() }
    }

    /// The list panel and the page, on the panel's color with its top-left corner rounded. The list slides: its
    /// width follows two fingers swiped from its edge (DockSwipe), then springs open or closed; the page keeps its
    /// full width and is uncovered from the left.
    var panelArea: some View {
        HStack(spacing: 0) {
            let shown = model.sidebarDrag ?? (model.showSidebar ? sidebarWidth : 0)
            if model.showSidebar || model.sidebarDrag != nil || shown > 0 {
                SidebarView()
                    // The projects that came out at the edge stand beside it, and the page stays where it is.
                    .padding(.leading, model.railOut && model.showSidebar ? RailView.width : 0)
                    .modifier(OnInk())
                    .padding(.top, WindowTopBar.height)
                    .frame(width: sidebarWidth)
                    .frame(width: shown, alignment: .trailing)
                    .clipped()
                    .overlay(alignment: .trailing) {
                        if model.showSidebar && model.sidebarDrag == nil {
                            ResizeHandle(value: Binding(get: { sidebarWidth }, set: { savedWidth = $0 }), range: leastWidth...380, grows: .trailing, width: joined ? 9 : 8, onLine: joined).modifier(OnInk()).offset(x: 4)
                        }
                    }
                    // Over the page, which would take the half of the handle that lies on it.
                    .zIndex(joined ? 1 : 0)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            // The same view whether the list shows or not (only its padding changes), so hiding the list never
            // builds the open chat again.
            // One sheet up to the window's edges (24 Dec 2026). In two sheets with a gap there is a margin around them,
            // but none at the top in full screen: right under the menu bar's black band it read as a gap (11 Dec 2026).
            // The page's title keeps clear of the top line's buttons, also while the list slides away from under them.
            MainPanels(left: joined ? max(0, barEnd + 12 - RailView.shownWidth - shown) : 0)
                .padding([.bottom, .trailing], joined ? 0 : MainPanels.margin)
                .padding(.top, joined ? 0 : listShown ? (model.fullScreen ? 0 : MainPanels.margin) : WindowTopBar.height)
                .padding(.leading, joined || model.showSidebar ? 0 : MainPanels.margin)
                // Where the sheet meets the sidebar: on the sidebar's gray, where a line on the page would not show.
                .overlay(alignment: .leading) {
                    if joined, listShown || model.showRail {
                        Hairline(vertical: true).padding(.top, listShown ? 0 : Self.overRail).offset(x: -1).allowsHitTesting(false)
                    }
                }
        }
    }

    /// How far down the page's top line reaches over the rail while the list is hidden: under the window buttons, over
    /// the rail's first icon.
    static let overRail: CGFloat = 34

    /// The chat and the side panel are one sheet (Look.divide).
    var joined: Bool { look.divide.joined }

    /// The open page is a chat (or a fan-out's), whose page is drawn a touch lighter in dark than the others.
    var showsChat: Bool {
        if model.fullArtifact != nil { return false }
        switch model.selection {
        case .session, .fan: return true
        default: return false
        }
    }

    /// The list is open, or being swiped open or closed.
    var listShown: Bool { model.showSidebar || model.sidebarDrag != nil }

    @EnvironmentObject var workspaces: WorkspaceStore
    @Environment(\.colorScheme) private var scheme

    /// The open session's project color, or none ("black" keeps the window as it is).
    var projectTint: some View {
        let color = model.selectedSession.flatMap { workspaces.workspace(of: $0) }?.color.flatMap(ProjectColor.init(rawValue:))
        let c: Color = (color == nil || color == .black) ? .clear : color!.color
        return c.opacity(scheme == .dark ? 0.22 : 0.14).animation(.easeInOut(duration: 0.25), value: color)
    }

    /// With the list hidden, the pointer at the window's left edge or at the rail's right edge brings it over the
    /// page, beside the rail; it hides again a moment after the pointer leaves it (Esc hides it at once).
    /// Hidden projects come out the same way (RailWay.edge): the list makes room for them, or comes with them when it is hidden too.
    @ViewBuilder var edgePeek: some View {
        let away = !model.showSidebar && model.sidebarDrag == nil
        if away || model.railHides {
            let list = away && (peek || model.railOut || WindowShots.on("peek")), rail = model.railHides && (list || model.railOut)
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    // Left again without coming onto the list, as on the way out of the window, it goes away too.
                    Color.white.opacity(0.001).frame(width: 4).onHover(perform: atEdge)
                    if away {
                        Color.clear.frame(width: max(0, RailView.shownWidth - 4)).allowsHitTesting(false)
                        Color.white.opacity(0.001).frame(width: MainPanels.margin).onHover { $0 ? showPeek() : hidePeekSoon() }
                    }
                }
                .frame(maxHeight: .infinity)
                .padding(.top, WindowTopBar.height)
                if rail, !away {
                    // On the sidebar's own ground, as if they were kept.
                    RailView().modifier(OnInk()).padding(.top, WindowTopBar.height)
                        .onHover { inside in onPeek = inside; if inside { peekHide?.cancel() } else { hidePeekSoon() } }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                if list {
                    HStack(spacing: 0) {
                        if rail { RailView().padding(.top, 8) }
                        SidebarView().frame(width: sidebarWidth)
                    }
                        .modifier(OnInk())
                        .frame(maxHeight: .infinity)
                        .background {
                            // What the list stands on when it is out. The system's material turns blue here.
                            if look.behind == .system { ZStack { Theme.canvas.opacity(0.6); VisualEffect(material: .sidebar, within: true) } } else { SidebarGround() }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Theme.panelRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.panelRadius, style: .continuous).strokeBorder(Theme.line))
                        .shadow(color: .black.opacity(0.25), radius: 18, x: 4)
                        .padding(.top, WindowTopBar.height).padding(.bottom, 6).padding(.leading, RailView.shownWidth)
                        .onHover { inside in onPeek = inside; if inside { peekHide?.cancel() } else { hidePeekSoon() } }
                        .onExitCommand { peek = false; model.railOut = false }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .ignoresSafeArea()
        }
    }

    /// The pointer only passing over the edge, on its way out of the window, brings nothing out.
    func atEdge(_ inside: Bool) {
        edgeWait?.cancel()
        guard inside else { hidePeekSoon(); return }
        let w = DispatchWorkItem { showPeek() }
        edgeWait = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: w)
    }

    func showPeek() {
        peekHide?.cancel()
        if !model.showSidebar { peek = true }
        if model.railHides { model.railOut = true }
    }

    func hidePeekSoon() {
        peekHide?.cancel()
        let w = DispatchWorkItem {
            if onPeek { return }
            if Self.opened || NSEvent.pressedMouseButtons != 0 { hidePeekSoon() } else { peek = false; model.railOut = false }
        }
        peekHide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    /// A menu, a drop-down or a sheet is open. Opened from the list it is a window of its own with the pointer on it, and it
    /// went away with the list under it, the switcher of projects first of all.
    static var opened: Bool {
        FloatingMenu.shared.visible || RunLoop.main.currentMode == .eventTracking
            || NSApp.windows.contains { $0.isVisible && ($0.attachedSheet != nil || NSStringFromClass(type(of: $0)).contains("Popover")) }
    }
}

/// The page and, when open, the side panel: one sheet with a hairline between them, or (Look.divide .apart) two rounded
/// panels with no border, on the list panel's color.
struct MainPanels: View {
    /// The gap around two panels, inside the window (the mockup's 6 pt).
    static let margin: CGFloat = 6
    /// The least room the page keeps beside the panel, and the narrowest the panel gets for it.
    static let pageLeast: CGFloat = 360, panelLeast: CGFloat = 280
    /// What the window's own buttons take from the page's top line while the list is hidden.
    var left: CGFloat = 0
    @EnvironmentObject var model: AppModel
    @AppStorage("dockWidth") private var dockWidth = 400.0
    @ObservedObject private var look = Look.shared

    /// The panel as wide as you made it, less in a window too narrow for that and the page.
    static func panel(_ wanted: Double, in all: CGFloat) -> CGFloat { max(min(CGFloat(wanted), panelLeast), min(CGFloat(wanted), all - pageLeast)) }

    var body: some View {
        let joined = look.divide.joined
        GeometryReader { all in
            let width = joined ? Self.panel(dockWidth, in: all.size.width) : dockWidth
            HStack(spacing: joined ? 0 : 8) {
                // The window and the two sidebars determine the viewport. Measuring a chat cannot resize it.
                GeometryReader { viewport in
                    DetailView()
                        // A page's title starts under the top line; what scrolls goes on under it to the window's edge.
                        .safeAreaPadding(.top, joined && scrollingPage ? 16 : 0)
                        // A page that can't get as narrow as this is cut at its end, not at both sides.
                        .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
                }
                    .background(Theme.canvas)
                    .overlay(alignment: .top) { if joined && scrollingPage { PageFade() } }
                    // A full-size artifact covers the page only: the sidebar and the side panel stay.
                    .overlay {
                        if let ref = model.fullArtifact {
                            ArtifactFullView(ref: ref).transition(.opacity.combined(with: .scale(scale: 0.98)))
                        }
                    }
                    .animation(.snappy(duration: 0.2), value: model.fullArtifact?.path)
                    .environment(\.topLineRoom, TopLineRoom(left: left, right: model.showDock ? 0 : SidePanelButton.room))
                    .clipShape(RoundedRectangle(cornerRadius: joined ? 0 : Theme.panelRadius, style: .continuous))
                    .shadow(color: .black.opacity(joined ? 0 : 0.05), radius: 0.5, y: 0.5)
                if model.showDock {
                    SideDock()
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                        .background(PanelFill())
                        .clipShape(RoundedRectangle(cornerRadius: joined ? 0 : Theme.panelRadius, style: .continuous))
                        .shadow(color: .black.opacity(joined ? 0 : 0.05), radius: 0.5, y: 0.5)
                        .overlay(alignment: .leading) { if joined { Hairline(vertical: true).allowsHitTesting(false) } }
                        // The handle: four points either side of the hairline, or the whole gap between two panels (the
                        // tinted line), not the panel's edge.
                        .overlay(alignment: .leading) {
                            ResizeHandle(value: Binding(get: { Double(width) }, set: { dockWidth = $0 }), range: 300...760, grows: .leading,
                                         width: joined ? 9 : 12, onLine: joined).modifier(OnInk(on: !joined)).offset(x: joined ? -4 : -10)
                        }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: model.showDock)
        }
        .overlay(alignment: .topTrailing) { SidePanelButton() }
    }

    /// Accounts, Jobs and the other pages: one long page that scrolls, under a title of its own. A chat has its title on
    /// the top line itself, and a fan-out a line that doesn't scroll.
    var scrollingPage: Bool {
        switch model.selection {
        case .session, .fan: return false
        default: return true
        }
    }
}

/// A thin invisible strip on a panel's edge that resizes it by dragging.
struct ResizeHandle: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var grows: HorizontalEdge
    var width: CGFloat = 8
    /// It lies on a hairline, which gets darker under the pointer.
    var onLine = false
    @State private var start: Double?
    @State private var hovering = false

    var body: some View {
        // A faint line under the pointer shows where it grabs.
        let held = hovering || start != nil
        Rectangle().fill(held ? (onLine ? Theme.lineHeld : Color.primary.opacity(0.12)) : Color.primary.opacity(0.001))
            .frame(width: !held ? width : onLine ? 1 : 3)
            .frame(width: width)
            // Up on the window's top line too, where a pull would move the window.
            .background(OwnPulls())
            .background(ResizeCursor(on: held))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .modifier(ResizePointer())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { g in
                        let base = start ?? value
                        if start == nil { start = value }
                        let delta = grows == .trailing ? g.translation.width : -g.translation.width
                        value = min(range.upperBound, max(range.lowerBound, base + delta))
                    }
                    .onEnded { _ in start = nil }
            )
    }
}

/// The two arrows over a panel's edge, kept there while `on`. Setting them once as the pointer came in did not last: with every
/// move the window, the text and the web pages beside the edge set their own cursor again, so they showed only during a pull.
struct ResizeCursor: NSViewRepresentable {
    var on: Bool

    static let cursor: NSCursor = { if #available(macOS 15.0, *) { return .columnResize } else { return .resizeLeftRight } }()

    final class V: NSView {
        var on = false {
            didSet {
                if on != oldValue { window?.invalidateCursorRects(for: self) }
                if on { hold() } else if oldValue { NSCursor.arrow.set() }
            }
        }
        /// Now, and once more after everything else that hears of the same move.
        func hold() {
            guard on else { return }
            ResizeCursor.cursor.set()
            DispatchQueue.main.async { [weak self] in if self?.on == true { ResizeCursor.cursor.set() } }
        }
        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self))
            super.updateTrackingAreas()
        }
        override func mouseMoved(with event: NSEvent) { hold() }
        override func cursorUpdate(with event: NSEvent) { hold() }
        /// A web page leaves the cursor alone where the window has a rectangle for it.
        override func resetCursorRects() { if on { addCursorRect(bounds, cursor: ResizeCursor.cursor) } }
        /// The mouse goes past it, to the pull.
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) { v.on = on }
    static func dismantleNSView(_ v: V, coordinator: ()) { v.on = false }
}

/// The same for SwiftUI, which has a say of its own in the cursor since macOS 15.
private struct ResizePointer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.pointerStyle(.columnResize) } else { content }
    }
}

/// The window's top line, beside the window buttons and over the rail: hide the list panel, back, forward.
struct WindowTopBar: View {
    static let height: CGFloat = 38
    /// The window buttons' own line, from the window's top edge: 32 points since macOS 26, 28 before. Its middle is the
    /// middle of everything on the top line, from these buttons to a chat's title and the side panel's tabs.
    static let line = NSWindow.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled, .closable]).height - 400
    /// The narrowest it gets: the window's buttons, its own three, the bug inbox where there is one, and Bug Mode's while it is on.
    static var least: CGFloat { 180 + (AdminState.shared.hasKey ? 30 : 0) + (AppModel.shared.bugMode ? 30 : 0) }
    /// The narrowest the list under it gets, beside the projects or without them.
    static var listLeast: CGFloat { max(AppModel.shared.showRail ? 200 : 210, least - RailView.shownWidth) }
    /// The list is out: the line is as wide as the rail and the list, and full screen puts Back and Forward at its end.
    var listShown = true
    /// Told where the last button ends while the list is hidden: the page's title starts after it.
    var ends: (CGFloat) -> Void = { _ in }
    @EnvironmentObject var model: AppModel

    var body: some View {
        // Centered on the window buttons' line, as in the Claude app, and always right of
        // them. In full screen they are hidden until the pointer reaches the top, then slide down over this line for
        // as long as the pointer stays up there (8 Dec 2026). With them gone, the list button moves left over the icon
        // rail and Back and Forward to the list's right end, as in Codex (Minas, 11 Dec 2026).
        let full = model.fullScreen
        HStack(spacing: 2) {
            if full {
                Color.clear.frame(width: model.showRail ? (RailView.width - 28) / 2 : 10)
            } else {
                Color.clear.frame(width: 76)
            }
            // The list alone. The projects had a button of their own beside it, which was hard to tell from this one (Minas, 25 Dec
            // 2026: "those two top left buttons are confusing … there is a pin on the bottom, so remove that from top"): RailKeep.
            TopBarButton(symbol: "sidebar.left", help: model.showSidebar ? "Hide the left sidebar (⌃B)" : "Show the left sidebar (⌃B)") {
                withAnimation(.snappy(duration: 0.2)) { model.showSidebar.toggle() }
            }
            // At the list's right end whenever the list shows (full screen, 11 Dec; windows too, A/B vote 12 Dec 2026).
            if listShown { Spacer(minLength: 4) }
            TopBarButton(symbol: "chevron.left", help: "Back (⌘[)") { model.goBack() }.disabled(!model.canBack)
            TopBarButton(symbol: "chevron.right", help: "Forward (⌘])") { model.goForward() }.disabled(!model.canForward)
            AdminInboxButton()      // the bug inbox, only on a copy holding the admin key (AdminInbox.swift)
            // Bug Mode lives in the View menu (⌃⌘B); while it is on the window has a red edge, and this turns it off. (Its two words
            // had no room left on this line.)
            if model.bugMode {
                TopBarButton(symbol: "ladybug.fill", tint: .red, help: "Bug Mode is on: right-click anything to report it. Click or press ⌃⌘B to turn it off.") { model.bugMode = false }
            }
        }
        .padding(.trailing, listShown ? 8 : 0)
        .frame(height: Self.line)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in if !listShown { ends(w) } }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { model.fullScreen = NSApp.windows.contains { $0.styleMask.contains(.fullScreen) } }
    }
}

struct TopBarButton: View {
    var symbol: String
    var tint: Color? = nil
    var help: String
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering && enabled ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? (tint ?? Color.secondary) : Color.secondary.opacity(0.4))
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The window's own material behind the sidebar and around the panels.
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var within = false          // blur what's under it in the window (a floating panel), not the desktop
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = within ? .withinWindow : .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

struct DetailView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    @ObservedObject private var out = ChatWindows.shared

    var body: some View {
        // A new page shows at once: no crossfade that lets the old page show through (when the switch happens
        // inside an animation, such as closing Search).
        page.transaction(value: model.selection) { $0.animation = nil }
    }

    @ViewBuilder var page: some View {
        switch model.selection {
        case .accounts, .none:
            AccountsView()
        case .analytics: UsageView()
        case .settings(let t): SettingsPage(tab: t)
        case .apps: LibraryView(tab: .apps)
        case .skills:
            LibraryView(tab: .skills)
        case .mcps:
            LibraryView(tab: .mcps)
        case .plugins:
            LibraryView(tab: .plugins)
        case .jobs:
            JobsView()
        case .workspaces:
            WorkspacesView()
        case .needsYou:
            NeedsYouView()
        case .session(let id):
            if out.open.contains(id) {
                ChatElsewhere(id: id)
            } else if let s = sessions.session(id) {
                SessionView(session: s).id(s.id)
            } else {
                EmptyHint(symbol: "bubble.left.and.text.bubble.right", title: "Chat not found", detail: "It may have been deleted.")
            }
        case .fan(let id):
            CompareView(groupId: id).id(id)
        case .roadmap(let id):
            RoadmapView(project: id).id(id)
        }
    }
}

/// The list panel beside the rail: the page the rail picked, with the account strip at its foot.
struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var skills: SkillStore
    @EnvironmentObject var mcps: MCPStore
    @ObservedObject private var look = Look.shared

    var body: some View {
        let slim = look.bar != .full
        VStack(spacing: 0) {
            Group {
                switch model.railPage {
                // The Assistant is never a page: a click on it opens its thread.
                // Another bar draws every row again: they are kept as long as what they show is the same.
                case .chats, .assistant: ChatsList(focusId: model.projectFocus, assistantOpen: model.isAssistantOpen, slim: slim, rail: model.showRail).id(look.bar)
                case .needsYou: if slim { SlimNeedsYou() } else { NeedsYouList() }
                case .jobs: if slim { SlimJobs() } else { JobsList() }
                case .library: if slim { SlimLibrary() } else { LibraryList() }
                case .activity: if slim { SlimActivity() } else { ActivityList() }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            if slim {
                // With the projects hidden, what stands under them is here: your icon, a new version's button and the pages.
                if Look.column { ColumnFoot(rail: model.showRail) } else {
                    UploadStrip(below: 4).padding(.horizontal, Slim.side)
                    if !model.showRail { SlimFoot() }
                }
            } else {
            // The foot: one line where the list ends, then a new version's row when there is one (Updater.swift), then
            // the account strip right under it.
            Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 16)
            // With the projects hidden the pages stand here: they were on their column only.
            if !model.showRail { RailPagesAcross().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.top, 5) }
            UpdateCard().padding(.leading, 18).padding(.trailing, 12).padding(.top, 2)
            UploadStrip(above: 4).padding(.horizontal, 8)
            AccountStrip(chat: model.selectedSession).padding(.horizontal, 8).padding(.top, 5).padding(.bottom, 8)
            }
        }
        // The slim list's head is level with the rail's first icon; floating over the page it keeps off its own edge.
        .padding(.top, !slim ? 10 : model.showSidebar || model.sidebarDrag != nil ? 2 : 8)
        .task {
            if skills.skills.isEmpty { await skills.refresh() }
            if mcps.servers.isEmpty { await mcps.refresh() }
        }
    }
}

/// Chats: the Assistant, pinned chats, each project with its sessions and sub-sessions, other folders, Add project.
struct ChatsList: View {
    /// The project shown alone and whether the Assistant is the open page, handed in: the list listened to the whole
    /// app and worked itself out again on every page change.
    let focusId: UUID?
    let assistantOpen: Bool
    /// The slim list (SlimList.swift), and whether the rail stands beside it.
    var slim = false
    var rail = true
    private var model: AppModel { AppModel.shared }
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var jobs: JobStore
    /// A project's first item brings its line at once (Roadmap.swift).
    @ObservedObject private var roads = RoadmapStore.shared
    @EnvironmentObject var workspaces: WorkspaceStore
    @State private var editingAssistant = false
    /// The Archived section at the list's foot, open or closed.
    @AppStorage("showArchived") private var showArchived = false
    @AppStorage(NavOrder.key) private var navRaw = ""
    @AppStorage(NavPlaces.listKey) private var listRaw = ""
    @AppStorage(RailUnpinned.key) private var unpinnedRaw = ""
    @AppStorage(SlimPlaces.key) private var slimRaw = ""
    @ObservedObject private var drag = NavDragState.shared
    @ObservedObject private var order = SidebarOrder.shared
    @ObservedObject private var marks = RowMarks.shared
    @ObservedObject private var fold = ColumnFold.shared
    @ObservedObject private var done = FinishedChats.shared

    var places: NavPlaces { NavPlaces(navRaw: navRaw, listRaw: listRaw) }

    func setPlaces(_ p: (nav: String, list: String)) {
        withAnimation(.snappy(duration: 0.2)) { navRaw = p.nav; listRaw = p.list }
    }

    /// The project shown alone (its rail icon, RailProjects.swift), nil for all of them.
    var focus: Workspace? {
        focusId.flatMap { id in workspaces.workspaces.first { $0.id == id && !$0.isAssistant } }
    }

    var body: some View {
        let focus = self.focus
        // Each project's chats, sorted into projects once: every section went through all the chats again.
        let mine = Dictionary(grouping: sessions.roots.filter { !$0.side && !$0.pinned && !$0.isDraft && $0.archivedAt == nil },
                              by: { workspaces.workspace(of: $0)?.id })
        func roots(in w: Workspace) -> [AgentSession] {
            order.arrange((mine[w.id] ?? []).filter { !jobs.owns($0) }, key: "w:" + w.id.uuidString)
        }
        let under = SidebarLines(sessions, order)
        return Group {
        if slim {
            let places = SlimPlaces.read(slimRaw, nav: navRaw, list: listRaw, unpinned: unpinnedRaw)
            let moving = drag.dragging.flatMap { $0 != .chats && !places.list.contains($0) ? $0 : nil }
            let other = focus != nil ? [] : order.arrange((mine[nil] ?? []).filter { !jobs.owns($0) }, key: "other")
            let listing = SlimListing(sessions: sessions, workspaces: workspaces, order: order, focus: focus, places: places, assistantOpen: assistantOpen, rail: rail, showArchived: showArchived)
            SlimRows(focus: focus, entries: listing.rows(roots: roots(in:), other: other, under: under, moving: moving), logo: !rail)
        } else {
        VStack(spacing: 0) {
            // As in Codex (Minas, 11 Dec 2026, docs/sidebar-codex A): the project shown, or Chats, in large type with
            // ⌄ to switch; sort and search at its right. New session and the Assistant are the list's first rows.
            ChatsHead(focus: focus)
            // No List selection: macOS paints it in the accent blue whatever the tint. Rows set model.selection on
            // click and draw their own gray (SidebarPick).
            List {
                // The top rows: the Assistant and any page dragged here from the rail, in their order. A rail icon
                // dropped on a row lands above or below it (the blue line shows where); a row dragged onto the rail
                // goes back there.
                let top = places
                let moving = drag.dragging.flatMap { $0 != .chats && !top.list.contains($0) ? $0 : nil }
                Section {
                    // The first row, as Codex's New chat: a new session in the project shown (⌘N).
                    NewSessionRow(focus: focus)
                    ForEach(top.list, id: \.self) { item in listRow(item) }
                    if let m = moving {
                        // While a rail icon is dragged: a row to drop it on (at the end), also when the list
                        // holds none yet.
                        Label("Drop here to keep \(m.title) in the list", systemImage: m.symbol)
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity, minHeight: SidebarPick.rowHeight, alignment: .leading)
                            .padding(.leading, 4)
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
                            .onDrop(of: [.text], delegate: NavEndDrop(dragging: $drag.dragging) { item in
                                setPlaces(NavPlaces.toList(item, before: nil, after: false, navRaw: navRaw, listRaw: listRaw))
                            })
                            .transition(.opacity)
                    }
                }
                // What is done, of every project or only of the one shown (Finished.swift).
                let ended = done.list(sessions.roots, in: focus), own = focus != nil && done.here, here = done.folded ? [] : Set(ended.chats.map(\.id))
                let left = { (list: [AgentSession]) in here.isEmpty ? list : list.filter { !here.contains($0.id) } }
                if !ended.chats.isEmpty || ended.elsewhere {
                    Section {
                        if !done.folded {
                            ForEach(under.lines(ended.chats).map { l in var l = l; l.done = true; l.own = own; return l }) { Self.row($0) }
                            if ended.more > 0 || done.all && ended.chats.count > FinishedChats.most {
                                Text(ended.more > 0 ? "Show \(ended.more) more" : "Show less").foregroundStyle(Theme.text2).sidebarAction { done.toggleAll() }
                            }
                        }
                    } header: {
                        FinishedName(open: !done.folded, unread: ended.chats.count(where: FinishedChats.isNew), read: ended.chats.count(where: FinishedChats.isRead), only: focus == nil ? nil : own, full: true)
                    }
                    .collapsible(false)
                }
                // Pinned sessions first, from any project (each shows its own sub-sessions under it); one project
                // shown alone keeps only its own.
                let pinned = focus.map { f in sessions.pinned.filter { workspaces.workspace(of: $0)?.id == f.id } } ?? sessions.pinned
                if !pinned.isEmpty {
                    Section {
                        ForEach(under.lines(pinned)) { Self.row($0) }
                    } header: {
                        Text("Pinned").foregroundStyle(Theme.text3)
                    }
                    .collapsible(false)
                }
                if let focus {
                    // Shown alone (11 Dec 2026, docs/sidebar-codex A): what is working, then the rest, under the head
                    // that names the project. Working holds still under the pointer, as the order does.
                    let key = "w:" + focus.id.uuidString
                    let every = roots(in: focus), list = left(every)
                    let busy = order.working(list, key: key)
                    let working = list.filter { busy.contains($0.id) }
                    let rest = list.filter { !busy.contains($0.id) }
                    Section { staff(focus, under) }.collapsible(false)
                    let fresh = order.unread(rest, key: key)
                    if !fresh.isEmpty {
                        Section {
                            ForEach(under.lines(rest.filter { fresh.contains($0.id) }, key: key)) { Self.row($0) }
                        } header: {
                            Text("Unread").foregroundStyle(Theme.text3)
                        }
                        .collapsible(false)
                    }
                    if !working.isEmpty {
                        Section {
                            ForEach(under.lines(working, key: key)) { Self.row($0) }
                        } header: {
                            Text("Working").foregroundStyle(Theme.text3)
                        }
                        .collapsible(false)
                    }
                    let old = rest.filter { !fresh.contains($0.id) }
                    let open = !fold.recentHidden.contains(focus.id)
                    let shown = open ? old : old.filter(ColumnFold.stays)
                    Section {
                        // No chats yet: three ways to start (A/B vote, 12 Dec 2026).
                        if every.isEmpty { StarterRows(workspace: focus) }
                        ForEach(under.lines(shown, key: key)) { Self.row($0) }
                    } header: {
                        if !old.isEmpty { RecentName(project: focus, open: open, hidden: old.count - shown.count, unread: !open && RecentName.unread(old, order), full: true) }
                    }
                    .collapsible(false)
                }
                // One section per project, each folded by its chevron and reordered by dragging its header.
                ForEach(workspaces.workspaces.filter { !$0.isAssistant && !$0.isArchived && focus == nil }) { w in
                    Section {
                        // While a project is dragged to a new place only that one folds; the others keep their chats.
                        // Shown alone, it is never folded.
                        if (!w.collapsed || focus != nil) && workspaces.dragging != w.id {
                            let every = roots(in: w), list = left(every)
                            staff(w, under)
                            if every.isEmpty {
                                Text("No chats yet").foregroundStyle(Theme.text3).font(.callout)
                                    .selectionDisabled()
                            }
                            ForEach(under.lines(list, key: "w:" + w.id.uuidString)) { Self.row($0) }
                        } else if workspaces.dragging != w.id {
                            // Folded: its working chats still show, under the chats that started them.
                            let live = (jobs.employees(in: w).compactMap(jobs.thread).filter { !$0.pinned && $0.archivedAt == nil } + left(roots(in: w))).filter { Working.isWorking($0) || order.workingBelow($0.id) > 0 }
                            ForEach(under.lines(live, key: "w:" + w.id.uuidString, onlyWorking: true)) { Self.row($0) }
                        }
                    } header: {
                        WorkspaceHeader(workspace: w).foregroundStyle(Theme.text2)
                    }
                    // Our header folds it; the sidebar's own hover chevron made a second one.
                    .collapsible(false)
                }
                let other = focus != nil ? [] : left(order.arrange((mine[nil] ?? []).filter { !jobs.owns($0) }, key: "other"))
                if !other.isEmpty {
                    Section {
                        ForEach(under.lines(other, key: "other")) { Self.row($0) }
                    } header: {
                        Text("Other folders").foregroundStyle(Theme.text3)
                    }
                }
                // Archived projects and chats (11 Dec 2026), closed until opened; right-click brings one back.
                let archivedProjects = focus == nil ? workspaces.workspaces.filter { $0.isArchived && !$0.isAssistant } : []
                let archivedChats = sessions.archived.filter { s in focus == nil || workspaces.workspace(of: s)?.id == focus?.id }
                if !archivedProjects.isEmpty || !archivedChats.isEmpty {
                    Section {
                        if showArchived {
                            ForEach(archivedProjects) { w in ArchivedProjectRow(workspace: w) }
                            ForEach(under.lines(archivedChats)) { Self.row($0) }
                        }
                    } header: {
                        Button { showArchived.toggle() } label: {
                            HStack(spacing: 5) {
                                Text("Archived")
                                Text("\(archivedProjects.count + archivedChats.count)").monospacedDigit().foregroundStyle(Theme.text3)
                                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                                    .rotationEffect(.degrees(showArchived ? 90 : 0))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.text3)
                        .help(showArchived ? "Hide archived projects and chats" : "Show archived projects and chats")
                    }
                    .collapsible(false)
                }
                if focus == nil {
                    Section { AddWorkspaceRow().selectionDisabled() }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            // The A3 text color: the sidebar list's own vibrant label color reads as a dim gray on the solid panel.
            .foregroundStyle(Theme.text1)
            // Recent Activity holds still while the pointer is over the list (SidebarOrder).
            .onHover { order.setHovering($0); if !$0 { SlimPointer.entered.send(nil) } }
        }
        .sheet(isPresented: $editingAssistant) {
            if let w = workspaces.assistant { WorkspaceEditor(workspace: w).modifier(AsWindow()) }
        }
        }
        }
    }

    /// A row of the list with what is behind it. The background is given here, where the list takes its rows: set from
    /// inside the row it never arrived.
    /// Who keeps an eye on the project, over its chats, or the way to somebody (Employees.swift).
    @ViewBuilder private func staff(_ w: Workspace, _ under: SidebarLines) -> some View {
        let all = jobs.employees(in: w).compactMap(jobs.thread).filter { !$0.pinned && $0.archivedAt == nil }
        if let r = RoadmapStore.shared.maps[w.id], !r.items.isEmpty {
            Label("\(r.line.title)  \(r.line.count)", systemImage: SlimRoadmap.sign).foregroundStyle(Theme.text2).sidebarAction { RoadmapView.show(w.id) }.help("The work ahead in \(w.name)")
        }
        if all.isEmpty {
            Label("New employee", systemImage: SlimHire.sign).foregroundStyle(Theme.text2).sidebarAction { HireDesk.shared.open(w) }.help(SlimHire.help)
        }
        ForEach(under.lines(all)) { Self.row($0) }
    }

    static func row(_ l: SidebarLine) -> some View {
        SidebarLineRow(line: l).equatable()
            .listRowBackground(SidebarFill(item: l.item, guide: l.depth > 0 ? SidebarGuide(depth: l.depth, runs: l.runs) : nil))
    }

    /// One of the top rows: the Assistant, or a page moved here from the rail. A click does what its rail icon does.
    @ViewBuilder func listRow(_ item: NavItem) -> some View {
        let isAssistant = item == .assistant
        let selected = isAssistant ? assistantOpen : false
        NavRow(title: item.title, symbol: item.symbol, selected: selected) {
            if item == .needsYou { NeedsYouBadge() }
        }
        .sidebarAction(selected: selected) { RailView.pick(item, model: model) }
        .help(isAssistant ? "One thread for anything that is not a project: questions, research, writing, jobs (⌘0). Drag it onto the icon rail to keep it there."
                          : item.help + ". Drag it onto the icon rail to put it back there.")
        .opacity(drag.dragging == item ? 0.45 : 1)
        .overlay(alignment: drag.spot?.after == true ? .bottom : .top) {
            if drag.spot?.target == item {
                Capsule().fill(Theme.accent).frame(height: 2).offset(y: drag.spot?.after == true ? 4 : -4).allowsHitTesting(false)
            }
        }
        .onDrag {
            drag.begin(item)
            return NSItemProvider(object: (NavDrop.prefix + item.rawValue) as NSString)
        } preview: {
            Label(item.title, systemImage: item.symbol).padding(.horizontal, 10).padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
        }
        .onDrop(of: [.text], delegate: NavDrop(target: item, height: SidebarPick.rowHeight, dragging: $drag.dragging, spot: $drag.spot) { moved, at in
            guard moved != .chats else { return }
            setPlaces(NavPlaces.toList(moved, before: at.target, after: at.after, navRaw: navRaw, listRaw: listRaw))
        })
        .contextMenu {
            if isAssistant {
                Button("Open") { model.openAssistant() }
                Button("Start Over in a New Thread") { model.newAssistantThread() }
                Divider()
                Button("Instructions…") { editingAssistant = true }
                if let w = workspaces.assistant {
                    Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: w.path) }
                }
            } else {
                Button("Open") { RailView.pick(item, model: model) }
            }
            Divider()
            Button("Show as an Icon") { setPlaces(NavPlaces.toRail(item, before: nil, after: false, navRaw: navRaw, listRaw: listRaw)) }
        }
    }
}

/// A keyboard shortcut shown faintly at the end of a sidebar row.
struct Shortcut: View {
    var text: String
    var body: some View {
        Text(text).font(.caption.monospacedDigit()).foregroundStyle(Theme.text3)
    }
}

/// A row of the list with an icon (the Assistant): icon and title, with something small on the same line at the right end.
struct NavRow<Trailing: View>: View {
    var title: String
    var symbol: String
    var selected = false
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 10) {
            // 20 pt icons in a 22 pt column, as in docs/minimal-redesign.html; the open row's icon is full strength.
            Image(systemName: symbol).font(.system(size: 15)).frame(width: 22, height: 20)
                .foregroundStyle(selected ? Color.primary : Color.secondary)
            Text(title)
            Spacer(minLength: 6)
            trailing
        }
    }
}

/// The sidebar's own selection: a click opens the row. The open row's gray is SidebarFill's.
struct SidebarPick: ViewModifier {
    // 30 pt, as in Codex (11 Dec 2026, docs/sidebar-codex A); 28 in the slim list.
    static var rowHeight: CGFloat { Look.slim ? Slim.row : 30 }
    let item: SidebarItem
    /// A double-click renames (the menu has no Rename since 25 Dec 2026).
    var rename: (() -> Void)? = nil
    @ObservedObject private var mark: RowMark

    init(item: SidebarItem, rename: (() -> Void)? = nil) {
        self.item = item
        self.rename = rename
        _mark = ObservedObject(wrappedValue: RowMarks.shared.mark(item))
    }

    func body(content: Content) -> some View {
        content
            // Every row in the sidebar is one height: the four tabs, sessions and fan-outs alike.
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if let rename, NSEvent.isDoubleClick { rename() } else { AppModel.shared.selection = item }
            }
            .accessibilityAddTraits(mark.on ? [.isButton, .isSelected] : .isButton)
    }
}

/// Behind a row: a gray fill on the open one (#272727 in dark, black 7.5% in light, the rail mockup's --sel) instead
/// of macOS's accent blue, and its guide lines. It listens for itself, so opening a chat draws two of these.
struct SidebarFill: View {
    let guide: SidebarGuide?
    @ObservedObject private var mark: RowMark

    init(item: SidebarItem, guide: SidebarGuide?) {
        self.guide = guide
        _mark = ObservedObject(wrappedValue: RowMarks.shared.mark(item))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(mark.on ? Theme.rowSelected : Color.clear)
                .padding(.horizontal, 10)
            if let guide { guide.lines }
        }
    }
}

/// The thin lines down the left of a session's sub-sessions, as in docs/sidebar-rail: one per level, drawn in each
/// row's background so they join from row to row. A level's line runs on while more of its rows follow, and at the
/// last row it bends, rounded, into it (Minas, 11 Dec 2026, docs/sidebar-codex A). Minas couldn't tell sub-sessions
/// from sessions without them (8 Dec 2026).
struct SidebarGuide: Equatable {
    var depth: Int
    /// For each level from 1 up to this row's: whether more rows of that level follow below (the line runs on).
    var runs: [Bool]

    /// Where a row's text starts at depth 0, and the line of level n: under the middle of the indent it makes.
    static let textStart: CGFloat = 16
    static func x(_ level: Int) -> CGFloat { textStart + CGFloat(level - 1) * 11 + 5 }
    /// The bend's radius, and how far right of its line it ends: 4 pt before the row's title (or mark).
    static let bend: CGFloat = 6
    static let reach: CGFloat = 9

    var lines: some View {
        GeometryReader { g in
            ForEach(1...max(1, depth), id: \.self) { level in
                let own = level == depth
                let on = runs[safe: level - 1] == true
                let x = Self.x(level) + 0.5
                if own && !on {
                    Path { p in
                        p.move(to: CGPoint(x: x, y: 0))
                        p.addArc(tangent1End: CGPoint(x: x, y: g.size.height / 2),
                                 tangent2End: CGPoint(x: x + Self.reach, y: g.size.height / 2), radius: Self.bend)
                        p.addLine(to: CGPoint(x: x - 0.5 + Self.reach, y: g.size.height / 2))
                    }
                    .stroke(Theme.guide, lineWidth: 1)
                } else if own || on {
                    Rectangle().fill(Theme.guide).frame(width: 1, height: g.size.height).offset(x: Self.x(level))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// A sidebar row that does something (the Assistant): the same height and the same gray when it is the open page.
struct SidebarAction: ViewModifier {
    var selected = false
    var action: () -> Void

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, minHeight: SidebarPick.rowHeight, maxHeight: SidebarPick.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .listRowBackground(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Theme.rowSelected : Color.clear)
                    .padding(.horizontal, 10)
            )
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

extension View {
    func sidebarAction(selected: Bool = false, _ action: @escaping () -> Void) -> some View { modifier(SidebarAction(selected: selected, action: action)) }
}

struct CountBadge: View {
    var count: Int
    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Capsule().fill(Color.primary.opacity(0.09)))
                .foregroundStyle(.secondary)
        }
    }
}

struct FanMenu: View {
    let group: FanGroup
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button("Open") { model.selection = .fan(group.id) }
        Button("Test All") { Task { await sessions.testAll(group) } }
            .disabled(!group.isolated || sessions.runs(group).contains { $0.state.busy })
        if let repo = group.repo, group.isolated {
            Button("Show Copies in Finder") {
                let first = group.copies.values.map(\.path).sorted().first ?? repo
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: (first as NSString).deletingLastPathComponent)
            }
        }
        Divider()
        Button(group.isolated ? "Delete Runs and Their Copies" : "Delete Runs", role: .destructive) { sessions.deleteFan(group) }
    }
}

struct SessionRow: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var accounts: AccountStore
    @EnvironmentObject var sessions: SessionStore
    var depth: Int
    var selected = false
    var rename: (() -> Void)? = nil
    var fold: Fold? = nil
    /// Its turn ended after you last had it open (Unread, RailProjects.swift): a blue dot where the spinner was.
    var unread = false
    /// Chats under it that are working, every level down (SidebarOrder.workingBelow): a spinner and their number.
    var workingBelow = 0
    /// Chats under it that finished since you last looked (SidebarOrder.unreadBelow): its own blue dot shows them.
    var unreadBelow = 0
    /// In Finished: its project's sign before it, unless only that project's stand there (`own`).
    var done = false
    var own = false
    @State private var hovering = false
    @ObservedObject private var prs = PRStore.shared
    @ObservedObject private var jobs = AppModel.shared.jobs

    /// A row with sub-sessions folds them: its mark turns into a chevron under the pointer,
    /// and a folded row says how many it hides.
    struct Fold {
        var count: Int
        var folded: Bool
        var toggle: () -> Void
    }

    var body: some View {
        let hasMark = isJobThread || session.provider != .claude
        HStack(spacing: 7) {
            // As in Claude: a session started from another sits indented under it, drawn like any other row.
            if depth > 0 { Color.clear.frame(width: CGFloat(depth) * 11) }
            if done, !own { FinishedSign(session: session) }
            if isJobThread {
                // A recurring job's thread: every run lands here.
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 10.5)).foregroundStyle(.secondary).frame(width: 11)
            } else if session.provider != .claude {
                // Claude Code is the default and needs no mark; Codex and Antigravity sessions show theirs.
                ProviderLogo(provider: session.provider, size: 11)
            }
            if CloudHandoff.shared.works(session) { CloudSign() }
            // Unread: the title in semibold too, until the chat is opened (A/B vote, 12 Dec 2026), so unread isn't a
            // dot alone.
            Text(session.title).lineLimit(1).fontWeight(unread ? .semibold : .regular)
            if jobNeedsYou {
                Circle().fill(Color.orange).frame(width: 6, height: 6).help("The last run found something")
            }
            if session.pinnedWinner { Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(.yellow) }
            // Not on the project's own line of work: a separate worktree (two squares) or another branch.
            if let g = git, g.elsewhere {
                Image(systemName: g.worktree ? "rectangle.on.rectangle" : "arrow.triangle.branch")
                    .font(.system(size: 9.5, weight: .medium)).foregroundStyle(Theme.text3)
            }
            if let fold, fold.folded {
                Text("\(fold.count)").font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(Theme.text3)
                    .help("\(fold.count) sub-chat\(fold.count == 1 ? "" : "s") folded away")
            }
            Spacer(minLength: 4)
            // Under the pointer: when it last moved (A/B vote, 12 Dec 2026: "on hover time").
            if hovering && !(selfSpinning || workingBelow > 0) {
                Text(Self.shortAgo(session.lastWorked)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.text3)
                    .fixedSize()
            }
            // As in Claude: the pull request of the session's branch, green while open, purple once merged.
            if let pr = prs.info(session) { PRBadge(pr: pr) }
            stateGlyph
            // Pin and ⋯ only under the pointer or on the open row (a pinned row keeps its pin): hidden ones took their
            // width and cut every title short.
            if hovering || session.pinned {
                Button { sessions.togglePin(session) } label: {
                    Image(systemName: session.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 10.5, weight: .semibold))
                        .rotationEffect(.degrees(45))
                        .frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(session.pinned && !hovering ? Color.secondary.opacity(0.7) : Color.secondary)
                .help(session.pinned ? "Unpin" : "Pin to the top")
            }
            if hovering || selected {
                Button { FloatingMenu.shared.showAtPointer(SessionMenu.entries(session, rename: rename)) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 18, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Chat actions")
            }
        }
        // Rows with sub-sessions: a small triangle in the list's left margin folds them, always there (A/B vote,
        // 12 Dec 2026); it used to float over the first letters under the pointer.
        .overlay(alignment: .leading) {
            if let fold {
                Button(action: fold.toggle) {
                    Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold))
                        .rotationEffect(.degrees(fold.folded ? 0 : 90))
                        .frame(width: 12, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(hovering ? Theme.text1 : Theme.text3)
                .help(fold.folded ? "Show its \(fold.count) sub-chat\(fold.count == 1 ? "" : "s")" : "Hide its sub-chats")
                .offset(x: -15)
            }
        }
        // The chat under the pointer is the one about to be opened: its rows are read before the click. One row at a time has it.
        .modifier(SlimHover(on: $hovering, enter: { session.warm() }))
        // Worked out for the row under the pointer only: every row wrote its six lines on every redraw of the list.
        .help(hovering ? tooltip : "")
    }

    /// The branch or worktree its folder is on, from the files under .git (GitPlace, read at most every 20 s).
    var git: GitPlace.Info? { GitPlace.info(session.cwd) }

    /// Under the pointer: what the row can't show. Its model and account, where it works (branch, worktree, folder),
    /// what kind of session it is, and when it started and last moved.
    var tooltip: String {
        var lines = [session.title,
                     "\(session.provider.name) · \(session.modelLabel) · " + (accounts.account(session.accountId).map { AccountLabel.short($0) } ?? "Auto picks the account")]
        if let on = accounts.account(session.accountId)?.hostLabel { lines.append("In the cloud: " + on) }
        if let g = git { lines.append(g.line) }
        if git?.worktree != true { lines.append("Folder: \(Paths.tilde(session.cwd))") }
        if depth > 0 { lines.append(session.kind.title + (session.startedByAgent ? ", started by its parent's agent" : "")) }
        if let pr = prs.info(session) { lines.append("Pull request #\(pr.number)") }
        let n = session.outline.asks
        lines.append("Started \(Dates.ago(session.created)) · last active \(Dates.ago(session.updated)) · \(n) message\(n == 1 ? "" : "s") from you")
        return lines.joined(separator: "\n")
    }

    var isJobThread: Bool { jobs.job(thread: session) != nil }

    /// A job's thread whose last finished run didn't come back "All clear".
    var jobNeedsYou: Bool {
        guard isJobThread, !session.state.busy else { return false }
        return session.outline.ended && !JobStore.allClear(session)
    }

    /// "now", "5m", "3h", "Tue", "12 Nov": when a chat last moved, short enough for the end of its row.
    nonisolated static func shortAgo(_ d: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(d))
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = s < 6 * 86400 ? "EEE" : "d MMM"
        return f.string(from: d)
    }

    var unreadDot: some View {
        let below = unreadBelow == 1 ? "1 sub-chat finished" : "\(unreadBelow) sub-chats finished"
        return Circle().fill(Theme.accent).frame(width: 7, height: 7)
            .help(unread ? "Finished since you last looked" + (unreadBelow > 0 ? ", and " + below : "") : below + " since you last looked")
    }

    /// Its own work: a turn, or work its finished turn left running (agents, sleeps, builds).
    var selfSpinning: Bool {
        switch session.state {
        case .starting, .running: return true
        case .idle: return session.background > 0 || session.goesOnSoon || CloudHandoff.shared.inCloud(session)
        default: return false
        }
    }

    var spinnerHelp: String {
        var parts: [String] = []
        if selfSpinning {
            parts.append(CloudHandoff.shared.inCloud(session) ? "Working in the cloud" : session.goesOnSoon ? "Goes on by itself in a moment" : session.state == .idle
                ? (session.background == 1 ? "1 task still running in the background" : "\(session.background) tasks still running in the background")
                : "Working")
        }
        if workingBelow > 0 { parts.append(workingBelow == 1 ? "1 sub-chat working" : "\(workingBelow) sub-chats working") }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder var stateGlyph: some View {
        // One spinner for its own work and its sub-sessions', with how many of them work: a folded chat, or one in a
        // folded project, still shows that something under it is running (Minas, 10 Dec 2026).
        if selfSpinning || workingBelow > 0 {
            HStack(spacing: 3) {
                // The same slow pulse, fainter when only sub-sessions work (RowSignView).
                WorkingDot(faint: !selfSpinning)
                if workingBelow > 0 {
                    Text("\(workingBelow)").font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .help(spinnerHelp)
        }
        if let need = done ? FinishedChats.needs(session, folded: fold?.folded == true) : Needs.of(session, unread: unread) {
            NeedsPill(need: need).help(RowSign.asks.words(session, below: workingBelow, unreadBelow: unreadBelow))
        } else {
        switch session.state {
        case .waiting: EmptyView()                                  // quiet: it works for a program (RowSign.of)
        case .failed where session.quiet: EmptyView()
        case .failed: Circle().fill(Theme.needsYou).frame(width: 7, height: 7).help("Failed")
        case .idle where !selfSpinning:
            if let why = Stopped.why(session, unread: unread) {
                Circle().fill(Theme.needsYou).frame(width: 7, height: 7).help(why)
            } else if let g = session.goal, g.state == .waiting, Goals.on(session) {
                Image(systemName: "hourglass").font(.caption2).foregroundStyle(.secondary).help(GoalLine.side(g) ?? "Goes on by itself")
            } else if session.wasInterrupted, !session.quiet {
                Circle().fill(Theme.needsYou).frame(width: 7, height: 7)
                    .help("\(AppInfo.name) closed while this was working. Send a message to continue.")
            } else if let need = Needs.reached(session, sign: unread ? .unread : nil, unread: unread, finished: done && workingBelow == 0 && unreadBelow == 0) {
                NeedsPill(need: need).help("Goal: " + (session.goal?.text ?? ""))
            } else if unread || unreadBelow > 0 {
                unreadDot
            } else { EmptyView() }
        default: EmptyView()        // working: the spinner above says so
        }
        }
        // Working itself while sub-sessions under it finished: their dot beside the spinner.
        if selfSpinning && unreadBelow > 0 { unreadDot }
    }
}

extension SessionMenu {
    /// The session's drop-down (FloatingMenu): the few things people do, the rest in the Advanced submenu. No Rename
    /// (a double-click on the title renames) and no Report a Bug (Minas, 25 Dec 2026). `rename` is no longer used.
    @MainActor static func entries(_ session: AgentSession, rename: (() -> Void)?, panel: Bool = false) -> [MenuEntry] {
        let model = AppModel.shared, sessions = model.sessions, accounts = model.accounts
        let noEngine = session.engineId == nil
        func next(_ mode: ComposerBus.Mode) { model.selection = .session(session.id); ComposerBus.shared.setMode(mode, for: session.id) }
        var e = model.jobs.entries(session)
        if FinishedChats.shared.holds(session) { e.append(.item("Put Away", "xmark") { FinishedChats.shared.putAway(session) }) }
        e.append(.item(session.pinned ? "Unpin" : "Pin to Top", session.pinned ? "pin.slash" : "pin") { sessions.togglePin(session) })
        // Fork and New Subsession sounded the same: one copies the conversation, the other starts empty under this chat.
        e.append(.item("Duplicate Chat", "arrow.triangle.branch", disabled: noEngine) { let f = sessions.fork(session); model.selection = .session(f.id) })
        e.append(.item("New Subsession", "plus.square.on.square") { model.newSubsession(under: session) })
        if panel {
            e.append(.item("Ask on the Side", "bubble.left.and.bubble.right", disabled: noEngine) { _ = model.askOnSide(session) })
            e.append(.item("Right Sidebar", "sidebar.right") { withAnimation(.snappy) { model.toggleDock() } })
        }
        // Its pull request, also once it is merged: a row of the slim list shows the mark of an open one only.
        if Look.slim, let pr = PRStore.shared.info(session), let u = URL(string: pr.url) {
            e.append(.item("Pull Request #\(pr.number)", pr.symbol) { Browsers.open(u) })
        }
        // Its turn goes on on the Agents VPS and comes back when it ends (CloudHandoff.send); only a working chat has a turn.
        if CloudHandoff.shared.inCloud(session) {
            e.append(.item("Stop the Cloud Run", "icloud.slash") { _ = CloudHandoff.shared.stopCloud(session) })
        } else if CloudHandoff.shared.asking.contains(session.id) {
            e.append(.item("Getting the Cloud Ready…", "icloud.and.arrow.up", disabled: true) {})
        } else if session.provider == .claude, session.kind != .sub, session.kind != .fan {
            e.append(.item("Send to Cloud", "icloud.and.arrow.up", disabled: !session.state.busy) { CloudHandoff.shared.send(session) })
        }
        var more: [MenuEntry] = [ChatWindows.shared.open.contains(session.id)
            ? .item("Bring Back into the Main Window", "macwindow") { model.selection = .session(session.id); ChatWindows.shared.close(session.id) }
            : .item("Open in Its Own Window", "macwindow.on.rectangle") { ChatWindows.shared.show(session.id) }]
        for a in accounts.accounts(for: session.provider).filter({ accounts.isSignedIn($0.id) && $0.id != session.accountId }).prefix(6) {
            more.append(.item("Duplicate on \(a.label)", "arrow.triangle.branch", disabled: noEngine) { let f = sessions.fork(session, accountId: a.id); model.selection = .session(f.id) })
        }
        more.append(.item("Next Message as Sub-chat", "arrow.turn.down.right", disabled: noEngine) { next(.spinOff) })
        more.append(.item("Claude Code vs Codex", "square.split.2x1") { next(.fan([SessionStore.FanSlot(provider: .claude), SessionStore.FanSlot(provider: .codex)])) })
        if session.kind == .fan { more.append(.item(session.pinnedWinner ? "Picked as Best" : "Pick as Best Run", "star") { sessions.markWinner(session) }) }
        if !sessions.treeChildren(of: session).isEmpty || !sessions.fans(of: session).isEmpty {
            let folded = model.isFolded(session.id)
            more.append(.item(folded ? "Show Sub-chats" : "Hide Sub-chats", folded ? "chevron.down" : "chevron.up") { withAnimation(.snappy(duration: 0.18)) { model.toggleFold(session.id) } })
        }
        more.append(.item("Show in Finder", "folder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.cwd) })
        // Its folder as a project, or the work moved on into a new one (WorkspaceFromChat.swift).
        more.append(.item("Turn into Project…", "folder.badge.plus") { WorkspaceFromChat.turn(session) })
        e.append(.submenu("Advanced", "ellipsis.circle", more))
        e.append(.divider)
        // Archive: out of the sidebar, kept and searchable; the Archived section at the list's foot brings it back.
        e.append(.item(session.archivedAt == nil ? "Archive" : "Unarchive", session.archivedAt == nil ? "archivebox" : "tray.and.arrow.up") {
            sessions.setArchived(session, session.archivedAt == nil)
        })
        e.append(.item("Delete", "trash", destructive: true) {
            var cur: UUID? = {
                switch model.selection {
                case .session(let id)?: return id
                case .fan(let id)?: return sessions.fans.first { $0.id == id }?.parentId
                default: return nil
                }
            }()
            while let c = cur {
                if c == session.id { model.selection = session.parentId.map { .session($0) } ?? .accounts; break }
                cur = sessions.session(c)?.parentId
            }
            sessions.delete(session)
        })
        return e
    }
}

struct SessionMenu: View {
    @ObservedObject var session: AgentSession
    var rename: (() -> Void)? = nil
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var accounts: AccountStore

    var body: some View {
        if let rename {
            Button("Rename…", action: rename)
        }
        Button(session.pinned ? "Unpin" : "Pin to Top") { sessions.togglePin(session) }
        Divider()
        Button("Fork") { let f = sessions.fork(session); model.selection = .session(f.id) }
            .disabled(session.engineId == nil)
        Menu("Fork on Account") {
            ForEach(accounts.accounts(for: session.provider).filter { accounts.isSignedIn($0.id) }) { a in
                Button(a.label) { let f = sessions.fork(session, accountId: a.id); model.selection = .session(f.id) }
            }
        }
        .disabled(session.engineId == nil)
        Divider()
        Button("Start Sub-chat") { nextMessage(.spinOff) }
            .disabled(session.engineId == nil)
            .help("Your next message runs in a new sub-chat with this conversation, beside this one")
        Button("New Subsession") { model.newSubsession(under: session) }
        Menu("Fan Out and Compare") {
            ForEach([2, 3, 4], id: \.self) { n in
                Button("\(n) × \(session.provider.short)") {
                    nextMessage(.fan(Array(repeating: SessionStore.FanSlot(provider: session.provider), count: n)))
                }
            }
            Button("Claude Code + Codex") { nextMessage(.fan([SessionStore.FanSlot(provider: .claude), SessionStore.FanSlot(provider: .codex)])) }
        }
        .help("Your next message runs several times at once, each in its own copy of the repo; then you pick the best")
        Divider()
        if session.parentId != nil {
            Button(session.pinnedWinner ? "Picked as Best" : "Pick as Best Run") { sessions.markWinner(session) }
        }
        if !sessions.treeChildren(of: session).isEmpty || !sessions.fans(of: session).isEmpty {
            let folded = model.isFolded(session.id)
            Button(folded ? "Show Sub-chats" : "Hide Sub-chats") { withAnimation(.snappy(duration: 0.18)) { model.toggleFold(session.id) } }
        }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.cwd) }
        Button("Report a Bug…") { BugReporter.shared.open(session: session, clicked: "") }
        Divider()
        Button("Delete", role: .destructive) {
            // Off the page first when it shows this session or anything under it (a sub-session, a fan-out).
            var cur: UUID? = {
                switch model.selection {
                case .session(let id)?: return id
                case .fan(let id)?: return sessions.fans.first { $0.id == id }?.parentId
                default: return nil
                }
            }()
            while let c = cur {
                if c == session.id { model.selection = session.parentId.map { .session($0) } ?? .accounts; break }
                cur = sessions.session(c)?.parentId
            }
            sessions.delete(session)
        }
    }

    /// Opens the session and sets what its next message does (the composer shows it, with Cancel).
    func nextMessage(_ mode: ComposerBus.Mode) {
        model.selection = .session(session.id)
        ComposerBus.shared.setMode(mode, for: session.id)
    }
}

enum AccountLabel {
    /// The account itself (its email) rather than the profile folder's name, which is "Main" for both CLIs.
    static func short(_ a: Account) -> String { a.label }

    static func plan(_ p: String?) -> String? {
        guard let p, !p.isEmpty else { return nil }
        return p.prefix(1).uppercased() + p.dropFirst()
    }
}

/// An archived project in the Archived section: a click shows it alone with its chats, right-click brings it back.
struct ArchivedProjectRow: View {
    let workspace: Workspace
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var workspaces: WorkspaceStore

    var body: some View {
        HStack(spacing: 8) {
            ProjectMark(workspace: workspace, size: 14)
            Text(workspace.name).lineLimit(1)
            Spacer(minLength: 4)
            Button("Unarchive") { workspaces.setArchived(workspace.id, false) }
                .buttonStyle(.plain).font(.caption).foregroundStyle(Theme.text3)
        }
        .sidebarAction { model.projectFocus = workspace.id; model.railPage = .chats }
        .contextMenu {
            Button("Unarchive Project") { workspaces.setArchived(workspace.id, false) }
            Button("Show Its Chats") { model.projectFocus = workspace.id; model.railPage = .chats }
            Divider()
            Button("Remove from Sidebar", role: .destructive) { workspaces.remove(workspace.id) }
        }
        .help(workspace.path)
    }
}
