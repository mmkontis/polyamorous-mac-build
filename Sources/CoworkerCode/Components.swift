import SwiftUI

enum Theme {
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let codex = Color(red: 0.22, green: 0.62, blue: 0.60)
    static let antigravity = Color(red: 0.26, green: 0.52, blue: 0.96)

    static func usage(_ used: Double) -> Color {
        used >= 90 ? .red : used >= 70 ? .orange : .blue
    }

    static func state(_ s: OutlookState) -> Color {
        switch s {
        case .best: return .accentColor
        case .ready: return .green
        case .low: return .orange
        case .limited: return .red
        case .signedOut, .off, .unknown: return .secondary
        }
    }

    static let card = Color.primary.opacity(0.035)
    static let stroke = Color.primary.opacity(0.07)
    /// The thin line that joins tool-call chips.
    static let track = Color.primary.opacity(0.1)
    /// The page and side panels beside the list: white in light mode, #151515 in dark (docs/sidebar-rail, A3).
    static let canvas = adaptive(light: .white, dark: hex(0x151515))
    static let panelRadius: CGFloat = 12

    // The rail and its list sit on the window's see-through sidebar material (RootView): what is drawn on them is a
    // tint of it, never a solid color (a black rail and a #0E0E0E list were too heavy, 8 Dec 2026).

    /// The open row in the list panel.
    static let rowSelected = adaptive(light: NSColor(white: 0, alpha: 0.075), dark: NSColor(white: 1, alpha: 0.11))
    /// The open page's tile on the rail (with the accent ring around it).
    static let railSelected = adaptive(light: NSColor(white: 1, alpha: 0.7), dark: NSColor(white: 1, alpha: 0.1))
    /// A row or rail button under the pointer.
    static let hover = adaptive(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.06))
    /// The rail's divider and the line over the account strip.
    static let line = adaptive(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.09))
    /// The lines down the left of sub-sessions (SidebarGuide).
    static let guide = adaptive(light: NSColor(white: 0, alpha: 0.2), dark: NSColor(white: 1, alpha: 0.2))
    /// The blue of the rail's ring, its badge and the list's dots.
    static let accent = adaptive(light: hex(0x0A7CFF), dark: hex(0x0285FF))
    /// Text in the rail and the list panel: titles, second lines, times and counts.
    static let text1 = adaptive(light: hex(0x1D1D1F), dark: hex(0xF2F2F2))
    /// Light: text3 was 3.3 to 1 on white, too faint to read (26 Dec 2026). It is over 4.5 to 1 on the panel's gray too now, and
    /// text2 went as far down, so the two still differ.
    static let text2 = adaptive(light: hex(0x5C5C61), dark: hex(0xA3A3A3))
    static let text3 = adaptive(light: hex(0x6E6E73), dark: hex(0x8A8A8A))

    static func hex(_ v: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }

    /// One color for light mode and one for dark, following the window's appearance.
    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
    }
}

struct UsageBar: View {
    var used: Double
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(Theme.usage(used).gradient)
                    .frame(width: max(height, g.size.width * min(1, max(0, used / 100))))
                    .opacity(used <= 0.1 ? 0.35 : 1)
            }
        }
        .frame(height: height)
        .animation(.snappy, value: used)
    }
}

struct Ring: View {
    var used: Double
    var size: CGFloat = 14
    var line: CGFloat = 2.5
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: line)
            Circle().trim(from: 0, to: min(1, used / 100))
                .stroke(Theme.usage(used), style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

struct Pill: View {
    var text: String
    var color: Color = .secondary
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.14)))
            .foregroundStyle(color)
    }
}

struct ProviderBadge: View {
    var provider: Provider
    var size: CGFloat = 18
    var body: some View { ProviderAppIcon(provider: provider, size: size) }
}

struct Chip: View {
    var symbol: String?
    var logo: Provider? = nil
    var text: String
    var tint: Color? = nil
    var dot: Color? = nil
    var body: some View {
        HStack(spacing: 5) {
            if let logo { ProviderLogo(provider: logo, size: 12) } else if let symbol { Image(systemName: symbol).font(.caption) }
            Text(text).font(.caption.weight(.medium)).lineLimit(1)
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.5)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill((tint ?? Color.primary).opacity(tint == nil ? 0.06 : 0.12)))
        .foregroundStyle(tint ?? Color.primary)
        .contentShape(Capsule())
    }
}

struct CodeBlock: View {
    var title: String?
    var text: String
    var maxHeight: CGFloat = 260
    var tint: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title.uppercased()).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.text3).kerning(0.4)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(text.isEmpty ? " " : text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(tint.opacity(0.9))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: text.count < 600)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
            .background(CopyMarker(text: text))
        }
    }
}

struct SectionLabel: View {
    var text: String
    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }
}

/// An answer's markdown: paragraphs, headings and lists as blocks (a list item's wrapped lines hang under its text),
/// fenced code as code, tables as tables. The text size is Settings › Sessions › Text size.
struct MarkdownText: View {
    var text: String
    /// The word being read aloud, counted over the text as drawn (code blocks left out): it gets a blue mark.
    var highlight: Int? = nil
    /// While this text is being read aloud: the index of its first word in what is read (for Read from here).
    var readBase: Int? = nil
    /// Still streaming: parsed fresh on every change (finished text is parsed once), drawn the same way.
    var live = false
    /// A file with its own vertical scroll view can have many sections inside one transcript row.
    var scrollsInside = false
    @ObservedObject private var linkMeta = LinkMeta.shared
    @AppStorage(Prefs.textSize) private var size = 15.0
    @Environment(\.findQuery) private var findQuery
    @Environment(\.findCurrent) private var findCurrent
    @Environment(\.fromOutside) private var fromOutside

    var body: some View {
        // Streaming text changes on every chunk: parsed fresh. Finished text: parsed once (pieceCache).
        // Where each piece starts among the words read aloud is worked out only while something is read: it took a
        // full markdown parse of every paragraph, on every word that streamed in.
        let laid = live ? Self.laidOut(Self.segments(text), counting: false)
            : Self.pieces(text, counting: highlight != nil || readBase != nil)
        if scrollsInside && laid.count > 1 {
            LazyVStack(alignment: .leading, spacing: 10) {
                // One child per section, even when its kind changes. A distant table need not measure its columns yet.
                ForEach(laid.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 0) { section(laid[i]) }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(laid.indices, id: \.self) { i in section(laid[i]) }
            }
        }
    }

    @ViewBuilder private func section(_ piece: Piece) -> some View {
        switch piece {
        case .code(let t): CodeBlock(text: t, maxHeight: 420)
        case .table(let t): TableCard(table: t)
        case .blocks(let blocks, let start):
            // One selectable text for the whole run of paragraphs and lists: a selection can cross them. The
            // same text while it streams as once it's done (a plain text with blank lines between paragraphs
            // used to stand in while streaming, so every answer jumped when it finished).
            SelectableBlocks(blocks: blocks, highlight: live ? nil : highlight.map { $0 - start }, size: size, marksVersion: fromOutside ? LinkMeta.still : linkMeta.version,
                             readBase: live ? nil : readBase.map { $0 + start }, find: findQuery, findCurrent: findCurrent)
        }
    }

    // MARK: blocks

    enum Block: Hashable {
        case para(String)
        case heading(String, Int)
        case bullet(String, Int)              // text, nesting level
        case number(String, String, Int)      // marker ("1."), text, nesting level
        case quote(String)                    // a "> " block, its lines without the marks

        var isItem: Bool { if case .bullet = self { return true }; if case .number = self { return true }; return false }
    }

    enum Piece { case code(String), table(MarkdownTable), blocks([Block], Int) }

    /// The segments as drawn, each text segment's blocks with the word its first block starts at.
    /// The laid-out pieces of a finished text, kept: read aloud redraws the answer on every word, and parsing its
    /// markdown each time made the mark lag behind the voice.
    @MainActor private static var pieceCache = RecentCache<String, [Piece]>(240)
    @MainActor private static var countedCache = RecentCache<String, [Piece]>(12)
    @MainActor static func forget() { pieceCache.removeAll(); countedCache.removeAll(); flowCache.removeAll() }
    @MainActor static func pieces(_ text: String, counting: Bool) -> [Piece] {
        if counting {
            if let hit = countedCache[text] { return hit }
            let p = laidOut(segments(text))
            countedCache[text] = p
            return p
        }
        if let hit = pieceCache[text] { return hit }
        let p = laidOut(segments(text), counting: false)
        pieceCache[text] = p
        return p
    }

    /// `counting`: each run of blocks carries the word it starts at in what is read aloud; else 0.
    static func laidOut(_ segs: [Segment], counting: Bool = true) -> [Piece] {
        var out: [Piece] = [], at = 0
        for s in segs {
            if s.code { out.append(.code(s.text)); continue }
            if s.table, let t = MarkdownTable.parse(s.text) {
                out.append(.table(t))
                if counting { at += ReadAloud.wordRanges(drawn(s)).count }
                continue
            }
            let b = blocks(s.text)
            out.append(.blocks(b, at))
            if counting { at += b.reduce(0) { $0 + ReadAloud.wordRanges(drawn($1)).count } }
        }
        return out
    }

    /// How much of a line its mark takes ("## ", "- ", "12. ") and which it is. Looked at letter by letter: three
    /// regular expressions a line, for every line of an answer, on every word that streamed in.
    private enum Mark { case heading(Int), bullet, number(String) }
    private static func mark(_ line: String) -> (Mark, String)? {
        guard let c = line.unicodeScalars.first else { return nil }
        /// What follows the mark and the space after it; nil when there is no space, or nothing after it.
        func rest(_ n: Int) -> String? {
            let u = line.unicodeScalars
            var i = u.index(u.startIndex, offsetBy: n)
            guard i < u.endIndex, CharacterSet.whitespaces.contains(u[i]) else { return nil }
            while i < u.endIndex, CharacterSet.whitespaces.contains(u[i]) { i = u.index(after: i) }
            return String(u[i...])
        }
        switch c {
        case "#":
            let n = line.unicodeScalars.prefix { $0 == "#" }.count
            return n <= 6 ? rest(n).map { (.heading(n), $0) } : nil
        case "-", "*", "+", "•":
            return rest(1).map { (.bullet, $0) }
        case _ where c.properties.numericType == .decimal:
            let digits = line.unicodeScalars.prefix { $0.properties.numericType == .decimal }
            guard digits.count <= 3, let end = line.unicodeScalars.dropFirst(digits.count).first, end == "." || end == ")" else { return nil }
            return rest(digits.count + 1).map { (.number(String(String.UnicodeScalarView(digits)) + "."), $0) }
        default: return nil
        }
    }

