import SwiftUI
import AppKit
import AVFoundation

// The widgets of a reply on the chat's own page (Look.files == .page): the same as in ArtifactWidgets.swift, with no card
// behind them and nothing that scrolls inside. Their controls show under the pointer. The models that play and pick are
// the ones the cards use.

/// The width of `n` things in a row, all the same: as wide as fits, at most `most`; when that is under `least`, they wrap.
enum QuietRow {
    static func each(_ n: Int, in width: CGFloat, gap: CGFloat, least: CGFloat, most: CGFloat) -> CGFloat {
        guard n > 0, width > 0 else { return least }
        for perRow in stride(from: n, through: 1, by: -1) {
            let w = (width - gap * CGFloat(perRow - 1)) / CGFloat(perRow)
            if w >= least { return min(most, w).rounded(.down) }
        }
        return min(width, least).rounded(.down)
    }

    /// Columns for two to six pictures to pick from: side by side up to three, else in two rows.
    static func columns(_ n: Int, shape: CGFloat) -> Int { n <= 3 ? max(1, n) : n == 4 ? (shape < 0.8 ? 4 : 2) : 3 }
}

/// The main button of a card in the chat: a word on ink.
struct InkWord: View {
    let title: String
    var help = ""
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(enabled ? Theme.onInk : Theme.text3)
                .padding(.horizontal, 12).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(enabled ? Theme.ink.opacity(hovering ? 0.82 : 1) : Theme.soft))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// A widget in a reply.
struct WidgetInReply: View {
    let ref: ArtifactRef
    let place: FilePlace
    let pointer: Bool
    @Environment(\.readingWidth) private var width

    var body: some View {
        if ref.widget == .desktop {
            if ref.isPage, let u = ref.options["url"].flatMap(URL.init(string:)), u.scheme?.hasPrefix("http") == true {
                LiveInReply(page: LivePages.shared.page(place, ref, u, .remote), width: width)
            } else if let u = ref.options["url"].flatMap(URL.init(string:)), u.scheme?.hasPrefix("http") == true {
                // Live: you can click and type in it. The wheel is the desktop's once you have clicked into it.
                AddressPage(page: LivePages.shared.page(place, ref, u, .remote), width: width)
                    .frame(maxWidth: .infinity).frame(height: min(560, (width * 0.62).rounded()))
                    .pictureEdge()
            } else { WidgetNote(text: "No desktop address in the tag.") }
        } else {
            ArtifactWidgetBody(ref: ref, quiet: true, pointer: pointer).environment(\.widgetChat, place.chat).environment(\.widgetPlace, place)
        }
    }
}

private struct WidgetChatKey: EnvironmentKey { static let defaultValue: UUID? = nil }
private struct WidgetPlaceKey: EnvironmentKey { static let defaultValue: FilePlace? = nil }
private struct FileActionsKey: EnvironmentKey { nonisolated(unsafe) static let defaultValue: FileActions? = nil }
extension EnvironmentValues {
    /// What can be done with it, for a widget that has the buttons in a line of its own.
    var fileActions: FileActions? {
        get { self[FileActionsKey.self] }
        set { self[FileActionsKey.self] = newValue }
    }
    /// Where in the chat it stands, for what is chosen in its ⋯ menu.
    var widgetPlace: FilePlace? {
        get { self[WidgetPlaceKey.self] }
        set { self[WidgetPlaceKey.self] = newValue }
    }
    /// The chat a widget belongs to, wherever it stands: its answers go there.
    var widgetChat: UUID? {
        get { self[WidgetChatKey.self] }
        set { self[WidgetChatKey.self] = newValue }
    }
}

struct QuietWidget: View {
    let ref: ArtifactRef
    let pointer: Bool
    @Environment(\.readingWidth) private var width

