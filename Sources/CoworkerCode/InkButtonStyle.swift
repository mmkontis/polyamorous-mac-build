import SwiftUI

/// The one main button of a page (docs/quiet/SPEC.md, Buttons): ink, whether or not the window is key (the system's
/// prominent style takes the accent color, and turns gray when the window isn't key). Everything else is a word.
struct InkButtonStyle: ButtonStyle {
    var height: CGFloat = 32
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        c.label.font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.onInk)
            .padding(.horizontal, height / 2).frame(height: height)
            .background(shape.fill(Theme.ink))
            .opacity(!enabled ? 0.4 : c.isPressed ? 0.8 : 1)
            .contentShape(shape)
    }
}

extension View {
    /// A field's hint in the app's own gray (give the field `prompt: Text("")`): its own prompt comes out half as dark as the color it is given.
    func hint(_ text: String, _ empty: Bool, _ font: Font = .system(size: 13), color: Color = Theme.text3) -> some View {
        background(alignment: .leading) {
            if empty { Text(text).font(font).foregroundStyle(color).lineLimit(1).accessibilityHidden(true) }
        }
    }
}

/// A choice beside the main one: ink words on a soft fill.
struct SoftButtonStyle: ButtonStyle {
    var height: CGFloat = 24
    func makeBody(configuration c: Configuration) -> some View { Soft(c: c, height: height) }

    private struct Soft: View {
        let c: ButtonStyleConfiguration
        let height: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            c.label.font(.system(size: 12.5)).foregroundStyle(Theme.text1).lineLimit(1)
                .padding(.horizontal, 10).frame(height: height)
                .background(shape.fill(Theme.soft)).background(shape.fill(hovering && enabled ? Theme.hover : .clear))
                .opacity(!enabled ? 0.4 : c.isPressed ? 0.7 : 1)
                .contentShape(shape)
                .onHover { hovering = $0 }
        }
    }
}