    static func blockStarts(_ blocks: [Block], from start: Int) -> [Int] {
        var out: [Int] = [], at = start
        for b in blocks { out.append(at); at += ReadAloud.wordRanges(drawn(b)).count }
        return out
    }

    /// A text segment's blocks: blank lines end paragraphs; "- ", "* ", "+ " and "1. " / "1) " start list items (two
    /// spaces of indent per level); an indented line under an item continues it; "# " lines are headings.
    static func blocks(_ text: String) -> [Block] {
        var out: [Block] = [], para: [String] = []
        func flush() { if !para.isEmpty { out.append(.para(para.joined(separator: "\n"))); para = [] } }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let level = min(4, indent / 2)
            // "> " lines: a quote block (a bare ">" is a blank line inside it).
            if trimmed.hasPrefix(">") {
                flush()
                var q = String(trimmed.dropFirst())
                if q.hasPrefix(" ") { q.removeFirst() }
                if case .quote(let t)? = out.last { out[out.count - 1] = .quote(t + "\n" + q) } else { out.append(.quote(q)) }
                continue
            }
            if trimmed.isEmpty { flush(); continue }
            if let (m, rest) = mark(trimmed) {
                flush()
                switch m {
                case .heading(let n): out.append(.heading(rest, n))
                case .bullet: out.append(.bullet(rest, level))
                case .number(let marker): out.append(.number(marker, rest, level))
                }
                continue
            }
            // An indented line right under a list item belongs to that item.
            if para.isEmpty, indent >= 2, let last = out.last {
                switch last {
                case .bullet(let t, let l): out[out.count - 1] = .bullet(t + "\n" + trimmed, l); continue
                case .number(let m, let t, let l): out[out.count - 1] = .number(m, t + "\n" + trimmed, l); continue
                default: break
                }
            }
            para.append(line)
        }
        flush()
        return out
    }

    @MainActor private static var flowCache = RecentCache<String, String>(40)

    /// A .md file's text with each paragraph on one line: there a single new line is a space. Files are often wrapped by hand,
    /// and drawn as breaks those new lines cut sentences in the middle (26 Dec 2026). A reply's new lines stay breaks.
    @MainActor static func unwrapped(_ text: String) -> String {
        if let hit = flowCache[text] { return hit }
        let t = flowing(text.components(separatedBy: "\n")).joined(separator: "\n")
        flowCache[text] = t
        return t
    }

    private static func flowing(_ lines: [String]) -> [String] {
        func lead(_ l: String) -> String { String(l.drop { $0 == " " || $0 == "\t" }) }
        /// Two spaces, a backslash or <br> at its end: a break that is meant.
        func breaks(_ l: String) -> Bool { ["  ", "\\", "<br>", "<br/>", "<br />"].contains { l.hasSuffix($0) } }
        /// The |---| row of a table; its rows may stand without a | in front.
        func divides(_ l: String) -> Bool { l.contains("|") && l.contains("-") && l.allSatisfy { "-:| \t".contains($0) } }
        /// A rule or a heading's underline, a table's row, HTML, an address for later ("[1]: https://…") or a note's kind ("[!NOTE]").
        func alone(_ t: String) -> Bool {
            t.hasPrefix("|") || t.hasPrefix("<") || t.allSatisfy { "-=*_ ".contains($0) }
                || t.hasPrefix("[") && t.range(of: #"^\[[^\]]+\]:|^\[![A-Za-z]+\]$"#, options: .regularExpression) != nil
        }
        /// "**Impact:** high" under another such line: a line of its own, as it was meant.
        func label(_ t: String) -> Bool { t.hasPrefix("**") && t.range(of: #"^\*\*[^*]{1,40}(:\*\*|\*\*:)"#, options: .regularExpression) != nil }
        var out: [String] = [], i = 0
        // `open`: the last line may take the next one. `item`: where the text of the list item above begins.
        var open = false, item = 0, fence = false, tildes = false, table = false
        while i < lines.count {
            let line = lines[i], t = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            i += 1
            // Back at the edge: the list is over.
            if !open, !fence, !t.isEmpty, indent < item { item = 0 }
            let ticks = line.components(separatedBy: "```").count - 1
            if ticks > 0 || fence || tildes || t.hasPrefix("~~~") {
                if ticks % 2 == 1 { fence.toggle() } else if !fence, t.hasPrefix("~~~") { tildes.toggle() }
                out.append(line); open = false
                continue
            }
            if t.isEmpty { out.append(line); open = false; table = false; continue }
            // A quote's lines wrap as the text's do.
            if t.hasPrefix(">") {
                var quote = [line]
                while i < lines.count, lead(lines[i]).hasPrefix(">"), !lines[i].contains("```") { quote.append(lines[i]); i += 1 }
                let words = quote.map { l -> String in let q = String(lead(l).dropFirst()); return q.hasPrefix(" ") ? String(q.dropFirst()) : q }
                out += flowing(words).map { $0.isEmpty ? ">" : "> " + $0 }
                open = false
                continue
            }
            // Code by its indent.
            if !open, indent >= item + 4 { out.append(line); continue }
            if i < lines.count, divides(lines[i]) { table = true }
            if table || alone(t) { out.append(line); open = false; continue }
            if let (m, _) = mark(t) {
                switch m {
                case .heading: item = 0
                case .bullet: item = indent + 2
                case .number(let n): item = indent + n.count + 1
                }
                out.append(line)
                if case .heading = m { open = false } else { open = !breaks(line) }
                continue
            }
            if open, !label(t), var last = out.popLast() {
                while last.hasSuffix(" ") { last.removeLast() }
                out.append(last + " " + lead(line))
            } else { out.append(line) }
            open = !breaks(line)
        }
        return out
    }

    /// The words a block draws (and read aloud speaks): a numbered item's marker and its text, any other block's text.
    static func drawn(_ b: Block) -> String {
        switch b {
        case .para(let t), .heading(let t, _), .bullet(let t, _), .quote(let t): return String(inline(t).characters)
        case .number(let m, let t, _): return m + " " + String(inline(t).characters)
        }
    }

    /// A segment's words as drawn: its blocks, or a table's cells row by row.
    static func drawn(_ s: Segment) -> String {
        if s.table, let t = MarkdownTable.parse(s.text) {
            return ([t.header] + t.rows).map { $0.map { String(inline(MarkdownTable.unmarked($0).text).characters) }.joined(separator: " ") }.joined(separator: "\n")
        }
        // List items one per line, other blocks a blank line apart, as they are drawn.
        let b = blocks(s.text)
        var out = ""
        for (i, x) in b.enumerated() {
            if i > 0 { out += x.isItem && b[i - 1].isItem ? "\n" : "\n\n" }
            out += drawn(x)
        }
        return out
    }

    /// The blocks as one attributed text while they stream: markers inline, blank lines between paragraphs.
    /// Inline markdown (bold, italics, code, links) of one block.
    static func inline(_ s: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return fileChips((try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s))
    }

    // MARK: file and folder chips

    /// Absolute paths (/Users/…, ~/…, /tmp/…) to files or folders that exist. Not a lone ~: "~75 ms" was drawn, and read aloud, as
    /// "yourname/75 ms", with a link to the home folder. Nor the beginning of a longer word ("/optional").
    nonisolated(unsafe) static let pathPattern = try! NSRegularExpression(
        pattern: #"(?<![\w.\-/~])(?:~(?=/)|/(?:Users|private|tmp|Applications|opt|Volumes|var|etc|Library|System)(?![\w\-]))(?:/[^\s`'"<>()\[\]{},;|*]+)*/?"#)
    nonisolated(unsafe) private static var exists: [String: Bool?] = [:]      // path → is a folder (nil: not there)
    private static let existsLock = NSLock()

    /// True: a folder, false: a file, nil: nothing there. Cached, so drawing stats each path once.
    static func kind(of path: String) -> Bool? {
        existsLock.lock(); defer { existsLock.unlock() }
        if let k = exists[path] { return k }
        var dir: ObjCBool = false
        let k: Bool? = FileManager.default.fileExists(atPath: path, isDirectory: &dir) ? dir.boolValue : nil
        if exists.count > 4000 { exists.removeAll() }
        exists[path] = k
        return k
    }

    /// How a path is shown: its name (a folder with a slash), or parent/name for names that say little alone.
    static func chipName(_ path: String, folder: Bool) -> String {
        let u = URL(fileURLWithPath: path)
        let name = u.lastPathComponent
        let vague: Set<String> = ["index.html", "index.ts", "index.js", "README.md", "NOTES.md", "BRIEF.md", "package.json", "main.swift",
                                  "Package.swift", "config.json", "settings.json", "SKILL.md", "plugin.json", "marketplace.json"]
        let shown = vague.contains(name) ? u.deletingLastPathComponent().lastPathComponent + "/" + name : name
        return folder ? shown + "/" : shown
    }

    /// Full paths become short names linked to the file: the reply reads "BRIEF.md" instead of the whole path, the
    /// path is in the tooltip and a right-click offers Open, Show in Finder and Copy Path. Read aloud reads the short
    /// names too, since it speaks this same text.
    static func fileChips(_ a: AttributedString) -> AttributedString {
        var out = a
        let str = String(out.characters)
        let ns = str as NSString
        let matches = pathPattern.matches(in: str, range: NSRange(location: 0, length: ns.length))
        for m in matches.reversed() {
            var raw = ns.substring(with: m.range)
            var r = m.range
            // A sentence's end and a :line suffix aren't part of the path.
            while let last = raw.last, ".:".contains(last) { raw.removeLast(); r.length -= 1 }
            var line = ""
            if let lr = raw.range(of: #":\d+(:\d+)?$"#, options: .regularExpression) { line = String(raw[lr]); raw.removeSubrange(lr) }
            let path = (raw as NSString).expandingTildeInPath
            guard let folder = kind(of: path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path),
                  let sr = Range(r, in: str) else { continue }
            let lo = str.distance(from: str.startIndex, to: sr.lowerBound), len = str.distance(from: sr.lowerBound, to: sr.upperBound)
            let start = out.characters.index(out.startIndex, offsetBy: lo)
            let end = out.characters.index(start, offsetBy: len)
            // Inside a code span the path stays as typed (it's code); elsewhere it becomes a chip.
            if out[start..<end].runs.contains(where: { $0.inlinePresentationIntent?.contains(.code) == true }) { continue }
            var chip = AttributedString(chipName(path, folder: folder) + line)
            chip.link = URL(fileURLWithPath: path, isDirectory: folder)
            out.replaceSubrange(start..<end, with: chip)
        }
        return out
    }

    struct Segment { var text: String; var code: Bool; var table = false }

    /// `a` with word `word` (counted as runs of non-space) marked, when it has that word.
    static func marked(_ a: AttributedString, word: Int?) -> AttributedString {
        guard let word, word >= 0 else { return a }
        let plain = String(a.characters)
        let ranges = ReadAloud.wordRanges(plain)
        guard ranges.indices.contains(word), let r = Range(ranges[word], in: plain) else { return a }
        var out = a
        let lo = out.characters.index(out.startIndex, offsetBy: plain.distance(from: plain.startIndex, to: r.lowerBound))
        let hi = out.characters.index(lo, offsetBy: plain.distance(from: r.lowerBound, to: r.upperBound))
        out[lo..<hi].backgroundColor = Color.accentColor.opacity(0.28)
        return out
    }

    static func segments(_ s: String) -> [Segment] {
        var out: [Segment] = []
        let parts = s.components(separatedBy: "```")
        for (i, p) in parts.enumerated() {
            if i % 2 == 1 {
                var body = p
                if let nl = body.firstIndex(of: "\n") {
                    let lang = body[..<nl]
                    if !lang.contains(" ") && lang.count < 20 { body = String(body[body.index(after: nl)...]) }
                }
                out.append(Segment(text: body.trimmingCharacters(in: .newlines), code: true))
            } else {
                let t = p.trimmingCharacters(in: .newlines)
                if !t.isEmpty { out.append(contentsOf: splitTables(t)) }
            }
        }
        return out
    }

    /// Text with its markdown tables cut out as their own segments (a header row, a |---| row, then rows).
    static func splitTables(_ t: String) -> [Segment] {
        let lines = t.components(separatedBy: "\n")
        var out: [Segment] = [], text: [String] = [], i = 0
        func flushText() {
            let s = text.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !s.isEmpty { out.append(Segment(text: s, code: false)) }
            text = []
        }
        func isRow(_ l: String) -> Bool { let x = l.trimmingCharacters(in: .whitespaces); return x.hasPrefix("|") && x.count > 1 }
        while i < lines.count {
            if i + 1 < lines.count, isRow(lines[i]), MarkdownTable.isSeparator(lines[i + 1]) {
                var j = i + 2
                while j < lines.count, isRow(lines[j]) { j += 1 }
                flushText()
                out.append(Segment(text: lines[i..<j].joined(separator: "\n"), code: false, table: true))
                i = j
            } else {
                text.append(lines[i]); i += 1
            }
        }
        flushText()
        return out
    }

    static func attributed(_ s: String) -> AttributedString {
        let lines = s.components(separatedBy: "\n").map { line -> String in
            if let r = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                return "**" + line[r.upperBound...] + "**"
            }
            if let r = line.range(of: #"^\s*[-*]\s+"#, options: .regularExpression) {
                return "•  " + line[r.upperBound...]
            }
            return line
        }
        let joined = lines.joined(separator: "\n")
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: joined, options: opts)) ?? AttributedString(joined)
    }
}

struct EmptyHint: View {
    var symbol: String
    var title: String
    var detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A markdown table: a header row and the rows under it, cells as inline markdown.
struct MarkdownTable: Equatable {
    var header: [String]
    var rows: [[String]]
    var align: [HorizontalAlignment.Kind]

    static func cells(_ line: String) -> [String] {
        var x = line.trimmingCharacters(in: .whitespaces)
        if x.hasPrefix("|") { x.removeFirst() }
        if x.hasSuffix("|") { x.removeLast() }
        // A pipe inside `code` or escaped as \| stays in its cell.
        var out: [String] = [], cur = "", inCode = false, prev: Character = " "
        for c in x {
            if c == "`" { inCode.toggle() }
            if c == "|", !inCode, prev != "\\" { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" }
            else { cur.append(c) }
            prev = c
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out.map { $0.replacingOccurrences(of: "\\|", with: "|") }
    }

    static func isSeparator(_ line: String) -> Bool {
        let c = cells(line)
        return !c.isEmpty && c.allSatisfy { $0.range(of: #"^:?-{1,}:?$"#, options: .regularExpression) != nil }
    }

    static func parse(_ text: String) -> MarkdownTable? {
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2, isSeparator(lines[1]) else { return nil }
        let header = cells(lines[0])
        let align: [HorizontalAlignment.Kind] = cells(lines[1]).map { s in
            s.hasPrefix(":") && s.hasSuffix(":") ? .center : (s.hasSuffix(":") ? .trailing : .leading)
        }
        let rows = lines.dropFirst(2).map { l -> [String] in
            var r = cells(l)
            if r.count < header.count { r += Array(repeating: "", count: header.count - r.count) }
            return Array(r.prefix(header.count))
        }
        return MarkdownTable(header: header, rows: rows, align: align)
    }

    nonisolated(unsafe) private static let best = try! NSRegularExpression(pattern: #"`[^`]*`|(?<!\w)==(?=\S)((?:`[^`]*`|(?!==)[^\n])+?)(?<=\S)=="#)

    /// A cell without the marks of a winner (==best==), and whether it had them. Inside `code` they are the code's own.
    static func unmarked(_ cell: String) -> (text: String, marked: Bool) {
        guard cell.contains("==") else { return (cell, false) }
        let ns = cell as NSString
        var out = "", at = 0, marked = false
        for m in best.matches(in: cell, range: NSRange(location: 0, length: ns.length)) where m.range(at: 1).location != NSNotFound {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + ns.substring(with: m.range(at: 1))
            at = m.range.location + m.range.length
            marked = true
        }
        return (out + ns.substring(from: at), marked)
    }

    /// A cell's words, as they are drawn.
    static func words(_ cell: String) -> String { String(MarkdownText.inline(unmarked(cell).text).characters) }

    /// A reply's text without the marks of the winners in its tables, for copying: elsewhere == is what was written.
    static func unmarkedTables(_ text: String) -> String {
        guard text.contains("==") else { return text }
        var code = false
        return text.components(separatedBy: "\n").map { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { code.toggle() }
            return !code && t.hasPrefix("|") ? unmarked(l).text : l
        }.joined(separator: "\n")
    }

    /// The table as markdown, for a selection across the transcript.
    var markdownText: String {
        func row(_ r: [String]) -> String { "| " + r.joined(separator: " | ") + " |" }
        return ([row(header), row(header.map { _ in "---" })] + rows.map { row($0.map { Self.unmarked($0).text }) }).joined(separator: "\n")
    }

    /// Copied so that it lands in cells: a sheet, a note or a mail takes the table, a text field the CSV.
    func copy(to board: NSPasteboard = .general) {
        func safe(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        func row(_ r: [String], _ tag: String) -> String { "<tr>" + r.map { "<\(tag)>\(safe(Self.words($0)))</\(tag)>" }.joined() + "</tr>" }
        let all = [header] + rows
        board.clearContents()
        board.setString(csv, forType: .string)
        board.setString(all.map { $0.map { Self.words($0).replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t") }.joined(separator: "\n"), forType: .tabularText)
        board.setString("<meta charset=\"utf-8\"><table>" + row(header, "th") + rows.map { row($0, "td") }.joined() + "</table>", forType: .html)
    }

    /// As CSV, for Copy.
    var csv: String {
        func q(_ s: String) -> String {
            let plain = Self.words(s)
            return plain.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + plain.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : plain
        }
        return ([header] + rows).map { $0.map(q).joined(separator: ",") }.joined(separator: "\n")
    }
}

extension HorizontalAlignment {
    enum Kind: Equatable { case leading, center, trailing }
}

/// Keeps the enclosing scroll view's horizontal scroll bar on screen (overlay scroll bars hide when idle, and a
/// table cut at the right edge then gives no sign that it scrolls).
struct AlwaysShowScroller: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }
        override func layout() { super.layout(); apply() }
        /// Never takes a click: it sat over text near wide tables and caught the mouse (selections there didn't start).
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func apply() {
            guard let sv = enclosingScrollView else { return }
            // Only the table's own scroll view (a wide one, scrolling sideways), and nothing set that is already so:
            // a property set on every layout pass asks for another pass.
            guard sv.documentView.map({ $0.frame.width > sv.contentView.bounds.width + 1 }) ?? false || sv.hasHorizontalScroller else { return }
            if sv.scrollerStyle != .legacy { sv.scrollerStyle = .legacy }
            if !sv.hasHorizontalScroller { sv.hasHorizontalScroller = true }
            if sv.autohidesScrollers { sv.autohidesScrollers = false }
            if let s = sv.horizontalScroller, s.controlSize != .small { s.controlSize = .small }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.apply() }
}

/// A table in a reply, drawn as a table: header row, rows with hairlines, long cells wrapping. Each column gets a
/// width from its longest cell; a table narrower than the reply keeps its natural width, a wider one shares the
/// width by those weights down to a readable floor per column, and past that scrolls sideways with a scroll bar.
/// A cell naming a local audio, video or image file shows a small player or thumbnail (TableMedia.swift).
/// Copy under the pointer.
struct TableCard: View {
    /// Render tests only: CC_TABLE=plain|nofill|nosel switches one part of the table off.
    static let testMode = ProcessInfo.processInfo.environment["CC_TABLE"] ?? ""
    let table: MarkdownTable
    @AppStorage(Prefs.textSize) private var textSize = 15.0
    @State private var hovering = false
    @State private var copied = false
    @State private var read = 0
    /// The reading column's width, handed down by the transcript. The card used to measure its own width into
    /// state, so measuring a row changed its layout, which asked for another measure: a lazy list could loop on it.
    @Environment(\.readingWidth) private var available
    @Environment(\.findQuery) private var findQuery
    @Environment(\.findCurrent) private var findCurrent
    @State private var sortCol: Int?               // a click on a header sorts by it; again reverses; a third time, as written
    @State private var ascending = true

    var body: some View {
        let _ = LoopBreaker.check()     // tables lay out cell by cell: a loop in one passes here too
        if Self.testMode == "plain" { Text(table.csv).font(.caption) } else { card }
    }

    /// A side panel's table: smaller letters, less room around them and narrower columns. Of the 34 tables in side chats 25
    /// scrolled sideways, and the name of what was compared was the first thing to leave.
    nonisolated static func tight(_ available: CGFloat) -> Bool { available < 480 }
    nonisolated static func letters(_ textSize: Double, _ available: CGFloat) -> Double { tight(available) ? min(textSize, 15) : textSize }
    private var size: Double { Self.letters(textSize, available) }
    private var side: CGFloat { Self.tight(available) ? 8 : 12 }

    @ViewBuilder var card: some View {
        let _ = read        // a film's shape became known: the columns are shared again
        let widths = Self.columnWidths(table, available: available, textSize: textSize, wishes: TableMedia.wishes(table))
        let total = widths.reduce(0, +)
        Group {
            if total > available + 1 {
                ScrollView(.horizontal) {
                    grid(widths).frame(width: total, alignment: .leading)
                        .background(AlwaysShowScroller())
                }
                .scrollIndicators(.visible)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                grid(widths)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .background(CopyMarker(text: table.markdownText))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button {
                    table.copy()
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    // Only its icon: with its words it lay over the last column's header.
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(4)
                .help(copied ? "Copied" : "Copy the table").accessibilityLabel("Copy the table")
            }
        }
        // Measure the width offered by the parent even when the grid's columns are wider.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onHover { hovering = $0 }
        .task(id: table) { if await TableMedia.learn(table) { read += 1 } }
        .contextMenu {
            Button("Copy Table") { table.copy() }
            Button("Copy as CSV") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(table.csv, forType: .string) }
        }
    }

    @ViewBuilder func grid(_ widths: [CGFloat]) -> some View {
        // Alignment scans the whole column. Doing it in each cell made a report quadratic even before layout.
        let alignments = table.header.indices.map { alignment($0) }
        let rows = sortedRows
        if rows.count > 16 {
            // Column widths already include the entire table. Each row can measure its wrapped cells independently,
            // with one real Grid per row so the tallest cell still determines the height of its neighbours.
            LazyVStack(alignment: .leading, spacing: 0) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    line(table.header, widths, alignments, header: true)
                }
                ForEach(rows.indices, id: \.self) { r in
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        Divider().gridCellUnsizedAxes(.horizontal)
                        line(rows[r], widths, alignments)
                    }
                }
            }
            .frame(width: widths.reduce(0, +), alignment: .leading)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                line(table.header, widths, alignments, header: true)
                ForEach(rows.indices, id: \.self) { r in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    line(rows[r], widths, alignments)
                }
            }
        }
    }

    private func line(_ row: [String], _ widths: [CGFloat], _ alignments: [HorizontalAlignment.Kind], header: Bool = false) -> some View {
        GridRow(alignment: header ? .center : .top) {
            ForEach(row.indices, id: \.self) { c in
                cell(row[c], col: c, header: header, width: widths[c], alignment: alignments[c])
            }
        }
        .background(header ? Color.primary.opacity(0.045) : Color.clear)
    }

    /// Column widths: each column's natural width (its longest cell on one line, from the letters' own widths) when
    /// they all fit; otherwise the room shared by those naturals, no column under its floor (its longest word, at
    /// least about 12 characters or its natural width); when the floors alone don't fit, the floors (it scrolls).
    /// A column with pictures or films in it asks for as much as they can use (`wishes`) and gets what the words leave.
    nonisolated static func columnWidths(_ t: MarkdownTable, available: CGFloat, textSize: Double, wishes: [Int: CGFloat] = [:]) -> [CGFloat] {
        let edge: CGFloat = tight(available) ? 16 : 24
        let w = wordWidths(t, available: available, textSize: letters(textSize, available), wishes: wishes)
        let hungry = w.indices.filter { (wishes[$0] ?? 0) + edge > w[$0] }
        var left = available - 2 - w.reduce(0, +), out = w
        // Shared evenly: two films side by side stay as wide as each other. The one that wants least is served first.
        for (n, i) in hungry.sorted(by: { wishes[$0]! - w[$0] < wishes[$1]! - w[$1] }).enumerated() where left > 0 {
            let more = min(wishes[i]! + edge - w[i], left / CGFloat(hungry.count - n))
            out[i] += more
            left -= more
        }
        return out
    }

    nonisolated private static func wordWidths(_ t: MarkdownTable, available: CGFloat, textSize: Double, wishes: [Int: CGFloat]) -> [CGFloat] {
        let char = CGFloat(textSize) * 0.53, close = tight(available), pad: CGFloat = close ? 18 : 26
        let n = t.header.count
        guard n > 0 else { return [] }
        let plain = LetterWidths.of(textSize - 1, strong: false), strong = LetterWidths.of(textSize - 1, strong: true)
        // Width of a cell's text in characters: `code` is monospaced and wider; a link counts its words, not its URL;
        // a media file counts its player. And of its longest word, which must never break in the middle.
        // Counted by letters alone, "Wednesday" was given a hair too little and its y stood on the next line (25 Dec 2026): a letter
        // counts as wide as it is drawn, and never less than before.
        func measure(_ raw: String, header: Bool) -> (all: CGFloat, word: CGFloat) {
            var cell = raw
            var extra: CGFloat = 0
            if let m = TableMedia.find(raw) { cell = m.rest; extra = m.chars }
            cell = cell.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            var all: CGFloat = 0, word: CGFloat = 0, cur: CGFloat = 0, inCode = false
            var drawn: CGFloat = 0, drawnWord: CGFloat = 0, drawnCur: CGFloat = 0
            let letters = header || cell.contains("**") || cell.contains("==") ? strong : plain
            for ch in cell {
                if ch == "`" { inCode.toggle(); continue }
                if ch == "*" || ch == "_" { continue }
                let w: CGFloat = inCode ? 1.25 : (ch.isUppercase ? 1.2 : 1)
                all += w
                let own = inCode ? w : letters.width(ch) / char
                drawn += own
                if ch == " " { word = max(word, cur); cur = 0; drawnWord = max(drawnWord, drawnCur); drawnCur = 0 } else { cur += w; drawnCur += own }
            }
            return (max(all, drawn, extra), max(word, cur, drawnWord, drawnCur, extra))
        }
        let cells = (0..<n).map { c in ([t.header] + t.rows).enumerated().map { i, r in measure(c < r.count ? r[c] : "", header: i == 0) } }
        // Beside long words a picture's column asks for its even part of the room, not only for the least it can do with.
        let natural = cells.indices.map { i in max(max(4, cells[i].map(\.all).max() ?? 0) * char + pad, wishes[i].map { min($0 + pad - 2, (available - 2) / CGFloat(n)) } ?? 0) }
        let least = cells.indices.map { i -> CGFloat in
            let longestWord = min(28, max(4, cells[i].map(\.word).max() ?? 0)) * char + pad
            return min(natural[i], max(longestWord, (close ? 8 : 12) * char + pad))
        }
        let room = available - 2
        // A column of short cells ("95 to 110 ms") stays on one line, and a picture keeps its even part, where the wordy ones
        // beside them have room to give.
        let whole = natural.indices.map { natural[$0] <= 22 * char + pad || wishes[$0] != nil ? natural[$0] : least[$0] }
        let floors = whole.reduce(0, +) <= room ? whole : least
        if natural.reduce(0, +) <= room { return natural }
        if floors.reduce(0, +) >= room { return floors }
        // Share the room by the naturals. A column that would get less than its floor gets that, and the others share what is
        // left, until none is short: in one pass a column just over its floor could still end up under it.
        var w = natural, free = Array(w.indices), left = room
        while !free.isEmpty {
            let sum = free.reduce(0) { $0 + natural[$1] }
            for i in free { w[i] = natural[i] / sum * left }
            let low = free.filter { w[$0] < floors[$0] }
            if low.isEmpty { break }
            for i in low { w[i] = floors[i]; left -= floors[i] }
            free.removeAll { low.contains($0) }
        }
        return w
    }

    /// The rows in the order the header clicks ask for: numbers by value (units and commas ignored), words A to Z,
    /// empty and n/a cells last either way.
    var sortedRows: [[String]] {
        guard let c = sortCol else { return table.rows }
        return Self.sorted(table.rows, by: c, ascending: ascending)
    }

    static func sorted(_ rows: [[String]], by c: Int, ascending: Bool) -> [[String]] {
        rows.enumerated().sorted { x, y in
            let a = c < x.element.count ? x.element[c] : "", b = c < y.element.count ? y.element[c] : ""
            switch (worth(a), worth(b)) {
            case let (u?, v?):
                if u != v { return ascending ? u < v : u > v }
                // The same year, hour or first number: the rest of the cell decides (2026-12-03, 14:05, 2.1.9).
                let o = MarkdownTable.unmarked(a).text.localizedStandardCompare(MarkdownTable.unmarked(b).text)
                return o == .orderedSame ? x.offset < y.offset : (ascending ? o == .orderedAscending : o == .orderedDescending)
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let ea = blank(a), eb = blank(b)
                if ea != eb { return eb }
                let o = a.localizedStandardCompare(b)
                return o == .orderedSame ? x.offset < y.offset : (ascending ? o == .orderedAscending : o == .orderedDescending)
            }
        }.map(\.element)
    }

    nonisolated static func blank(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        return t.isEmpty || t == "n/a" || t == "-" || t == "none" || t == "?"
    }

    /// The first number in a cell ("0.07 s", "1,694 MB", "11.2% (own claim)", "~89,600"), or nil.
    nonisolated static func number(_ s: String) -> Double? {
        parted(s)?.value
    }

    /// The number a cell begins with, and the words after it.
    nonisolated private static func parted(_ s: String) -> (value: Double, rest: String)? {
        let t = s.replacingOccurrences(of: "==", with: "").replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "\u{2212}", with: "-")
        guard let r = t.range(of: #"-?(\d[\d,]*(\.\d+)?|\.\d+)"#, options: .regularExpression) else { return nil }
        // A cell that is mostly words with a number in it ("Greek only", "Restricted (CC BY-NC)") sorts as words.
        let before = t[..<r.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " ~<>≈≤≥+$€£"))
        guard before.isEmpty, let v = Double(t[r].replacingOccurrences(of: ",", with: "")) else { return nil }
        return (v, String(t[r.upperBound...]))
    }

    /// Seconds, bytes and counts, so that 25 min comes before 3 h, and 900 MB before 2 GB.
    nonisolated private static let units: [String: Double] = [
        "ms": 0.001, "s": 1, "sec": 1, "second": 1, "seconds": 1, "min": 60, "mins": 60, "minute": 60, "minutes": 60, "h": 3600, "hr": 3600, "hrs": 3600, "hour": 3600, "hours": 3600,
        "d": 86_400, "day": 86_400, "days": 86_400, "week": 604_800, "weeks": 604_800, "month": 2_629_800, "months": 2_629_800, "year": 31_557_600, "years": 31_557_600,
        "kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12, "kib": 1024, "mib": 1_048_576, "gib": 1_073_741_824, "k": 1e3, "b": 1e9, "bn": 1e9, "million": 1e6, "billion": 1e9,
        // "5m" beside "30s", "16G" beside "512M", "2T". Meters and grams come out in order among themselves.
        "m": 60, "g": 1e9, "t": 1e12, "mm": 0.06, "cm": 0.6, "km": 60_000, "mg": 1e6, "kg": 1e12,
        "\u{B5}s": 1e-6, "\u{3BC}s": 1e-6, "ns": 1e-9, "tib": 1_099_511_627_776, "pb": 1e15, "thousand": 1e3, "trillion": 1e12, "tn": 1e12]

    /// What a cell counts for when its column is sorted: its number, with its unit.
    nonisolated static func worth(_ s: String) -> Double? {
        guard let p = parted(s) else { return nil }
        // "4 to 5 h" and "4-5 h": the unit stands after the second number.
        let rest = p.rest.replacingOccurrences(of: #"^\s*(to|or|-|\u2013)\s*[\d.,]+"#, with: "", options: .regularExpression)
        guard let r = rest.range(of: #"^\s?[A-Za-z\u00B5\u03BC]+"#, options: .regularExpression) else { return p.value }
        let unit = rest[r].trimmingCharacters(in: .whitespaces)
        // "7 B" is bytes, "7B" and "$7 B" billions; "$5m" is millions.
        let money = s.contains { "$€£".contains($0) }
        if unit == "B", rest.hasPrefix(" "), !money { return p.value }
        if unit == "m", money { return p.value * 1e6 }
        return p.value * (unit == "M" ? 1e6 : units[unit.lowercased()] ?? 1)
    }

    /// A cell to line up on the right: a number with at most a unit or a short word after it, not a sentence that begins with one.
    nonisolated static func figure(_ s: String) -> Bool { parted(s).map { $0.rest.count <= 16 } ?? false }

    /// A column whose filled cells are mostly numbers reads right-aligned, unless the table set an alignment.
    func alignment(_ col: Int) -> HorizontalAlignment.Kind {
        let a = col < table.align.count ? table.align[col] : .leading
        guard a == .leading else { return a }
        let filled = table.rows.compactMap { col < $0.count && !Self.blank($0[col]) ? $0[col] : nil }
        guard filled.count >= 2 else { return a }
        let numeric = filled.filter { Self.figure($0) && TableMedia.find($0) == nil }.count
        return Double(numeric) >= Double(filled.count) * 0.75 ? .trailing : a
    }

    func tapHeader(_ c: Int) {
        if sortCol != c { sortCol = c; ascending = true }
        else if ascending { ascending = false }
        else { sortCol = nil }
    }

    @ViewBuilder func cell(_ s: String, col: Int, header: Bool, width: CGFloat, alignment a: HorizontalAlignment.Kind) -> some View {
        let media = header ? nil : TableMedia.find(s)
        let raw = media?.rest ?? s
        // ==best== marks a cell: tinted green, as a winner in a comparison.
        let best = MarkdownTable.unmarked(raw), marked = !header && best.marked, text = best.text
        let h: HorizontalAlignment = a == .trailing ? .trailing : (a == .center ? .center : .leading)
        let frameAlign: Alignment = a == .trailing ? .trailing : (a == .center ? .center : .leading)
        let body = VStack(alignment: h, spacing: 5) {
            if let media { TableMediaView(media: media, room: max(40, width - side * 2)) }
            if !text.isEmpty || header {
                HStack(spacing: 4) {
                    // ⌘F marks its hits in cells too: the find bar counted a table's matches and went to its row,
                    // but nothing in the table showed where they were.
                    let words = MarkdownText.inline(text), links = CellLinks.find(words)
                    let weight: NSFont.Weight = header || marked ? .semibold : .regular
                    Group {
                        if links.isEmpty {
                            Text(FindInChat.marked(words, findQuery, current: findCurrent))
                                .font(.system(size: size - 1, weight: header || marked ? .semibold : .regular))
                                .foregroundStyle(marked ? Color.green : Color.primary)
                                .lineSpacing(2)
                                .multilineTextAlignment(a == .trailing ? .trailing : (a == .center ? .center : .leading))
                        } else {
                            CellLinks(links: links, table: table, words: words, font: .systemFont(ofSize: size - 1, weight: weight),
                                      marked: marked, alignment: a == .trailing ? .right : (a == .center ? .center : .left),
                                      find: findQuery, current: findCurrent)
                        }
                    }
                        .fixedSize(horizontal: false, vertical: true)
                        // In the cell's margin: beside the word it took the room the word needs.
                        .overlay(alignment: .trailing) {
                            if header && sortCol == col {
                                Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).fixedSize().offset(x: 11)
                            }
                        }
                }
            }
        }
        .padding(.horizontal, side).padding(.vertical, 7)
        .frame(width: width, alignment: frameAlign)
        .frame(maxHeight: Self.testMode == "nofill" ? nil : .infinity, alignment: .top)
        .background(marked ? Color.green.opacity(0.1) : Color.clear)
        if header {
            body.contentShape(Rectangle()).onTapGesture { withAnimation(.snappy(duration: 0.2)) { tapHeader(col) } }
                .help(sortCol == col ? (ascending ? "Sorted low to high: click for high to low" : "Click to go back to the order as written") : "Click to sort by this column")
        } else if Self.testMode == "nosel" {
            body
        } else {
            body.textSelection(.enabled)
        }
    }
}

/// How wide each letter is drawn in the font of a table's cells, measured once per letter.
final class LetterWidths: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var made: [String: LetterWidths] = [:]
    static func of(_ size: Double, strong: Bool) -> LetterWidths {
        lock.lock(); defer { lock.unlock() }
        let key = "\(size) \(strong)"
        if let l = made[key] { return l }
        let l = LetterWidths(NSFont.systemFont(ofSize: size, weight: strong ? .bold : .regular))
        made[key] = l
        return l
    }

    private let font: NSFont
    private let own = NSLock()
    private var kept: [Character: CGFloat] = [:]
    private init(_ font: NSFont) { self.font = font }

    func width(_ c: Character) -> CGFloat {
        own.lock(); defer { own.unlock() }
        if let w = kept[c] { return w }
        let w = (String(c) as NSString).size(withAttributes: [.font: font]).width
        kept[c] = w
        return w
    }
}

/// The width of the transcript's reading column, for content that lays itself out by it (tables).
private struct ReadingWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 640 }
extension EnvironmentValues {
    var readingWidth: CGFloat {
        get { self[ReadingWidthKey.self] }
        set { self[ReadingWidthKey.self] = newValue }
    }
}

// MARK: - Selectable text

/// A run of paragraphs, headings and list items drawn as one native text view, so a drag selects across paragraphs
/// and list items (separate SwiftUI Texts each select only themselves). List items hang under their text through
/// paragraph indents; the word being read aloud gets the same blue mark.
struct SelectableBlocks: NSViewRepresentable {
    let blocks: [MarkdownText.Block]
    var highlight: Int?
    var size: Double
    /// LinkMeta's version: icons and mail providers that landed since redraw the marks.
    var marksVersion = 0
    /// Being read aloud: the first word's index in what is read.
    var readBase: Int? = nil
    /// ⌘F: every hit marked (stronger in the row the find bar is on), drawn over the text like the read-aloud mark.
    var find = ""
    var findCurrent = false
    /// As narrow as its text (a message bubble), not the whole width offered.
    var hug = false

    struct RenderInputs: Equatable {
        let blocks: [MarkdownText.Block]
        let highlight: Int?
        let size: Double
        let marksVersion: Int
    }

    final class Coordinator {
        var rendered: RenderInputs?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> FittingTextView {
        let v = FittingTextView(frame: .zero)
        v.configureLinks()
        return v
    }

    func updateNSView(_ v: FittingTextView, context: Context) {
        v.readBase = readBase
        // The word being read is not part of the text: a new word used to rebuild and lay out the whole paragraph,
        // so the mark lagged (worst while scrolling). It is drawn over the word instead (setReadHighlight).
        let inputs = RenderInputs(blocks: blocks, highlight: nil, size: size, marksVersion: marksVersion)
        // Recreated text attachments compare unequal even when their icons look the same.
        if context.coordinator.rendered != inputs {
            context.coordinator.rendered = inputs
            let (text, words) = Self.built(blocks, size: size, version: marksVersion)
            v.readWords = words
            if v.textStorage?.isEqual(to: text) != true {
                let sel = v.selectedRanges
                v.textStorage?.setAttributedString(text)
                v.textChanged()
                if let len = v.textStorage?.length, sel.allSatisfy({ NSMaxRange($0.rangeValue) <= len }) { v.selectedRanges = sel }
                // New text (more words streamed in, a link's icon arrived, another text size) is another height:
                // SwiftUI keeps the size it measured until told. Untold, the last lines were cut off, or a gap was
                // left under the text, until the window's width changed.
                v.invalidateIntrinsicContentSize()
            }
        }
        v.setReadHighlight(highlight.flatMap { v.readWords.indices.contains($0) ? v.readWords[$0] : nil })
        v.setFind(find, current: findCurrent)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: FittingTextView, context: Context) -> CGSize? {
        // No width offered (an ideal size is asked): the width it has, not a guess.
        var width = max(40, proposal.width ?? (v.bounds.width > 40 ? v.bounds.width : 600))
        if hug { width = min(width, Self.fitWidth(blocks: blocks, size: size, version: marksVersion, width: width)) }
        if RenderProbe.on { RenderProbe.sized(proposal, width: width) }
        LoopBreaker.check()
        // The height of the text these inputs make, not of the text the view holds right now: SwiftUI may ask
        // before it hands the view its new text, and then kept the old height (lines cut off, or a gap under them,
        // until the width changed).
        return CGSize(width: width, height: Self.height(blocks: blocks, size: size, version: marksVersion, width: width))
    }

    struct BuiltKey: Hashable { let blocks: [MarkdownText.Block]; let size: Double; let version: Int }
    struct HeightKey: Hashable { let text: BuiltKey; let width: Int }
    @MainActor private static var builtCache = RecentCache<BuiltKey, (NSMutableAttributedString, [NSRange])>(400)
    @MainActor private static var heightCache = RecentCache<HeightKey, CGFloat>(4000)

    /// Lets the kept texts and sizes go; what is on screen makes its own again when it next needs them.
    @MainActor static func forget() {
        builtCache.removeAll(); heightCache.removeAll(); widthCache.removeAll(); pieceCache.removeAll(); linkCache.removeAll()
    }

    /// The attributed text and word ranges for these blocks, built once.
    @MainActor static func built(_ blocks: [MarkdownText.Block], size: Double, version: Int) -> (NSMutableAttributedString, [NSRange]) {
        let key = BuiltKey(blocks: blocks, size: size, version: version)
        if let hit = builtCache[key] { return hit }
        let made = build(blocks, size: size, asks: version != LinkMeta.still)
        builtCache[key] = made
        return made
    }

    /// The height that text needs at a width, measured once.
    @MainActor static func height(blocks: [MarkdownText.Block], size: Double, version: Int, width: CGFloat) -> CGFloat {
        // Measured at the whole width below it: never a line more than the view can show.
        let key = HeightKey(text: BuiltKey(blocks: blocks, size: size, version: version), width: max(1, Int(width.rounded(.down))))
        if let h = heightCache[key] { return h }
        let h = FittingTextView.measure(built(blocks, size: size, version: version).0, width: CGFloat(key.width))
        heightCache[key] = h
        return h
    }

    @MainActor private static var widthCache = RecentCache<HeightKey, CGFloat>(1000)

    /// The width the text takes when it may use up to `width`: its longest line, for text that hugs its words.
    @MainActor static func fitWidth(blocks: [MarkdownText.Block], size: Double, version: Int, width: CGFloat) -> CGFloat {
        let key = HeightKey(text: BuiltKey(blocks: blocks, size: size, version: version), width: max(1, Int(width.rounded(.down))))
        if let w = widthCache[key] { return w }
        let w = min(width, FittingTextView.usedWidth(built(blocks, size: size, version: version).0, width: CGFloat(key.width)) + 1)
        widthCache[key] = w
        return w
    }

    /// The attributed text and, in order, the range of every word read aloud speaks (a bullet's dot isn't one; a
    /// numbered item's number is). `asks`: a link's icon and an address's provider are looked up when they aren't known.
    @MainActor static func build(_ blocks: [MarkdownText.Block], size: Double, marks: Bool = true, asks: Bool = true) -> (NSMutableAttributedString, [NSRange]) {
        // Block by block, each one kept: while an answer streams only its last block changes, so only that one is
        // parsed and searched for links again (the whole answer was, on every word).
        let out = NSMutableAttributedString()
        var words: [NSRange] = []
        let base = NSFont.systemFont(ofSize: size)
        let version = !marks ? -1 : asks ? LinkMeta.shared.version : LinkMeta.still
        for (i, b) in blocks.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: base])) }
            let spacing: CGFloat = i == 0 ? 0 : (b.isItem && blocks[i - 1].isItem ? 4 : 10)
            let key = PieceKey(block: b, size: size, spacing: spacing, version: version)
            let piece: (NSAttributedString, [NSRange])
            if let hit = pieceCache[key] { piece = hit } else {
                let one = NSMutableAttributedString()
                var w: [NSRange] = []
                appendBlock(b, to: one, words: &w, size: size, spacingBefore: spacing)
                let made = marks ? decorateLinks(one, words: w, size: size, asks: asks) : (one, w)
                piece = (NSAttributedString(attributedString: made.0), made.1)
                pieceCache[key] = piece
            }
            let at = out.length
            out.append(piece.0)
            words += piece.1.map { NSRange(location: $0.location + at, length: $0.length) }
        }
        return (out, words)
    }

    struct PieceKey: Hashable { let block: MarkdownText.Block; let size: Double; let spacing: CGFloat; let version: Int }
    @MainActor private static var pieceCache = RecentCache<PieceKey, (NSAttributedString, [NSRange])>(2000)

    /// Links get their site's icon in front, email addresses their mail provider's mark and a click that opens that
    /// account's inbox. The mark sits against the link's first letter (no space), so word counts don't change.
    /// Link detection is slow (it showed in the freeze of 5 Dec 2026): one detector, and each text's matches kept.
    @MainActor private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    @MainActor private static var linkCache = RecentCache<String, [NSTextCheckingResult]>(600)
    @MainActor static func linkMatches(_ s: String) -> [NSTextCheckingResult] {
        if let hit = linkCache[s] { return hit }
        let found = detector?.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) ?? []
        linkCache[s] = found
        return found
    }

    @MainActor static func decorateLinks(_ out: NSMutableAttributedString, words: [NSRange], size: Double, asks: Bool) -> (NSMutableAttributedString, [NSRange]) {
        let text = out.string as NSString
        // Bare addresses and web links become links (code spans aside).
        do {
            for m in Self.linkMatches(out.string) {
                guard m.range.location < out.length, let url = m.url, out.attribute(.link, at: m.range.location, effectiveRange: nil) == nil else { continue }
                if let f = out.attribute(.font, at: m.range.location, effectiveRange: nil) as? NSFont, f.isFixedPitch { continue }
                out.addAttribute(.link, value: url, range: m.range)
            }
        }
        // A chat named by its whole title is one too (ChatTags.swift).
        for (r, id) in ChatTags.find(out.string, picks: false) where out.attribute(.link, at: r.location, effectiveRange: nil) == nil {
            if let f = out.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont, f.isFixedPitch { continue }
            out.addAttribute(.link, value: ChatTags.url(id), range: r)
        }
        var spans: [(NSRange, URL)] = []
        out.enumerateAttribute(.link, in: NSRange(location: 0, length: out.length)) { v, r, _ in
            if let u = (v as? URL) ?? (v as? String).flatMap(URL.init(string:)) { spans.append((r, u)) }
        }
        var words = words
        let meta = LinkMeta.shared
        let markSize = CGFloat(size) * 0.93
        for (r, url) in spans.reversed() {
            var image: NSImage, tip: String, target: URL = url
            if ChatTags.names(url) {
                // One that is gone is only words.
                guard let c = ChatTags.chat(url) else { out.removeAttribute(.link, range: r); continue }
                (image, tip, target) = (ChatTags.mark(c, size: markSize), "“\(c.asked)” in \(ChatTags.place(c))\nClick to open this chat", ChatTags.url(c.id))
            } else if url.scheme == "mailto" || url.absoluteString.contains("@") && url.host == nil {
                let email = url.absoluteString.replacingOccurrences(of: "mailto:", with: "").components(separatedBy: "?").first ?? ""
                let p = meta.provider(for: email, asks: asks)
                let mk = (p ?? .custom).mark
                image = LinkMeta.mark(image: nil, letter: p == nil ? "@" : mk.letter, color: p == nil ? .secondaryLabelColor : mk.color, size: markSize)
                if let p, let inbox = p.inboxURL(for: email) {
                    target = inbox
                    tip = "\(email) · \(p.name)" + (meta.mxHost(for: email).map { $0.isEmpty ? "" : " (MX \($0))" } ?? "") + "\nClick to open this inbox"
                } else {
                    tip = email + (p.map { " · " + $0.name } ?? "")
                }
            } else if let host = url.host {
                let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                image = LinkMeta.mark(image: meta.icon(for: host, asks: asks), letter: String(h.prefix(1)), color: .secondaryLabelColor, size: markSize)
                tip = url.absoluteString
            } else { continue }
            let att = NSTextAttachment()
            att.image = image
            att.bounds = CGRect(x: 0, y: -2.5, width: image.size.width, height: image.size.height)
            let mark = NSMutableAttributedString(attachment: att)
            mark.addAttributes([.link: target, .toolTip: tip], range: NSRange(location: 0, length: mark.length))
            out.addAttributes([.link: target, .toolTip: tip], range: r)
            // Held to the link's first letter: a line could end with the icon alone, its words on the next (26 Dec 2026).
            mark.append(NSAttributedString(string: "\u{2060}", attributes: out.attributes(at: r.location, effectiveRange: nil)))
            out.insert(mark, at: r.location)
            for i in words.indices where words[i].location >= r.location { words[i].location += mark.length }
        }
        return (out, words)
    }

    static func buildPlain(_ blocks: [MarkdownText.Block], size: Double) -> (NSMutableAttributedString, [NSRange]) {
        let out = NSMutableAttributedString()
        var words: [NSRange] = []
        let base = NSFont.systemFont(ofSize: size)
        for (i, b) in blocks.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: base])) }
            appendBlock(b, to: out, words: &words, size: size, spacingBefore: i == 0 ? 0 : (b.isItem && blocks[i - 1].isItem ? 4 : 10))
        }
        return (out, words)
    }

    /// One paragraph, heading, list item or quote, with its paragraph style and the ranges of its spoken words.
    static func appendBlock(_ b: MarkdownText.Block, to out: NSMutableAttributedString, words: inout [NSRange], size: Double, spacingBefore: CGFloat) {
        let base = NSFont.systemFont(ofSize: size)
        let indentStep: CGFloat = 20
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        para.paragraphSpacingBefore = spacingBefore
        var marker: String? = nil, markerIsWord = false, body = "", font = base, level = 0
        switch b {
        case .para(let t): body = t
        case .heading(let t, let l):
            body = t
            font = NSFont.systemFont(ofSize: l <= 2 ? size + 3 : size + 1, weight: .semibold)
        case .bullet(let t, let l): marker = l == 0 ? "•" : "◦"; body = t; level = l
        case .number(let m, let t, let l): marker = m; markerIsWord = true; body = t; level = l
        case .quote(let t):
            body = t
            // A bar down the left side and some air, drawn by AppKit's text block.
            let block = NSTextBlock()
            block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
            block.setBorderColor(NSColor.controlAccentColor.withAlphaComponent(0.55), for: .minX)
            block.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
            block.setWidth(2, type: .absoluteValueType, for: .padding, edge: .minY)
            block.setWidth(2, type: .absoluteValueType, for: .padding, edge: .maxY)
            para.textBlocks = [block]
        }
        if let marker {
            let lead = CGFloat(level) * indentStep
            let textAt = lead + (markerIsWord ? 24 : 16)
            para.firstLineHeadIndent = lead
            para.headIndent = textAt
            para.tabStops = [NSTextTab(textAlignment: .left, location: textAt)]
            let start = out.length
            out.append(NSAttributedString(string: marker + "\t", attributes: [
                .font: markerIsWord ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular) : base,
                .foregroundColor: NSColor.secondaryLabelColor]))
            if markerIsWord { words.append(NSRange(location: start, length: (marker as NSString).length)) }
        }
        let bodyStart = out.length
        if case .quote = b {
            let q = NSMutableAttributedString(attributedString: inline(body, font: font))
            q.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: q.length))
            // Links keep their color.
            q.enumerateAttribute(.link, in: NSRange(location: 0, length: q.length)) { v, r, _ in
                if v != nil { q.addAttribute(.foregroundColor, value: NSColor.linkColor, range: r) }
            }
            out.append(q)
        } else {
            out.append(inline(body, font: font))
        }
        let added = (out.string as NSString).substring(with: NSRange(location: bodyStart, length: out.length - bodyStart))
        for r in ReadAloud.wordRanges(added) { words.append(NSRange(location: bodyStart + r.location, length: r.length)) }
        out.addAttribute(.paragraphStyle, value: para, range: NSRange(location: bodyStart - (marker.map { ($0 as NSString).length + 1 } ?? 0),
                                                                      length: out.length - bodyStart + (marker.map { ($0 as NSString).length + 1 } ?? 0)))
    }

    /// Inline markdown (bold, italics, code, links) as AppKit attributes.
    static func inline(_ s: String, font: NSFont) -> NSAttributedString {
        inline(MarkdownText.inline(s), font: font)
    }

    static func inline(_ a: AttributedString, font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in a.runs {
            let text = String(a[run.range].characters)
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.labelColor]
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    f = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                    attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.07)
                }
                var traits: NSFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if intent.contains(.emphasized) { traits.insert(.italic) }
                if !traits.isEmpty {
                    let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(traits))
                    f = NSFont(descriptor: d, size: f.pointSize) ?? f
                }
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            if let link = run.link { attrs[.link] = link }
            if let link = run.link, link.isFileURL {
                // A file or folder chip: its Finder icon in front, the full path in the tooltip.
                attrs[.toolTip] = link.path
                let icon = NSWorkspace.shared.icon(forFile: link.path)
                let s = font.pointSize * 0.95
                let img = NSImage(size: NSSize(width: s + 3, height: s), flipped: false) { _ in
                    icon.draw(in: NSRect(x: 0, y: 0, width: s, height: s)); return true
                }
                let att = NSTextAttachment(); att.image = img; att.bounds = CGRect(x: 0, y: -2.5, width: s + 3, height: s)
                let mark = NSMutableAttributedString(attachment: att)
                mark.addAttributes([.link: link, .toolTip: link.path], range: NSRange(location: 0, length: mark.length))
                out.append(mark)
                // On the line of its name, as a web link's icon is (decorateLinks).
                out.append(NSAttributedString(string: "\u{2060}", attributes: attrs.merging([.font: f]) { $1 }))
            }
            attrs[.font] = f
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        return out
    }
}