    var body: some View {
        if !ref.paths.contains(where: { FileManager.default.fileExists(atPath: $0) }) {
            Text(KeptFiles.gone(ref.paths.first ?? "", many: ref.paths.count > 1)).font(.system(size: 12)).foregroundStyle(Theme.text3)
        } else {
            switch ref.widget {
            case .compare?:
                if ref.pictures { PictureCompare(ref: ref, width: width, pointer: pointer) } else { QuietCompare(ref: ref, width: width, pointer: pointer) }
            case .carousel?: QuietCarousel(ref: ref, width: width, pointer: pointer)
            case .screens?: QuietScreens(ref: ref, width: width)
            case .shorts?: QuietShorts(ref: ref, width: width)
            case .choose?: QuietChoose(ref: ref, width: width)
            default: EmptyView()
            }
        }
    }
}

/// A file's name in a picker or a strip: gray, the open one in ink.
private struct Choice: View {
    let title: String
    let on: Bool
    var light = false
    let pick: () -> Void
    var body: some View {
        Button(action: pick) {
            Text(title).font(.system(size: 12, weight: on ? .medium : .regular)).fixedSize()
                .foregroundStyle(light ? Color.white.opacity(on ? 1 : 0.6) : on ? Theme.text1 : Theme.text3)
                .padding(.horizontal, 5).frame(height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Issues

/// An issue on one line: a circle, a dot when it matters more, the title. Under the pointer Start and its id.
struct IssueOnPage: View {
    let issue: LinearIssue
    @State private var hovering = false
    private var hub: LinearHub { LinearHub.shared }
    private var row: LinearWidgetRow { LinearWidgetRow(issue: issue) }
    private var done: Bool { !issue.open }

    var body: some View {
        HStack(spacing: 13) {
            Button { toggle() } label: {
                ZStack {
                    if done {
                        Circle().fill(Theme.done)
                        Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(Theme.onInk)
                    } else {
                        Circle().strokeBorder(Theme.text3.opacity(hovering ? 1 : 0.75), lineWidth: 1.2)
                        if issue.statusType == "started" { Circle().trim(from: 0, to: 0.5).fill(Theme.text3).rotationEffect(.degrees(-90)).padding(3) }
                    }
                }
                .frame(width: 14, height: 14).contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain).help(done ? "Mark not done" : "Mark done")
            Text(issue.title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail).foregroundStyle(done ? Theme.text3 : Theme.text1).strikethrough(done, color: Theme.text3)
                // Between the circle and the title, so the titles stay in one line down the list.
                .overlay(alignment: .leading) {
                    if !done, issue.priority == 1 || issue.priority == 2 {
                        Circle().fill(issue.priority == 1 ? Theme.failed : Theme.needsYou).frame(width: 5, height: 5).offset(x: -9)
                            .accessibilityLabel(issue.priority == 1 ? "Urgent" : "High")
                    }
                }
            Spacer(minLength: 8)
            if hovering {
                Text(issue.id).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
                if !done { WordButton(title: "Start", help: "A chat that works on it", strong: true) { row.start() } }
            }
        }
        .frame(height: 32)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if let u = issue.url.flatMap(URL.init(string:)) { Browsers.open(u) } }
        .help("\(issue.id), \(issue.status)" + (issue.project.map { ", " + $0 } ?? "") + ". Click to open it in Linear")
        .contextMenu {
            Button("Start a Chat on It") { row.start() }
            Button(done ? "Mark Not Done" : "Mark Done") { toggle() }
            if let u = issue.url.flatMap(URL.init(string:)) { Button("Open in Linear") { Browsers.open(u) } }
            Button("Copy \(issue.id)") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(issue.id, forType: .string) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(issue.title)
        .accessibilityAction(named: "Start a chat on it") { row.start() }
    }

    private func toggle() { Task { await hub.set(issue.id, state: done ? "unstarted" : "completed") } }
}

// MARK: - Pick one

struct QuietChoose: View {
    let ref: ArtifactRef
    let width: CGFloat
    @Environment(\.widgetChat) private var chat
    @State private var picked: String?
    @State private var problem: String?

    var body: some View {
        let first = FilePictures.own(ref.paths[0], width: width), shape = first.height > 0 ? first.width / first.height : 1.6
        let columns = QuietRow.columns(ref.paths.count, shape: shape), gap: CGFloat = 14
        let w = ((width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        VStack(alignment: .leading, spacing: 10) {
            if let q = ref.question { Text(q).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text1).fixedSize(horizontal: false, vertical: true) }
            ForEach(Array(stride(from: 0, to: ref.paths.count, by: columns)), id: \.self) { row in
                HStack(alignment: .top, spacing: gap) {
                    ForEach(row..<min(row + columns, ref.paths.count), id: \.self) { i in option(i, w) }
                }
            }
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(Theme.text3) }
        }
        .onAppear { if picked == nil { picked = ArtifactWidgets.earlierPick(ref, in: chat) } }
    }

    private func option(_ i: Int, _ w: CGFloat) -> some View {
        let path = ref.paths[i], mine = picked == path, here = FileManager.default.fileExists(atPath: path)
        let s = here ? FilePictures.shown(FilePictures.own(path, width: w), width: w) : CGSize(width: w, height: (w / 1.6).rounded())
        return VStack(alignment: .leading, spacing: 2) {
            WidgetImage(path: path, maxPixel: FilePictures.pixels(s))
                .frame(width: s.width, height: s.height)
                .pictureEdge()
                .overlay { if mine { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ink, lineWidth: 1.5).padding(-3) } }
                .contentShape(Rectangle())
                .onTapGesture { if here { ArtifactWidgets.showInPanel(ArtifactRef(path: path)) } }
                .accessibilityLabel(ArtifactWidgets.fileWords(path))
            HStack(spacing: 6) {
                Text(String(UnicodeScalar(UInt8(65 + min(i, 25))))).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text2)
                Text(ArtifactWidgets.fileWords(path)).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle).help((path as NSString).lastPathComponent)
                Spacer(minLength: 4)
                if mine { Label("Picked", systemImage: "checkmark").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text1).fixedSize() }
                else if picked == nil { WordButton(title: "Pick", help: "Tells the agent \"I pick \((path as NSString).lastPathComponent)\"", strong: true) { pick(path) }.disabled(!here).padding(.trailing, -7) }
            }
            .frame(width: w, height: 26)
        }
        .opacity(picked != nil && !mine ? 0.45 : 1)
    }

