import AppKit
import SwiftUI

/// `WINDOW_ONLY=glass` with --window-test: a window of sharp stripes behind the app's, and how much of them comes through the sidebar from the moment
/// the Fluid look is there. The windows are put together by the window server as on the screen, though nobody sees them.
@MainActor
enum GlassTests {
    private final class Stripes: NSView {
        var wide: CGFloat = 8
        convenience init(wide: CGFloat) { self.init(frame: .zero); self.wide = wide }
        override func draw(_ r: NSRect) {
            NSColor.white.setFill(); bounds.fill()
            NSColor.black.setFill()
            for x in stride(from: 0, to: bounds.width, by: wide * 2) { NSRect(x: x, y: 0, width: wide, height: bounds.height).fill() }
        }
    }

    static func window(_ w: NSWindow, _ check: (String, Bool, String) -> Void) async {
        await launch(check)
        let look = Look.shared, was = look.behind
        let back = NSWindow(contentRect: w.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        back.isReleasedWhenClosed = false; back.contentView = Stripes()
        back.orderFrontRegardless(); back.order(.below, relativeTo: w.windowNumber)
        defer { look.behind = was; back.close() }
        func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        look.behind = .fluid
        var seen: [Double] = []
        for t in [0.15, 0.35, 1.0, 2.0] { await rest(t); seen.append(left(w, back) ?? -1) }
        // Without our own blur, to see that the picture can tell: only the glass is left then, sharp or not as macOS has it.
        look.behind = .gray; look.gray = 0.35; look.blur = 0
        await rest(0.5)
        let sharp = left(w, back) ?? -1
        (look.gray, look.blur) = (Look.grayStart, Look.blurStart)
        check("glass: windows behind are never sharp in the sidebar, from the start on", sharp > 0.2 && seen.allSatisfy { $0 >= 0 && $0 < 0.05 },
              "stripes left \(seen.map { String(format: "%.2f", $0) }), with no blur \(String(format: "%.2f", sharp))")
        print("NOTE  glass: stripes left \(seen.map { String(format: "%.2f", $0) }), with no blur \(String(format: "%.2f", sharp))")
    }

    /// A window as SwiftUI makes them, without a number until it shows, and the app too busy to hear that it did: as at launch. The stripes are
    /// wide ones, since macOS's glass alone wipes narrow ones out and leaves a page's words to be read.
    static func launch(_ check: (String, Bool, String) -> Void) async {
        let look = Look.shared, was = look.behind
        look.behind = .fluid
        defer { look.behind = was }
        let r = NSRect(x: 200, y: 200, width: 400, height: 500)
        let back = NSWindow(contentRect: r, styleMask: [.borderless], backing: .buffered, defer: false)
        back.isReleasedWhenClosed = false; back.contentView = Stripes(wide: 40); back.orderFrontRegardless()
        let w = NSWindow(contentRect: r, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: SidebarBackdrop().ignoresSafeArea().frame(width: 400, height: 500))
        let number = w.windowNumber
        w.setFrame(r, display: false); w.orderFrontRegardless(); back.order(.below, relativeTo: w.windowNumber)
        w.displayIfNeeded(); CATransaction.flush()
        usleep(300_000)                 // No run loop: nothing that comes later can help.
        let busy = left(w, back) ?? -1
        WindowBlur.Probe.blur(w, 0); usleep(200_000)
        let without = left(w, back) ?? -1
        check("glass: at launch the sidebar is blurred with its first picture", number <= 0 && busy >= 0 && busy < 0.05 && without > 0.15 * (1 - SidebarBackdrop.fluidGray),
              "number \(number), stripes left \(String(format: "%.2f", busy)), without the blur \(String(format: "%.2f", without))")
        w.close(); back.close()
        buttons(check)
    }

    /// The window's three buttons stand over the page from the start. The page has been laid out before the window gets it, as SwiftUI does it at
    /// launch: a see-through window set up in that moment got its title bar under the page, and the glass covered the buttons.
    static func buttons(_ check: (String, Bool, String) -> Void) {
        let look = Look.shared, was = look.behind
        look.behind = .fluid
        defer { look.behind = was }
        let r = NSRect(x: 200, y: 200, width: 400, height: 500)
        let host = NSHostingView(rootView: SidebarBackdrop().ignoresSafeArea().frame(width: 400, height: 500))
        host.frame = NSRect(origin: .zero, size: r.size); host.layoutSubtreeIfNeeded()
        let w = NSWindow(contentRect: r, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.orderFrontRegardless(); w.displayIfNeeded(); CATransaction.flush()     // its first picture
        let views = host.superview?.subviews ?? [], bar = w.standardWindowButton(.closeButton)?.superview?.superview
        let page = views.firstIndex { $0 === host } ?? -1, over = views.firstIndex { $0 === bar } ?? -1
        // A Mac that is set to show nothing see-through has no glass.
        let none = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        check("glass: at launch the window's buttons stand over it", page >= 0 && over > page && w.isOpaque == none, "\(views.map { String(describing: type(of: $0)).prefix(30) }), opaque \(w.isOpaque), nothing see-through \(none), number \(w.windowNumber), visible \(w.isVisible), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        w.close()
    }

    /// The contrast left in the sidebar's calmest row: words are not in every row, the stripes are.
    private static func left(_ w: NSWindow, _ back: NSWindow) -> Double? {
        typealias Make = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
        var ids: [UnsafeRawPointer?] = [w, back].map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
        guard let list = CFArrayCreate(nil, &ids, 2, nil), let i = unsafeBitCast(f, to: Make.self)(.null, list, 1)?.takeRetainedValue() else { return nil }
        let rep = NSBitmapImageRep(cgImage: i), k = Double(i.width) / w.frame.width
        guard k > 0.5 else { return nil }
        var best = 2.0
        for y in stride(from: Int(120 * k), to: i.height - Int(100 * k), by: max(1, Int(6 * k))) {
            var lo = 2.0, hi = -1.0
            for x in stride(from: Int(70 * k), to: Int(230 * k), by: max(1, Int(2 * k))) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let v = Double(c.redComponent + c.greenComponent + c.blueComponent) / 3
                lo = min(lo, v); hi = max(hi, v)
            }
            best = min(best, hi - lo)
        }
        return best
    }
}