/// For the render tests: who asks text views for their size at a narrow or unknown width.
@MainActor
enum RenderProbe {
    static let on = ProcessInfo.processInfo.arguments.contains("--render-torture")
    static var narrow = 0, unspecified = 0, total = 0
    static var stacks: [String] = []
    static func sized(_ p: ProposedViewSize, width: CGFloat) {
        total += 1
        if p.width == nil { unspecified += 1 } else if (p.width ?? 0) < 120 { narrow += 1 } else { return }
        if stacks.count < 4 {
            let frames = Thread.callStackSymbols.prefix(60).compactMap { l -> String? in
                guard let r = l.range(of: #"\$s[0-9A-Za-z_]+"#, options: .regularExpression) ?? l.range(of: #"0x[0-9a-f]+ .*$"#, options: .regularExpression) else { return nil }
                return String(l[r]).prefix(140).description
            }
            stacks.append("proposal \(p.width.map { String(format: "%.0f", $0) } ?? "nil") x \(p.height.map { String(format: "%.0f", $0) } ?? "nil"):\n  " + frames.joined(separator: "\n  "))
        }
    }
}

extension String {
    /// The words alone: without the place an icon takes in the text (U+FFFC) and what holds it to its link (U+2060). Copies
    /// and quotes had them, and other apps and agents showed them as odd signs (26 Dec 2026).
    var withoutMarks: String {
        guard unicodeScalars.contains(where: { $0 == "\u{FFFC}" || $0 == "\u{2060}" }) else { return self }
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: unicodeScalars.filter { $0 != "\u{FFFC}" && $0 != "\u{2060}" })
        return String(kept)
    }
}