    private func pick(_ path: String) {
        if ArtifactWidgets.send("I pick \(URL(fileURLWithPath: path).lastPathComponent)", for: ref, in: chat) {
            withAnimation(.snappy(duration: 0.2)) { picked = path }
            problem = nil
        } else {
            problem = "Open the chat this came from, then pick."
        }
    }
}

// MARK: - Compare

/// Two videos on one clock. The bar with play, the time, the sound and the layout shows under the pointer.
struct QuietCompare: View {
    let ref: ArtifactRef
    let width: CGFloat
    let pointer: Bool
    @StateObject private var model: CompareModel
    @State private var side: Bool
    @State private var split: CGFloat = 0.5
    @State private var own: CGSize?

    init(ref: ArtifactRef, width: CGFloat, pointer: Bool) {
        self.ref = ref
        self.width = width
        self.pointer = pointer
        _model = StateObject(wrappedValue: CompareModel(paths: ref.paths))
        _side = State(initialValue: ref.compareSide)
    }

    var body: some View {
        let url = URL(fileURLWithPath: ref.paths[0]), stamp = FileStamp.of(url)
        let shape = own ?? FileSizes.shared.shape(ref.paths[0], stamp) ?? CGSize(width: 1600, height: 900)
        // The size one video has; side by side each has half of the width.
        let one = FilePictures.shown(shape, width: side ? (width - 2) / 2 : width), stage = CGSize(width: side ? one.width * 2 + 2 : one.width, height: one.height)
        let names = ref.paths.map { p in (p as NSString).lastPathComponent + (FileManager.default.fileExists(atPath: p) ? "" : " (not on this Mac)") }
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                CompareStage(a: model.a, b: model.b, side: side, split: split, clear: true)
                if !side { WipeHandle().position(x: stage.width * split, y: stage.height / 2) }
                Color.white.opacity(0.001).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in if !side { split = min(1, max(0, v.location.x / max(1, stage.width))) } }
                        .onEnded { v in if side, abs(v.translation.width) < 4, abs(v.translation.height) < 4 { model.toggle() } })
                SideLabels(sides: ref.sides, width: stage.width, split: side ? nil : split)
            }
            .frame(width: stage.width, height: stage.height)
            .overlay(alignment: .bottom) {
                let on = pointer || !model.playing && model.clock.time == 0
                QuietCompareBar(model: model, clock: model.clock, sides: ref.sides, side: $side).opacity(on ? 1 : 0).allowsHitTesting(on).animation(.easeOut(duration: 0.15), value: on)
            }
            .pictureEdge()
            CompareStats(facts: model.facts, sides: ref.sides, names: names, quiet: true)
        }
        .task {
            await model.load()
            guard let f = model.facts[0], f.width > 0, f.height > 0 else { return }
            let s = CGSize(width: f.width, height: f.height)
            FileSizes.shared.note(ref.paths[0], stamp, shape: s)
            if own == nil, s != shape { own = s }
        }
        .onDisappear { model.pause() }
    }
}

