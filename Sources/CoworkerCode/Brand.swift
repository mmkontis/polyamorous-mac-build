import SwiftUI
import AppKit

// Polyamorous, the app's name and its brand (docs/brand/BRAND.md): three pages, and on the front one an amber line that is just being
// written. A lit line is an agent that works, a page without one rests. Everything that shows the name, the sign or the colors takes it
// from here; the page itself, alive and the size of a word, is LiveMark.swift.

extension AppInfo {
    /// The name people read. "Coworker Code" stays in what must not change: the bundle's file and id (permissions, updates), the data
    /// folder, git's name for our commits, and the words old chats and agents know (`Brand.forAgents`).
    static let name = "Polyamorous"
}

enum Brand {
    static let fact = "One window. All your coding agents."
    static let line = "Everybody knows about everybody."
    /// Once in what agents are told: their tools and older chats say the other name.
    static let forAgents = "The app you work in is called \(AppInfo.name). Its earlier name, Coworker Code, still stands in your tools and in older messages: it is the same app, and with the user you say \(AppInfo.name)."

    // MARK: colors (docs/brand/kit/tokens.json)

    static let ink = Theme.hex(0x26161A), page = Theme.hex(0xFAF3E9), cream = Theme.hex(0xFFF1E1), creamSoft = Theme.hex(0xDDBFB6), nightCard = Theme.hex(0x38232A)
    static let butter = Theme.hex(0xFFF0CC), peach = Theme.hex(0xFFBC74), coral = Theme.hex(0xFF9872), rose = Theme.hex(0xE5548A), plum = Theme.hex(0x9A2F72)
    /// The line being written, and nothing else.
    static let amber = Theme.hex(0xFFB63D)

    // MARK: pictures (Resources/brand)

    enum Art: String, CaseIterable {
        case meshDay = "mesh-day.webp", meshPale = "mesh-pale.webp", meshNight = "mesh-night.webp"
        case sign = "sign.svg", signDark = "sign-dark.svg", sign16 = "sign-16.svg", word = "word.svg", wordDark = "word-dark.svg"
        case lockup = "lockup.svg", lockupDark = "lockup-dark.svg"
        case icon = "icon-icon.png", iconAsks = "icon-asks.png", iconDone = "icon-done.png", iconAsleep = "icon-asleep.png"
    }

    /// In the app's own resources; a developer's bare binary reads them where they lie in the sources.
    private static let folder: URL? = {
        let fm = FileManager.default
        if let r = Bundle.main.resourceURL?.appendingPathComponent("brand"), fm.fileExists(atPath: r.path) { return r }
        let r = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/brand").standardizedFileURL
        return fm.fileExists(atPath: r.path) ? r : nil
    }()
    static func url(_ a: Art) -> URL? { folder?.appendingPathComponent(a.rawValue) }

    @MainActor private static var kept: [Art: NSImage] = [:]
    @MainActor static func image(_ a: Art) -> NSImage? {
        if let i = kept[a] { return i }
        guard let u = url(a) else { return nil }
        // Unpacked here, not on its first frame.
        if a.rawValue.hasSuffix("webp") { return photo(u).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) } }
        guard let i = NSImage(contentsOf: u), i.isValid else { return nil }
        kept[a] = i
        return i
    }
    /// The large ones are seldom seen, so they are read again when they are. The sidebar keeps its own (BrandGround).
    private static func photo(_ u: URL) -> CGImage? {
        CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
    }
    static func picture(_ a: Art) -> CGImage? { url(a).flatMap(photo) }

    @MainActor static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let missing = Art.allCases.filter { image($0) == nil }
        check("brand: every picture is there and can be read", missing.isEmpty, missing.map(\.rawValue).joined(separator: ", "))
        let nap = NapRow.parts("Main (old) hit its limit. Work has it from here.", from: "Main (old)")
        check("limit: the hand-off line falls into who rests and who goes on", nap?.0 == "Main (old) hit its limit." && nap?.1 == "Work has it from here." && NapRow.parts("Continuing on Work", from: "Main") == nil, "")
        check("menu bar: the sign takes the menu bar's own color", MenuBarLabel.sign?.isTemplate == true && MenuBarLabel.sign?.size == NSSize(width: 18, height: 18), "")
        // Gray words on the sidebar's colors, point by point, against the plain gray.
        func light(_ c: [Double]) -> Double { let l = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }; return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2] }
        func parts(_ c: NSColor) -> [Double] { let c = c.usingColorSpace(.sRGB)!; return [c.redComponent, c.greenComponent, c.blueComponent].map(Double.init) }
        func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        for (dark, word, gray) in [(false, 0x6E6E73 as UInt32, 0xEBEBED as UInt32), (true, 0xA3A3A3, 0x1E1E20)] {
            let n = 40, of = light(parts(Theme.hex(word))), veil = BrandGround.veil(dark: dark), over = parts(veil.color)
            var bytes = [UInt8](repeating: 0, count: n * n * 4), least = 99.0
            let c = CGContext(data: &bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            if let p = BrandGround.picture(dark: dark) { c?.draw(p, in: CGRect(x: 0, y: 0, width: n, height: n)) }
            for i in stride(from: 0, to: bytes.count, by: 4) {
                least = min(least, contrast(light((0..<3).map { Double(bytes[i + $0]) / 255 * (1 - veil.much) + over[$0] * veil.much }), of))
            }
            let need = contrast(light(parts(Theme.hex(gray))), of)
            check("sidebar: gray words read well on the brand's colors, \(dark ? "dark" : "light")", least >= (dark ? 4.5 : need - 0.35), String(format: "least %.2f, on the gray %.2f", least, need))
        }
        check("brand: agents hear both names once", forAgents.contains(AppInfo.name) && forAgents.contains("Coworker Code"), "")
    }
}