/// Linked table cells and paragraphs use the same text layout for drawing,
/// selection, pointer feedback and the position of the browser picker.
class LinkTextView: NSTextView {
    func configureLinks() {
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        isVerticallyResizable = false
        isHorizontallyResizable = false
        linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func linkAnchor(_ index: Int) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer, let n = textStorage?.length,
              index >= 0, index < n else { return nil }
        let glyph = lm.glyphIndexForCharacter(at: index)
        return lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let storage = textStorage, let lm = layoutManager, let tc = textContainer, !visibleRect.isEmpty else { return }
        let origin = textContainerOrigin
        let visible = lm.glyphRange(forBoundingRect: visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: tc)
        guard visible.length > 0 else { return }
        let range = lm.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        storage.enumerateAttribute(.link, in: range) { value, run, _ in
            guard value != nil else { return }
            let glyphs = lm.glyphRange(forCharacterRange: run, actualCharacterRange: nil)
            lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { rect, _ in
                let box = rect.offsetBy(dx: origin.x, dy: origin.y).intersection(self.visibleRect)
                if !box.isEmpty { self.addCursorRect(box, cursor: .pointingHand) }
            }
        }
    }

    /// A file link opens in the side panel, a web link in your browser (FileLinks).
    override func clicked(onLink link: Any, at charIndex: Int) {
        opened = true
        if let u = (link as? URL) ?? (link as? String).flatMap({ URL(string: $0) }), FileLinks.open(u, from: self, at: linkAnchor(charIndex)) { return }
        super.clicked(onLink: link, at: charIndex)
    }