/// Two pictures, before and after, under one slider or side by side. The compare widget made a player of each, so two
/// pictures were an empty box with a play button.
struct PictureCompare: View {
    let ref: ArtifactRef
    /// The text's width; nil where it fills the place it is given (full page, side panel).
    var width: CGFloat?
    var pointer = true
    @State private var side: Bool
    @State private var split: CGFloat = 0.5

    init(ref: ArtifactRef, width: CGFloat? = nil, pointer: Bool = true) {
        self.ref = ref
        self.width = width
        self.pointer = pointer
        _side = State(initialValue: ref.compareSide)
    }

    /// The stage: one picture's size, or two of them beside each other.
    nonisolated static func stage(_ own: CGSize, _ width: CGFloat, side: Bool) -> (one: CGSize, all: CGSize) {
        let one = FilePictures.shown(own, width: side ? (width - 2) / 2 : width)
        return (one, CGSize(width: side ? one.width * 2 + 2 : one.width, height: one.height))
    }

    var body: some View {
        if let width { drawn(Self.stage(FilePictures.own(ref.paths[0], width: width), width, side: side)).pictureEdge() } else {
            GeometryReader { g in
                let own = FilePictures.own(ref.paths[0], width: g.size.width), half = side ? (g.size.width - 2) / 2 : g.size.width
                let k = own.width > 0 && own.height > 0 ? min(half / own.width, g.size.height / own.height) : 1
                let one = CGSize(width: max(1, own.width * k), height: max(1, own.height * k))
                drawn((one, CGSize(width: side ? one.width * 2 + 2 : one.width, height: one.height))).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 200)
        }
    }

    private func drawn(_ s: (one: CGSize, all: CGSize)) -> some View {
        let px = FilePictures.pixels(s.one)
        func picture(_ i: Int) -> some View { WidgetImage(path: ref.paths[i], maxPixel: px).frame(width: s.one.width, height: s.one.height).accessibilityLabel(ref.sides[i] + ", " + name(i)) }
        return ZStack(alignment: .topLeading) {
            if side { HStack(spacing: 2) { picture(0); picture(1) } } else {
                picture(0)
                picture(1).mask(alignment: .trailing) { Rectangle().frame(width: max(0, s.all.width * (1 - split))) }
                WipeHandle().position(x: s.all.width * split, y: s.all.height / 2)
                Color.white.opacity(0.001).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in split = min(1, max(0, v.location.x / max(1, s.all.width))) })
            }
            SideLabels(sides: ref.sides, width: s.all.width, split: side ? nil : split)
        }
        .frame(width: s.all.width, height: s.all.height)
        .overlay(alignment: .bottomTrailing) {
            Button { side.toggle() } label: {
                Image(systemName: side ? "slider.horizontal.below.rectangle" : "rectangle.split.2x1").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 26).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.55))).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(8).opacity(pointer ? 1 : 0).allowsHitTesting(pointer)
            .help(side ? "Slider" : "Side by side").accessibilityLabel(side ? "Slider" : "Side by side")
        }
    }

    private func name(_ i: Int) -> String {
        let p = ref.paths[min(i, ref.paths.count - 1)]
        return (p as NSString).lastPathComponent + (FileManager.default.fileExists(atPath: p) ? "" : " (not on this Mac)")
    }
}

