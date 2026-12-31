import SwiftUI
import AppKit

/// A project's icon in the quiet window (docs/quiet/SPEC.md, Sidebar): its colored tile (ProjectIconTile), or with Look ›
/// Project icons: Gray its symbol, its own picture in one color (OneColor.swift) or two letters, with no tile and no color; ink
/// when it is the open one or under the pointer.
struct ProjectGlyph: View {
    let workspace: Workspace
    var size: CGFloat = 20
    var ink = false
    /// The colored tile's side.
    var tile: CGFloat = 34
    @ObservedObject private var look = Look.shared
    @ObservedObject private var icons = ProjectIcons.shared
    @ObservedObject private var meta = LinkMeta.shared
    @ObservedObject private var marks = OneColorMarks.shared

    var body: some View {
        if look.projectIcons == .color {
            ProjectIconTile(workspace: workspace, side: tile)
        } else {
            let _ = (icons.version, meta.version, marks.version)
            Group {
                if !icons.hasCustom(workspace), let sym = workspace.symbol {
                    Image(systemName: sym).font(.system(size: size * 0.75))
                } else if let img = icons.icon(for: workspace) {
                    switch marks.mark(of: workspace.id, img) {
                    case .shape(let i): Image(nsImage: i).resizable().interpolation(.high).renderingMode(.template)
                    case .letters: letters
                    // Being worked out: a moment of nothing, not letters that turn into something else.
                    case nil: Color.clear
                    }
                } else { letters }
            }
            .foregroundStyle(ink ? Theme.text1 : Theme.text2)
            .frame(width: size, height: size)
        }
    }

    private var letters: some View {
        Text(RailProjectButton.initials(workspace.name)).font(.system(size: size * 0.575, weight: .semibold)).lineLimit(1).fixedSize()
    }
}

/// The one-color versions of the projects' pictures, each worked out once, off the main thread. ProjectIcons hands out the
/// same picture until its file changes, so the picture itself says whether what is kept still holds.
@MainActor
final class OneColorMarks: ObservableObject {
    static let shared = OneColorMarks()
    enum Mark { case shape(NSImage), letters }
    @Published private(set) var version = 0
    private var made: [UUID: (from: NSImage, mark: Mark?)] = [:]

    func mark(of id: UUID, _ img: NSImage) -> Mark? {
        if let m = made[id], m.from === img { return m.mark }
        // The last one stays while a new picture is worked out.
        made[id] = (img, made[id]?.mark)
        var ask = CGRect(x: 0, y: 0, width: 128, height: 128)
        guard let cg = img.cgImage(forProposedRect: &ask, context: nil, hints: nil) else { made[id] = (img, .letters); return .letters }
        Task.detached(priority: .userInitiated) {
            let mask = OneColor.mask(cg)
            await MainActor.run {
                let me = OneColorMarks.shared
                guard me.made[id]?.from === img else { return }
                me.made[id] = (img, mask.map { .shape(NSImage(cgImage: $0, size: NSSize(width: OneColor.side / 2, height: OneColor.side / 2))) } ?? .letters)
                me.version &+= 1
            }
        }
        return made[id]?.mark
    }
}