    /// A selected link can still be clicked without interfering with a drag.
    override func mouseDown(with event: NSEvent) {
        let plain = event.clickCount == 1 && event.modifierFlags.isDisjoint(with: [.shift, .command, .option, .control])
        let marked = selectedRange(), link = plain && marked.length > 0 ? linkUnder(convert(event.locationInWindow, from: nil)) : nil
        opened = false
        super.mouseDown(with: event)
        // A press on marked words is the beginning of a drag for AppKit: let go at the same spot, a link among them only lost its mark
        // and didn't open. A right-click marks the word, so after one the link seemed dead (Minas, 27 Dec 2026).
        if let link, !opened, NSLocationInRange(link.at, marked), let up = NSApp.currentEvent, up.type == .leftMouseUp,
           hypot(up.locationInWindow.x - event.locationInWindow.x, up.locationInWindow.y - event.locationInWindow.y) < 4 { clicked(onLink: link.url, at: link.at) }
    }

    /// The link under a point of this view: not one whose line only ends before it.
    func link(at p: NSPoint) -> URL? { linkUnder(p)?.url }
    private func linkUnder(_ p: NSPoint) -> (url: URL, at: Int)? {
        guard let ts = textStorage, let lm = layoutManager, let tc = textContainer, lm.numberOfGlyphs > 0 else { return nil }
        let at = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y), g = lm.glyphIndex(for: at, in: tc)
        guard lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).insetBy(dx: -2, dy: -3).contains(at) else { return nil }
        let i = lm.characterIndexForGlyph(at: g)
        guard i < ts.length, let v = ts.attribute(.link, at: i, effectiveRange: nil) else { return nil }
        return (v as? URL ?? (v as? String).flatMap(URL.init(string:))).map { ($0, i) }
    }
    /// The press being followed opened a link.
    private var opened = false

    /// Goes up with every new text (a new font size keeps the length): the render checks key their sizes on it, and on
    /// the view's own number (another view can sit where one that is gone was in memory).
    private(set) var textVersion = 0
    func textChanged() {
        textVersion += 1
        window?.invalidateCursorRects(for: self)
    }

    /// ⌘F's hits in this text, marked with a temporary attribute (no relayout, the height stays).
    private var findRanges: [NSRange] = []
    private var findKey = ""
    func setFind(_ q: String, current: Bool) {
        let key = "\(q)|\(current)|\(textVersion)"
        guard key != findKey, let lm = layoutManager, let ts = textStorage else { return }
        findKey = key
        for r in findRanges where NSMaxRange(r) <= ts.length { lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: r) }
        findRanges = []
        guard q.count >= 2 else { return }
        let s = ts.string as NSString
        var from = 0
        while from < s.length, findRanges.count < 400 {
            let r = s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: s.length - from))
            if r.location == NSNotFound { break }
            lm.addTemporaryAttribute(.backgroundColor, value: (current ? NSColor.systemOrange.withAlphaComponent(0.55) : NSColor.systemYellow.withAlphaComponent(0.35)),
                                     forCharacterRange: r)
            findRanges.append(r)
            from = NSMaxRange(r)
        }
    }

    /// Given another size, a text view scrolls whatever it is in to where it thinks you were: every text in view pulled
    /// the chat its own way when the side panel opened. The page holds its place itself (ScrollFollow).
    private var resizing = false
    override func setFrameSize(_ newSize: NSSize) {
        let inside = resizing           // it calls itself
        resizing = true
        super.setFrameSize(newSize)
        resizing = inside
    }
    override func scrollToVisible(_ rect: NSRect) -> Bool { resizing ? false : super.scrollToVisible(rect) }
}