private struct QuietCompareBar: View {
    @ObservedObject var model: CompareModel
    @ObservedObject var clock: CompareClock
    let sides: [String]
    @Binding var side: Bool
    @Environment(\.readingWidth) private var width

    var body: some View {
        HStack(spacing: 10) {
            Button { model.toggle() } label: { Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 18, height: 22).contentShape(Rectangle()) }
                .help(model.playing ? "Pause both" : "Play both")
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25))
                    Capsule().fill(Color.white).frame(width: max(2, g.size.width * clock.time / max(clock.duration, 0.01)))
                }
                .frame(height: 3).frame(maxHeight: .infinity).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in model.scrub(true); model.seek(min(1, max(0, v.location.x / max(1, g.size.width))) * clock.duration) }
                    .onEnded { _ in model.scrub(false) })
            }
            .frame(height: 18)
            Text(WidgetFormat.clock(clock.time)).font(.system(size: 12).monospacedDigit()).fixedSize()
            Button { model.cycleSound() } label: {
                HStack(spacing: 3) {
                    Image(systemName: model.sound == 2 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 11))
                    SoundSide(sides: sides, sound: model.sound).font(.system(size: 12, weight: .medium))
                }
                .frame(height: 22).contentShape(Rectangle())
            }
            .help(SoundSide.help(sides))
            if width >= 400 {
                HStack(spacing: 0) {
                    Choice(title: "Slider", on: !side, light: true) { side = false }
                    Choice(title: "Side by side", on: side, light: true) { side = true }
                }
            } else {
                Button { side.toggle() } label: { Image(systemName: side ? "slider.horizontal.below.rectangle" : "rectangle.split.2x1").frame(width: 18, height: 22).contentShape(Rectangle()) }
                    .help(side ? "Slider" : "Side by side")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 7)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
    }
}

// MARK: - One at a time

struct QuietCarousel: View {
    let ref: ArtifactRef
    let width: CGFloat
    let pointer: Bool
    @State private var shown: Int? = 0
    @State private var spot = ScreenSpot()
    @FocusState private var focused: Bool
    @Environment(\.widgetPlace) private var place

    private var index: Int { min(max(shown ?? 0, 0), max(0, ref.paths.count - 1)) }
    private var names: CarouselWidget { CarouselWidget(ref: ref, full: false) }
    private func size(_ i: Int) -> CGSize { FilePictures.shown(FilePictures.own(ref.paths[i], width: width), width: width, most: FilePictures.tallest(width)) }