/// The word "polyamorous" as the brand draws it. Not under 110 points wide.
struct BrandWord: View {
    var width: CGFloat = 160
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if let i = Brand.image(scheme == .dark ? .wordDark : .word) {
            Image(nsImage: i).resizable().interpolation(.high).frame(width: width, height: width * 94.2 / 580.92).accessibilityLabel(AppInfo.name)
        } else { Text(AppInfo.name.lowercased()).font(.system(size: width / 6, weight: .heavy)) }
    }
}

/// An account hit its limit and another goes on: a page without a lit line, and one with it.
struct NapRow: View {
    static let key = "nap"
    let text: String
    /// Whose limit it was: its sentence ends where the next one's begins.
    let from: String

    private func rests(_ s: String) -> some View { HStack(spacing: 7) { LiveMark(page: .resting, size: LiveMark.small); Text(s).textSelection(.enabled) } }
    private func goesOn(_ s: String) -> some View { HStack(spacing: 7) { LiveMark(page: .lit, size: LiveMark.small); Text(s).textSelection(.enabled) } }

    /// The two sentences.
    static func parts(_ text: String, from: String) -> (String, String)? {
        let first = from + " hit its limit."
        guard text.hasPrefix(first + " ") else { return nil }
        return (first, String(text.dropFirst(first.count + 1)))
    }

    var body: some View {
        if let (one, two) = Self.parts(text, from: from) {
            // In a narrow chat the two sentences stand under each other, whole.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    Hairline().frame(minWidth: 12)
                    rests(one).fixedSize()
                    goesOn(two).fixedSize()
                    Hairline().frame(minWidth: 12)
                }
                VStack(alignment: .leading, spacing: 4) { rests(one); goesOn(two) }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(2)
            .help(text)
            .accessibilityElement(children: .combine)
        } else { NoteRow(text: text, symbol: "info.circle") }
    }
}

// MARK: - Behind the sidebar

/// The brand's soft colors: pale by day, plum at night. One still picture, kept while the app runs.
struct BrandGround: View {
    var width: CGFloat?
    @Environment(\.colorScheme) private var scheme
    @MainActor private static var kept: [Bool: CGImage] = [:]

    @MainActor static func picture(dark: Bool) -> CGImage? {
        if let p = kept[dark] { return p }
        let p = Brand.picture(dark ? .meshNight : .meshPale)
        kept[dark] = p
        return p
    }

    /// Laid over it, so gray words read as well as on the gray: ink at night, white by day.
    static func veil(dark: Bool) -> (color: NSColor, much: Double) { dark ? (Brand.ink, 0.5) : (.white, 0.34) }

    var body: some View {
        let dark = scheme == .dark, veil = Self.veil(dark: dark)
        GeometryReader { all in
            if let p = Self.picture(dark: dark) {
                Image(decorative: p, scale: 1).resizable().interpolation(.high).frame(width: width ?? all.size.width, height: all.size.height)
                    .overlay(Color(nsColor: veil.color).opacity(veil.much))
            }
        }
        .background(Theme.behind)
    }
}