/// A text view that reports the height its text needs at a given width.
final class FittingTextView: LinkTextView {
    /// ⌘C, the Copy menu and a drag: the plain words without the icons' places.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let ok = super.writeSelection(to: pboard, types: types)
        if ok, let s = pboard.string(forType: .string), s != s.withoutMarks { pboard.setString(s.withoutMarks, forType: .string) }
        return ok
    }

    /// While it is read aloud: where each spoken word is in this text, and the first one's index in what is read.
    var readWords: [NSRange] = []
    var readBase: Int?

    /// The spoken word at a character, as an index in what is read.
    func readIndex(at char: Int) -> Int? {
        guard let base = readBase, let i = readWords.lastIndex(where: { $0.location <= char }) else { return nil }
        return base + i
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2, ReadAloud.shared.key != nil else { return }
        let i = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        if let n = readIndex(at: i) { ReadAloud.shared.seek(to: n) }
    }

    /// A right-click on a file or folder chip, a chat or a web link: what to do with it.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let url = link(at: convert(event.locationInWindow, from: nil)), url.isFileURL || ChatTags.names(url) || Browsers.isWeb(url) else {
            return super.menu(for: event)
        }
        let m = NSMenu()
        func item(_ title: String, _ action: @escaping () -> Void) {
            let it = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            let target = MenuAction(action); it.target = target; it.representedObject = target
            m.addItem(it)
        }
        if ChatTags.names(url) {
            guard let c = ChatTags.chat(url) else { return super.menu(for: event) }
            item("Open") { ChatTags.open(c) }
            item("Open in Its Own Window") { ChatWindows.shared.show(c.id) }
            if let id = ChatWindows.shared.chat(of: window) ?? AppModel.shared.selectedSession?.id, id != c.id {
                item("Add to Message") { let n = ChatTags.label(c); ChatTags.remember(n, c.id); ComposerBus.shared.insert("@" + n + " ", into: id) }
            }
            return m
        }
        if Browsers.isWeb(url) {
            Browsers.items(for: url).forEach(m.addItem)
            m.addItem(.separator())
            item("Copy Link") { Browsers.copy(url) }
            if selectedRange().length > 0 { item("Copy") { [weak self] in self?.copy(nil) } }
            if let id = ChatWindows.shared.chat(of: window) ?? AppModel.shared.selectedSession?.id {
                item("Add to Message") { ComposerBus.shared.insert(url.absoluteString + " ", into: id) }
            }
            return Browsers.shown(m)
        }
        item("Open") { NSWorkspace.shared.open(url) }
        item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        m.addItem(.separator())
        item("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.path, forType: .string) }
        item("Copy Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.lastPathComponent, forType: .string) }
        // The chat it is in, also when that has a window of its own.
        if let id = ChatWindows.shared.chat(of: window) ?? AppModel.shared.selectedSession?.id {
            item("Add to Message") { ComposerBus.shared.insert(url.path, into: id) }
        }
        return m
    }

    /// The word being read aloud, marked with a temporary attribute: drawn on top of the laid-out text, no relayout,
    /// so it keeps up with the voice and stays on its word while the page scrolls.
    private var readHighlight: NSRange?

    func setReadHighlight(_ r: NSRange?) {
        guard r != readHighlight, let lm = layoutManager, let ts = textStorage else { return }
        if let old = readHighlight, NSMaxRange(old) <= ts.length { lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old) }
        if let r, NSMaxRange(r) <= ts.length {
            lm.addTemporaryAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.3), forCharacterRange: r)
        }
        readHighlight = r
    }

    /// Heights measured for the current text, by width. SwiftUI asks for sizes many times per pass at several widths;
    /// laying out the shown text again for each one (and resizing its own container, which asked SwiftUI to measure
    /// again) froze the app for minutes on 5 Dec 2026. Measuring happens on a scratch copy, once per width.
    private var measured: [Int: CGFloat] = [:]
    private(set) lazy var serial: Int = { Self.made += 1; return Self.made }()
    private static var made = 0
    override func textChanged() { measured.removeAll(); readHighlight = nil; super.textChanged() }

    func height(for width: CGFloat) -> CGFloat {
        let w = max(1, Int(width.rounded()))
        if let h = measured[w] { return h }
        guard let ts = textStorage else { return 0 }
        let h = Self.measure(ts, width: CGFloat(w))
        if measured.count > 24 { measured.removeAll() }
        measured[w] = h
        return h
    }

    private static let scratchStorage = NSTextStorage()
    private static let scratchLayout: NSLayoutManager = {
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        scratchStorage.addLayoutManager(lm)
        return lm
    }()

    static func measure(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let lm = scratchLayout
        guard let tc = lm.textContainers.first else { return 0 }
        tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        scratchStorage.setAttributedString(text)
        lm.ensureLayout(for: tc)
        return ceil(lm.usedRect(for: tc).height)
    }

    /// The width the text's longest line takes when laid out at `width`.
    static func usedWidth(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let lm = scratchLayout
        guard let tc = lm.textContainers.first else { return width }
        tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        scratchStorage.setAttributedString(text)
        lm.ensureLayout(for: tc)
        return ceil(lm.usedRect(for: tc).width)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height(for: bounds.width > 0 ? bounds.width : 600)) }


}

