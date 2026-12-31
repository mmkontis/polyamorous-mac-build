import AppKit
import SwiftUI
import ImageIO

extension SelfTest {
    /// Pictures pasted into a composer, from the Mac's clipboard and from Coworker's clipboard history, by every route:
    /// ⌘V on any keyboard layout, the Edit menu and a right-click. Each runs the composer's real paste code
    /// (`ImageTray`) on a private pasteboard, so the user's clipboard is never read or changed.
    static func pasteChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        let pb = NSPasteboard(name: NSPasteboard.Name("co.humanlike.coworker-code.paste-\(UUID().uuidString.prefix(6))"))
        let userPasteboard = ImageTray.pasteboard
        ImageTray.pasteboard = pb
        defer { ImageTray.pasteboard = userPasteboard; pb.releaseGlobally() }

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 40).fill()
        NSGraphicsContext.restoreGraphicsState()
        let png = rep.representation(using: .png, properties: [:])!
        let jpeg = rep.representation(using: .jpeg, properties: [:])!
        let heic = NSMutableData()
        if let dest = CGImageDestinationCreateWithData(heic, "public.heic" as CFString, 1, nil), let cg = rep.cgImage {
            CGImageDestinationAddImage(dest, cg, nil)
            if !CGImageDestinationFinalize(dest) { heic.length = 0 }
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cc-paste-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Screenshot 2026-12-05 at 15.00.00.png")
        try? png.write(to: file)

        func key(_ chars: String, _ plain: String, code: UInt16 = 9, _ flags: NSEvent.ModifierFlags = .command) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: chars, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: code)!
        }
        func item(_ fill: (NSPasteboardItem) -> Void) { let i = NSPasteboardItem(); fill(i); pb.writeObjects([i]) }
        let cmdV = key("v", "v")
        let tray = ImageTray()
        tray.active = true

        // Every shape a picture reaches the composer in. Coworker's clipboard writes an NSImage (TIFF) for a picture,
        // the file's URL for a file, and PNG, TIFF and a file URL for a tile of its recent-media stack.
        var shapes: [(String, () -> Void)] = [
            ("a screenshot copied with ⌃⇧⌘4 (PNG)", { pb.setData(png, forType: .png) }),
            ("a Coworker clipboard picture (TIFF from an NSImage)", { pb.writeObjects([NSImage(data: png)!]) }),
            ("a Coworker clipboard file (its file URL)", { pb.writeObjects([file as NSURL]) }),
            ("a Coworker media tile (PNG, TIFF and a file URL)", {
                item { $0.setData(png, forType: .png); $0.setData(png, forType: .tiff); $0.setString(file.absoluteString, forType: .fileURL) }
            }),
            ("a Finder copy (file URL, its name and its icon)", {
                item { $0.setString(file.absoluteString, forType: .fileURL); $0.setString(file.lastPathComponent, forType: .string)
                    $0.setData(NSWorkspace.shared.icon(forFile: file.path).tiffRepresentation!, forType: .tiff) }
            }),
            ("a JPEG", { pb.setData(jpeg, forType: NSPasteboard.PasteboardType("public.jpeg")) }),
            ("a picture with its file name, as screenshot and chat apps copy it", {
                item { $0.setData(png, forType: .png); $0.setString(file.lastPathComponent, forType: .string) }
            }),
            ("a picture with its path", { item { $0.setData(png, forType: .png); $0.setString(file.path, forType: .string) } }),
            ("a browser's Copy Image (PNG and its address)", {
                item { $0.setData(png, forType: .png); $0.setString("https://example.com/a.png", forType: .string) }
            }),
        ]
        if heic.length > 0 {
            shapes.append(("an iPhone photo (HEIC)", { pb.setData(heic as Data, forType: NSPasteboard.PasteboardType("public.heic")) }))
        }
        for (name, fill) in shapes {
            pb.clearContents()
            fill()
            let before = tray.paths.count
            let out = tray.intercept(cmdV)
            let added = tray.paths.dropFirst(before)
            let isPicture = added.count == 1 && added.allSatisfy { NSImageRep(contentsOfFile: $0) != nil }
            check("⌘V with \(name) attaches it as a picture", out == nil && isPicture, "event \(out == nil ? "taken" : "passed on"), \(added.count) added")
        }

        // Text stays text: the text box pastes it.
        pb.clearContents(); pb.setString("hello world", forType: .string)
        var n = tray.paths.count
        check("⌘V with plain text goes on to the text box", tray.intercept(cmdV) === cmdV && tray.paths.count == n)
        pb.clearContents()
        item { $0.setString("A copied paragraph of text", forType: .string); $0.setData(png, forType: .tiff) }
        check("⌘V with a paragraph that carries a picture of itself (Word, Pages) stays text", tray.intercept(cmdV) === cmdV && tray.paths.count == n)

        // The keys, with a picture on the pasteboard.
        pb.clearContents(); pb.setData(png, forType: .png)
        n = tray.paths.count
        check("⌘V on the Greek layout (the V key reads ω) attaches the picture", tray.intercept(key("v", "ω")) == nil && tray.paths.count == n + 1)
        check("⌘V from Coworker's clipboard on the Greek layout (ω both ways) attaches the picture",
              tray.intercept(key("ω", "ω")) == nil && tray.paths.count == n + 2)
        check("⌘V with Caps Lock on attaches the picture", tray.intercept(key("V", "V", [.command, .capsLock])) == nil && tray.paths.count == n + 3)
        let cmdShiftV = key("V", "V", [.command, .shift]), cmdC = key("c", "c", code: 8), plainV = key("v", "v", [])
        check("⌘⇧V, ⌘C and a typed v are left alone",
              tray.intercept(cmdShiftV) === cmdShiftV && tray.intercept(cmdC) === cmdC && tray.intercept(plainV) === plainV && tray.paths.count == n + 3)
        tray.active = false
        check("a composer without focus leaves ⌘V to the box that has it", tray.intercept(cmdV) === cmdV && tray.paths.count == n + 3)

        // Paste from the Edit menu or a right-click: NSTextView's paste:, routed through the tray.
        let box = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        tray.install()
        tray.active = true
        n = tray.paths.count
        box.paste(nil)
        check("Edit > Paste or a right-click Paste of a picture attaches it, the box stays empty", tray.paths.count == n + 1 && box.string.isEmpty,
              "\(tray.paths.count - n) added, box \(box.string.isEmpty ? "empty" : "has text")")
        let fieldEditor = NSTextView()
        fieldEditor.isFieldEditor = true
        tray.active = false
        check("Paste elsewhere (no composer with focus, or a one-line field) is not taken",
              !ImageTray.menuPaste(into: box) && { tray.active = true; return !ImageTray.menuPaste(into: fieldEditor) }())
        // 11 Dec 2026: a side chat open beside the main chat, both composers still marked active after a click from one
        // box to the other. ⌘V goes to the box that holds the cursor, never to the other one.
        do {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
            win.contentView = root
            let mainBox = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 300)), sideBox = NSView(frame: NSRect(x: 300, y: 0, width: 300, height: 300))
            root.addSubview(mainBox); root.addSubview(sideBox)
            let mainText = NSTextView(frame: NSRect(x: 20, y: 20, width: 200, height: 60))
            root.addSubview(mainText)
            let mainTray = ImageTray(), sideTray = ImageTray()
            mainTray.active = true; sideTray.active = true
            mainTray.anchor = mainBox; sideTray.anchor = sideBox
            win.makeFirstResponder(mainText)
            pb.clearContents(); pb.setData(png, forType: .png)
            let v = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: win.windowNumber, context: nil,
                                     characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
            let sideLeft = sideTray.intercept(v) === v
            let mainTook = mainTray.intercept(v) == nil
            check("with a side chat open, ⌘V in the main chat's box attaches the picture there, not in the side chat",
                  sideLeft && mainTook && mainTray.paths.count == 1 && sideTray.paths.isEmpty,
                  "main holds \(mainTray.holds(mainText)) side holds \(sideTray.holds(mainText)) anchors \(mainBox.window != nil)/\(sideBox.window != nil) event window \(v.window != nil) side left \(sideLeft) main took \(mainTook) main paths \(mainTray.paths.count) side paths \(sideTray.paths.count)")
            for p in mainTray.paths { try? FileManager.default.removeItem(atPath: p) }
            win.close()
        }
        tray.uninstall()
        check("a closed composer takes no menu paste", !ImageTray.menuPaste(into: box))
        for p in tray.paths { try? FileManager.default.removeItem(atPath: p) }

        // CC_PASTE_SHOTS=<folder>: pictures for a person to look at. Three pastes by the same route as above (a
        // screenshot, a Coworker clipboard picture, a Coworker clipboard file, on the Greek layout's ⌘V), then the
        // real composer drawn off screen with them, light and dark: thumbnails above an empty box, no path typed.
        guard let dir = ProcessInfo.processInfo.environment["CC_PASTE_SHOTS"], !dir.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func picture(_ label: String, _ a: NSColor, _ b: NSColor) -> NSImage {
            NSImage(size: NSSize(width: 960, height: 600), flipped: false) { r in
                NSGradient(starting: a, ending: b)?.draw(in: r, angle: 35)
                NSColor.white.withAlphaComponent(0.92).setFill()
                for (y, w) in [(0.34, 0.78), (0.2, 0.6)] {
                    NSBezierPath(roundedRect: NSRect(x: r.width * 0.08, y: r.height * y, width: r.width * w, height: r.height * 0.08), xRadius: 10, yRadius: 10).fill()
                }
                (label as NSString).draw(at: NSPoint(x: r.width * 0.08, y: r.height * 0.6),
                                         withAttributes: [.font: NSFont.systemFont(ofSize: 76, weight: .bold), .foregroundColor: NSColor.white])
                return true
            }
        }
        func pngOf(_ i: NSImage) -> Data { NSBitmapImageRep(data: i.tiffRepresentation!)!.representation(using: .png, properties: [:])! }
        let shotFile = dir + "/Finder file.png"
        try? pngOf(picture("File", .systemGreen, .systemTeal)).write(to: URL(fileURLWithPath: shotFile))
        let shotTray = ImageTray()
        shotTray.active = true
        let fills: [() -> Void] = [
            { pb.setData(pngOf(picture("Screenshot", .systemBlue, .systemTeal)), forType: .png) },
            { pb.writeObjects([picture("Clipboard", .systemPink, .systemOrange)]) },
            { pb.writeObjects([URL(fileURLWithPath: shotFile) as NSURL]) },
        ]
        for fill in fills { pb.clearContents(); fill(); _ = shotTray.intercept(key("v", "ω")) }
        try? FileManager.default.removeItem(atPath: shotFile)
        let session = AgentSession(provider: .claude, title: "Paste check", accountId: "", cwd: "/tmp")
        let model = AppModel.shared
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            ComposerBus.shared.insertImages(shotTray.paths, into: session.id)
            let host = NSHostingView(rootView: Composer(session: session).frame(width: 720)
                .environmentObject(model).environmentObject(model.accounts).environmentObject(model.usage)
                .environmentObject(model.sessions).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            host.frame = NSRect(x: 0, y: 0, width: 720, height: 190)
            let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: appearance)
            w.contentView = host
            w.setFrameOrigin(NSPoint(x: -5000, y: -5000))
            w.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            let fit = host.fittingSize
            if fit.height.isFinite, fit.height > 40 { host.frame.size.height = fit.height; w.setContentSize(host.frame.size) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let path = "\(dir)/composer-pasted-\(mode).png"
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            w.orderOut(nil)
            log("SHOT \(path)")
        }
    }
}
