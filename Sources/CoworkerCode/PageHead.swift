import SwiftUI

// What Accounts, Needs you, Jobs, Projects, Library and Activity have in common: the same name at the same place in the
// same size, the page's one main button at its right, and the same width and margins under it.

struct PageHead<Trailing: View>: View {
    let title: String
    /// A word about it, in gray after the name.
    var note = ""
    var help = ""
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1).layoutPriority(1).help(help)
            if !note.isEmpty { Text(note).font(.system(size: 13)).foregroundStyle(Theme.text3).lineLimit(1) }
            Spacer(minLength: 12)
            trailing
        }
        .frame(minHeight: 28)
    }
}

private struct NarrowPageKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The page is about half a window wide (the side panel is open): a row of columns stands in two lines.
    var narrowPage: Bool {
        get { self[NarrowPageKey.self] }
        set { self[NarrowPageKey.self] = newValue }
    }
}

/// A page's own width and margins.
struct PageBody: ViewModifier {
    static let margin: CGFloat = 24, most: CGFloat = 1000, narrow: CGFloat = 800
    @State private var narrow = false
    func body(content: Content) -> some View {
        content
            .padding(Self.margin)
            .frame(maxWidth: Self.most, alignment: .leading)
            .frame(maxWidth: .infinity)
            .environment(\.narrowPage, narrow)
            .onGeometryChange(for: Bool.self) { $0.size.width < Self.narrow } action: { narrow = $0 }
    }
}

extension View {
    func pageBody() -> some View { modifier(PageBody()) }
}
