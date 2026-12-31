import AppKit

// Draws the Coworker Code icon: a dark squircle with two stacked cards (one per account) and a code mark.
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: rect, xRadius: 186, yRadius: 186)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.setFill(); squircle.fill()
ctx.restoreGState()

ctx.saveGState()
squircle.addClip()
NSGradient(colors: [
    NSColor(red: 0.17, green: 0.17, blue: 0.19, alpha: 1),
    NSColor(red: 0.09, green: 0.09, blue: 0.10, alpha: 1)], atLocations: [0, 1], colorSpace: .deviceRGB)!
    .draw(in: rect, angle: -90)
NSGradient(colors: [NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0)])!
    .draw(in: CGRect(x: 100, y: 512, width: 824, height: 412), angle: -90)
ctx.restoreGState()

// Back card (Codex teal) and front card (Claude clay), offset like a stack.
func card(_ r: CGRect, _ color: NSColor, _ alpha: CGFloat) {
    let p = NSBezierPath(roundedRect: r, xRadius: 70, yRadius: 70)
    color.withAlphaComponent(alpha).setFill(); p.fill()
}
card(CGRect(x: 290, y: 330, width: 500, height: 420), NSColor(red: 0.25, green: 0.63, blue: 0.62, alpha: 1), 1)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.45).cgColor)
card(CGRect(x: 234, y: 254, width: 500, height: 420), NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1), 1)
ctx.restoreGState()

let cfg = NSImage.SymbolConfiguration(pointSize: 210, weight: .bold).applying(.init(paletteColors: [.white]))
let mark = NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
let ms = mark.size
mark.draw(in: CGRect(x: 484 - ms.width / 2, y: 464 - ms.height / 2, width: ms.width, height: ms.height))
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
