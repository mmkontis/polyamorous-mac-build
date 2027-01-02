import SwiftUI
import AppKit

// Settings: a page of the main window with a tab for each part, as the Library has. Accounts and Analytics are two of them, with
// the views they always had (AccountsView.swift, UsageView.swift); the others hold the rows that stood in a window of their own.

enum SettingsTab: String, CaseIterable, Identifiable {
    case accounts = "Accounts", analytics = "Analytics", chats = "Chats", look = "Look", connections = "Connections", general = "General"
    var id: String { rawValue }

    /// The two that are pages by themselves keep their own names in Back, Search, the menus and what is saved.
    var item: SidebarItem {
        switch self { case .accounts: return .accounts; case .analytics: return .analytics; default: return .settings(self) }
    }

    init?(_ item: SidebarItem?) {
        switch item {
        case .accounts?: self = .accounts
        case .analytics?: self = .analytics
        case .settings(let t)?: self = t
        default: return nil
        }
    }

    static let key = "settingsTab"
    static func last(_ d: UserDefaults = .standard) -> SettingsTab { SettingsTab(rawValue: d.string(forKey: key) ?? "") ?? .accounts }

    /// The gear and ⌘,: the tab you had open last, in the main window.
    @MainActor static func open(_ tab: SettingsTab? = nil) {
        let m = AppModel.shared
        if tab != nil || SettingsTab(m.selection) == nil { m.selection = (tab ?? last()).item }
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(Onboarding.mainWindowId) == true }) {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        } else { OnboardingState.shared.openWindow?(id: Onboarding.mainWindowId) }
    }
}

/// The page's name with what the open tab has at its right, and the tabs under it.
struct SettingsHead<Trailing: View>: View {
    let tab: SettingsTab
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // As PageHead, but as tall on every tab, so the tabs under it never move.
            HStack(spacing: 10) {
                Text("Settings").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 12)
                trailing
            }
            .frame(height: 32)
            SettingsTabs(on: tab).padding(.top, 12)
            Rectangle().fill(Theme.line).frame(height: 1).padding(.top, 10)
        }
        // Not onAppear: from one tab of rows to the next this is the same view.
        .onChange(of: tab, initial: true) { _, t in UserDefaults.standard.set(t.rawValue, forKey: SettingsTab.key) }
    }
}

struct SettingsTabs: View {
    let on: SettingsTab

    /// Closer together beside an open side panel, and a line to scroll where even that is too wide.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(13)
            row(8)
            ScrollView(.horizontal, showsIndicators: false) { row(8) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ pad: CGFloat) -> some View {
        HStack(spacing: pad < 10 ? 2 : 6) {
            ForEach(SettingsTab.allCases) { t in
                Button { AppModel.shared.selection = t.item } label: {
                    Text(t.rawValue).font(.callout.weight(.medium)).fixedSize()
                        .foregroundStyle(on == t ? Color.primary : Color.secondary)
                        .padding(.horizontal, pad).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(on == t ? 0.1 : 0)))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on == t ? .isSelected : [])
            }
        }
    }
}

/// The tabs that are rows of switches and choices.
struct SettingsPage: View {
    let tab: SettingsTab
    /// Rows no wider than this: a switch stays near its words.
    static let most: CGFloat = 720

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsHead(tab: tab) { EmptyView() }.padding([.horizontal, .top], PageBody.margin)
            Form {
                switch tab {
                case .chats: ChatSettings()
                case .look:
                    Section {
                        LookRows()
                        LookFoot().padding(.leading, -7)
                    }
                case .connections:
                    ReadAloudSettings()
                    LinearSettings()
                case .general:
                    AppVersionSettings()
                    RunningProgramsSettings()
                    ReportSettings()
                case .accounts, .analytics: EmptyView()
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // The form has a margin of its own, which brings its rows under the page's name.
            .padding(.horizontal, PageBody.margin - 20)
            .frame(maxWidth: Self.most, alignment: .leading)
            .id(tab)
        }
        .frame(maxWidth: PageBody.most, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Checks

@MainActor
enum SettingsTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        let all = SettingsTab.allCases
        check("settings: Accounts and Analytics are the first two tabs", all.prefix(2) == [.accounts, .analytics], "\(all)")
        check("settings: every tab is a page that is found again", all.allSatisfy { SettingsTab($0.item) == $0 && SidebarItem(key: $0.item.key) == $0.item }, "\(all.map(\.item.key))")
        check("settings: other pages are no tab of it", SettingsTab(.jobs) == nil && SettingsTab(nil) == nil && SidebarItem(key: "settings:Gone") == nil)
        let name = "cc-settings-tab-test", d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let first = SettingsTab.last(d)
        d.set("Look", forKey: SettingsTab.key)
        check("settings: they open at Accounts, then where you were", first == .accounts && SettingsTab.last(d) == .look, "\(first)")
        d.set("agents", forKey: ActivityWindow.key)
        var opened = 0
        ActivityWindow.openPrograms(d) { opened += 1 }
        check("settings: running programs open on their side, whatever was picked last", d.string(forKey: ActivityWindow.key) == "programs" && opened == 1, "\(opened)")
        d.removePersistentDomain(forName: name)
    }

    /// The pages of `--look-shots DIR settings`.
    static func pages() -> [LookShots.Page] {
        let m = AppModel.shared
        func page(_ t: SettingsTab, _ name: String? = nil, _ size: NSSize = NSSize(width: 1240, height: 860), _ then: @escaping () -> Void = {}) -> LookShots.Page {
            LookShots.Page(name: name ?? t.rawValue.lowercased(), size: size, wait: 1.6) {
                LookDemo.accounts()
                m.railPage = .chats; m.projectFocus = nil
                SettingsTab.open(t)
                then()
            }
        }
        // What the button under General opens: the real window, through the menu, with what runs at the time.
        let running = LookShots.Page(name: "running", wait: 4, window: { NSApp.windows.first { $0.title == "Activity Monitor" && $0.isVisible } }) { ActivityWindow.openPrograms() }
        return SettingsTab.allCases.map { page($0) }
            + [running]
            + [page(.chats, "narrow", NSSize(width: 860, height: 760)), page(.accounts, "panel", NSSize(width: 960, height: 760)) { m.dockTabs = []; m.dockTab = nil; m.showDock = true }]
    }
}
