import AppKit

/// The emulated screen is in CSS points. The surrounding frame never takes space from the page.
struct BrowserPreview: Equatable {
    enum Device: String, CaseIterable {
        case mobile = "Mobile", tablet = "Tablet", laptop = "Laptop", desktop = "Desktop"

        var symbol: String {
            switch self {
            case .mobile: return "iphone"
            case .tablet: return "ipad"
            case .laptop: return "laptopcomputer"
            case .desktop: return "desktopcomputer"
            }
        }

        var size: CGSize {
            switch self {
            case .mobile: return CGSize(width: 390, height: 844)
            case .tablet: return CGSize(width: 820, height: 1180)
            case .laptop: return CGSize(width: 1440, height: 900)
            case .desktop: return CGSize(width: 1920, height: 1080)
            }
        }

        var handheld: Bool { self == .mobile || self == .tablet }
    }

    enum Ratio: String, CaseIterable {
        case auto = "Auto", wide = "16:9", laptop = "16:10", classic = "4:3", square = "1:1"
        case portrait = "3:4", tall = "10:16", phone = "9:16"

        var inverted: Self {
            switch self {
            case .wide: return .phone
            case .laptop: return .tall
            case .classic: return .portrait
            case .portrait: return .classic
            case .tall: return .laptop
            case .phone: return .wide
            case .square, .auto: return self
            }
        }
    }

    var enabled = false
    var device = Device.mobile
    var framed = true
    var ratio = Ratio.auto
    var rotated = false

    mutating func choose(_ next: Device) {
        device = next
        ratio = .auto
        rotated = false
    }

    mutating func rotate() {
        if ratio == .auto { rotated.toggle() } else { ratio = ratio.inverted }
    }

    var size: CGSize {
        let native = device.size
        guard ratio != .auto else { return rotated ? CGSize(width: native.height, height: native.width) : native }
        // Keep the phone's short edge or the computer's long edge at its normal size.
        let pair = ratio.rawValue.split(separator: ":").compactMap { Int($0) }
        let unit = native.width / CGFloat(device.handheld ? min(pair[0], pair[1]) : max(pair[0], pair[1]))
        return CGSize(width: (unit * CGFloat(pair[0])).rounded(), height: (unit * CGFloat(pair[1])).rounded())
    }

    /// The same rectangle drives drawing, pointer events and the resolution requested from Chrome.
    func screen(in bounds: CGRect, page: CGSize, backing: CGFloat) -> CGRect {
        guard page.width > 0, page.height > 0, !bounds.isEmpty else { return .zero }
        // A split view can end on a half point. Clip the last pixel instead of resampling every line.
        if !enabled, abs(bounds.width - page.width) <= 0.5, abs(bounds.height - page.height) <= 0.5 {
            return CGRect(origin: bounds.origin, size: page)
        }
        let rim = enabled && framed
        let dx: CGFloat = rim ? (device == .laptop ? 26 : 18) : 0
        let dy: CGFloat = rim ? (device == .desktop ? 42 : 18) : 0
        let k = min(max(1, bounds.width - 2 * dx) / page.width, max(1, bounds.height - 2 * dy) / page.height)
        func pixel(_ p: CGFloat) -> CGFloat { (p * backing).rounded() / backing }
        let w = pixel(k * page.width), h = pixel(k * page.height)
        let y = enabled ? bounds.midY - h / 2 - (rim && device == .desktop ? 14 : 0) : bounds.minY
        return CGRect(x: pixel(bounds.midX - w / 2), y: pixel(y), width: w, height: h)
    }
}

/// Chromium's deviceScaleFactor selects page assets, but by itself leaves the streamed surface at 1x.
/// Match the compositor to the actual view pixels. A fixed screenshot clip would stop following scroll.
struct BrowserViewport: Equatable {
    let size: CGSize
    let scale: CGFloat
    let density: CGFloat
    let mobile: Bool

    init(pane: CGSize, backing: CGFloat, preview: BrowserPreview) {
        let points = preview.enabled ? preview.size : CGSize(width: pane.width.rounded(), height: pane.height.rounded())
        size = points
        mobile = preview.enabled && preview.device.handheld
        density = mobile ? 2 : backing
        let rect = preview.screen(in: CGRect(origin: .zero, size: pane), page: points, backing: backing)
        scale = preview.enabled ? rect.width * backing / points.width : backing
    }

    var pixels: CGSize { CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded()) }

    /// Page.captureScreenshot uses the emulated display density, even when
    /// the live preview is scaled down to fit a narrower pane.
    var screenshotPixels: CGSize { CGSize(width: (size.width * density).rounded(), height: (size.height * density).rounded()) }

    var metrics: JSON {
        let landscape = size.width > size.height
        return ["width": Int(size.width), "height": Int(size.height), "deviceScaleFactor": density, "mobile": mobile,
                "screenWidth": Int(size.width), "screenHeight": Int(size.height),
                "screenOrientation": ["type": landscape ? "landscapePrimary" : "portraitPrimary", "angle": landscape ? 90 : 0] as JSON,
                "scale": scale, "dontSetVisibleSize": true]
    }
}