    var body: some View {
        // Each picture has the whole width and its own height, and the place is as high as the one shown. They all stood in
        // the first one's frame, with gray beside or above the others.
        let paths = ref.paths, s = CGSize(width: width, height: size(index).height)
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 0) {
                    ForEach(paths.indices, id: \.self) { i in
                        let own = size(i)
                        WidgetImage(path: paths[i], maxPixel: FilePictures.pixels(own)).frame(width: own.width, height: own.height).pictureEdge()
                            .frame(width: width, alignment: .leading).id(i)
                            .accessibilityLabel(names.caption(i))
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .modifier(CarouselHold(width: width, shown: swiped))
            .simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { v in
                focused = true
                guard paths.count > 1 else { return }
                let dx = v.translation.width
                if abs(dx) > 40 { go(dx < 0 ? 1 : -1) } else if abs(dx) < 4, abs(v.translation.height) < 4 { go(v.location.x > size(index).width / 2 ? 1 : -1) }
            })
            .frame(width: s.width, height: s.height)
            .background(ScreenSpotMark(spot: spot))
            .overlay(alignment: .leading) {
                if paths.count > 1 {
                    HStack { arrow("chevron.left", "Previous (←)") { go(-1) }; Spacer(); arrow("chevron.right", "Next (→)") { go(1) } }
                        .padding(.horizontal, 10).frame(width: max(120, size(index).width)).opacity(pointer ? 1 : 0).allowsHitTesting(pointer)
                }
            }
            if paths.count > 1 { strip }
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.rightArrow) { go(1); return .handled }
        .pictureKeys(viewer: false, several: paths.count > 1) { go($0) }
        .onChange(of: index, initial: true) { _, i in if let place { CarouselSpots.shown[place] = i } }
    }

    /// A swipe with two fingers: to a picture of another height the top holds still, as with the arrows.
    private var swiped: Binding<Int?> {
        Binding(get: { shown }, set: { n in
            guard let n, n != shown else { return }
            if size(n).height == size(index).height { shown = n } else { HoldTop.run(spot) { shown = n } }
        })
    }

    private var strip: some View {
        HStack(spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ref.paths.indices, id: \.self) { i in
                            WidgetImage(path: ref.paths[i], maxPixel: 160, fill: true).frame(width: 52, height: 34)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(i == index ? Theme.ink : Theme.line, lineWidth: i == index ? 1.5 : 0.5))
                                .opacity(i == index ? 1 : 0.6)
                                .contentShape(Rectangle())
                                .onTapGesture { focused = true; go(to: i) }
                                .help(names.caption(i)).id(i)
                                .accessibilityLabel(names.caption(i)).accessibilityAddTraits(i == index ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                }
                .onChange(of: index) { _, i in withAnimation(.snappy) { proxy.scrollTo(i, anchor: .center) } }
            }
            Text(names.caption(index)).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .trailing)
            Text("\(index + 1) of \(ref.paths.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
        }
    }

    private func go(_ step: Int) { go(to: (index + step + ref.paths.count) % max(1, ref.paths.count)) }
    private func go(to i: Int) {
        // Pictures of one height slide; another height would move the text around them, so the top holds still instead.
        if size(i).height == size(index).height { withAnimation(.snappy(duration: 0.25)) { shown = i } } else { HoldTop.run(spot) { shown = i } }
    }

    private func arrow(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text1)
                .frame(width: 28, height: 28).overPicture(Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

// MARK: - Phones

/// Which phones a reply's screenshots stand in, where you chose others than the agent did (the ⋯ under them).
@MainActor
final class PhoneFrames: ObservableObject {
    static let shared = PhoneFrames()
    struct Pick: Equatable { var device: String; var theme: String }
    @Published private var picks: [FilePlace: Pick] = [:]

    func pick(_ ref: ArtifactRef, _ place: FilePlace?) -> Pick { place.flatMap { picks[$0] } ?? Pick(device: ref.device, theme: ref.frameTheme) }

    /// What else they could stand in: only what isn't chosen already.
    func others(_ ref: ArtifactRef, _ place: FilePlace) -> [FileActions.Act] {
        let now = pick(ref, place)
        func to(_ title: String, _ symbol: String, _ p: Pick) -> FileActions.Act { .init(title: title, symbol: symbol) { self.picks[place] = p } }
        let phones = [("In iPhones", "iphone", "iphone"), ("In Android phones", "candybarphone", "android")] + (ref.paths.count > 1 ? [("In one of each", "rectangle.portrait.on.rectangle.portrait", "both")] : [])
        return phones.filter { $0.2 != now.device }.map { to($0.0, $0.1, Pick(device: $0.2, theme: now.theme)) }
            + [to(now.theme == "light" ? "Black frame" : "White frame", "circle.lefthalf.filled", Pick(device: now.device, theme: now.theme == "light" ? "dark" : "light"))]
    }
}

struct QuietScreens: View {
    let ref: ArtifactRef
    let width: CGFloat
    @ObservedObject private var frames = PhoneFrames.shared
    @Environment(\.widgetPlace) private var place

    /// How high the frames stand, so that as many as go in a row do, whatever the shape of their pictures. From one shape for
    /// all, a frame came out a point wider than its place, and the fourth of four stood alone in a second row.
    static func tall(_ shapes: [CGSize], in width: CGFloat) -> CGFloat {
        let w = QuietRow.each(shapes.count, in: width, gap: 22, least: 118, most: 260)
        return ((w - 2) / (shapes.map(PhoneFrame.share).max() ?? 0.5)).rounded(.down)
    }

    var body: some View {
        let pick = frames.pick(ref, place), device = pick.device, theme = pick.theme
        // As large as fits on one line, at least 118 wide; then they wrap. Three fill the line.
        let h = Self.tall(ref.paths.map { FilePictures.own($0, width: width) }, in: width)
        FlowLayout(spacing: 22, lineSpacing: 14) {
            ForEach(ref.paths.indices, id: \.self) { i in
                let android = device == "android" || (device == "both" && i % 2 == 1)
                VStack(spacing: 7) {
                    PhoneFrame(path: ref.paths[i], android: android, light: theme == "light", height: h, flat: true)
                    Text(ArtifactWidgets.fileWords(ref.paths[i])).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle).frame(maxWidth: h * min(0.47, PhoneFrame.share(FilePictures.own(ref.paths[i], width: width))))
                        .help((ref.paths[i] as NSString).lastPathComponent)
                }
                .contentShape(Rectangle())
                .onTapGesture { ArtifactWidgets.showInPanel(ArtifactRef(path: ref.paths[i])) }
                .accessibilityElement(children: .ignore).accessibilityLabel(ArtifactWidgets.fileWords(ref.paths[i])).accessibilityAddTraits(.isButton)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Upright videos

struct QuietShorts: View {
    let ref: ArtifactRef
    let width: CGFloat
    @StateObject private var model: ShortsModel

    init(ref: ArtifactRef, width: CGFloat) {
        self.ref = ref
        self.width = width
        _model = StateObject(wrappedValue: ShortsModel(paths: ref.paths))
    }

    var body: some View {
        let w = QuietRow.each(ref.paths.count, in: width, gap: 12, least: 112, most: 260)
        FlowLayout(spacing: 12, lineSpacing: 12) {
            ForEach(ref.paths.indices, id: \.self) { i in QuietShort(model: model, index: i, width: w) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { model.stop() }
    }
}

/// A still until it plays: six of them held six players.
private struct QuietShort: View {
    @ObservedObject var model: ShortsModel
    let index: Int
    let width: CGFloat
    @State private var still: NSImage?
    @State private var played = false
    @State private var length = ""
    /// Its own shape: one that isn't 9:16 lost its sides.
    @State private var own: CGSize?

    var body: some View {
        let path = model.paths[index], here = FileManager.default.fileExists(atPath: path), on = model.playing == index
        let shape = own ?? FileSizes.shared.shape(path, FileStamp.of(URL(fileURLWithPath: path))) ?? CGSize(width: 9, height: 16)
        let height = (width * shape.height / max(1, shape.width)).rounded()
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Theme.soft
                if here {
                    if played { PlayerLayerView(player: model.player(index), gravity: .resizeAspectFill) }
                    else if let still { Image(nsImage: still).resizable().aspectRatio(contentMode: .fill).frame(width: width, height: height) }
                    if !on {
                        Image(systemName: "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white).frame(width: 36, height: 36).background(Circle().fill(Color.black.opacity(0.45)))
                    }
                } else {
                    Text("Not on this Mac (yet)").font(.system(size: 11)).foregroundStyle(Theme.text3).multilineTextAlignment(.center).padding(8)
                }
            }
            .frame(width: width, height: height)
            .pictureEdge()
            .contentShape(Rectangle())
            .onTapGesture { if here { played = true; model.toggle(index) } }
            .help(on ? "Pause" : "Play")
            .accessibilityElement().accessibilityLabel(ArtifactWidgets.fileWords(path)).accessibilityAddTraits(.isButton)
            HStack(spacing: 4) {
                Text(ArtifactWidgets.fileWords(path)).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle).help((path as NSString).lastPathComponent)
                Spacer(minLength: 2)
                Text(length).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
            }
            .frame(width: width)
        }
        .task(id: path) {
            guard here else { return }
            still = await TableVideo.frame(URL(fileURLWithPath: path), most: 640, at: 0.1)
            let f = await MediaFacts.read(path)
            length = WidgetFormat.length(f.duration)
            guard f.width > 0, f.height > 0 else { return }
            let s = CGSize(width: f.width, height: f.height)
            FileSizes.shared.note(path, FileStamp.of(URL(fileURLWithPath: path)), shape: s)
            own = s
        }
    }
}