// MARK: - Quotes

/// The quotes waiting to go with the next message: one card each, a bar at the left, one line (a click shows all), × removes it.
struct QuoteStrip: View {
    @Binding var quotes: [String]

    var body: some View {
        if !quotes.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(quotes.enumerated()), id: \.offset) { i, q in
                    QuoteCard(text: q) { quotes.remove(at: i) }
                }
            }
        }
    }
}

struct QuoteCard: View {
    let text: String
    var remove: (() -> Void)? = nil
    @State private var expanded = false

    /// A link by its words: its address goes with the message, for the agent.
    static func shown(_ text: String) -> String {
        text.contains("](") ? text.replacingOccurrences(of: #"\[([^\]\n]+)\]\((?:<[^>\n]*>|[^)\s]*)\)"#, with: "$1", options: .regularExpression) : text
    }

    var body: some View {
        // In the composer (remove is set): one line in the input's font, ending in … (25 Dec 2026, Minas).
        let one = remove != nil && !expanded
        let words = Self.shown(text)
        HStack(alignment: one ? .center : .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1).fill(Theme.text3).frame(width: 2)
            Text(one ? words.split(whereSeparator: \.isNewline).joined(separator: " ") : words)
                .font(remove != nil ? .body : .callout).foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : one ? 1 : 3).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.snappy(duration: 0.15)) { expanded.toggle() } }
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Theme.text3).help("Remove the quote")
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
        .help(expanded ? "" : "Click to see all of it")
    }
}

enum QuotedText {
    /// A message's leading markdown quotes ("> " lines, blank lines between) and the text after them.
    static func split(_ text: String) -> (quotes: [String], rest: String) {
        var quotes: [String] = [], cur: [String] = []
        var lines = text.components(separatedBy: "\n")[...]
        while let l = lines.first {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(">") {
                cur.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))
            } else if t.isEmpty {
                if !cur.isEmpty { quotes.append(cur.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)); cur = [] }
            } else { break }
            lines = lines.dropFirst()
        }
        if !cur.isEmpty { quotes.append(cur.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)) }
        return (quotes.filter { !$0.isEmpty }, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// A menu item's closure (NSMenuItem wants a target and a selector).
final class MenuAction: NSObject {
    let action: () -> Void
    init(_ a: @escaping () -> Void) { action = a }
    @objc func run() { action() }
}
