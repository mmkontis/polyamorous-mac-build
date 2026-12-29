// The app's icon from the kitten "Loaf" (Sources/CoworkerCode/KittenArt.swift), 1024 by 1024:
//   swift Resources/make-icon-kitten.swift Resources/app-icon-1024.png [loafIcon|curlIcon|holdingIcon|lineIcon]
// then delete Resources/CoworkerCode.icns, and build.sh makes it again from the picture.
import AppKit

let out = CommandLine.arguments[1], name = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "loafIcon"
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let art = try String(contentsOf: here.appendingPathComponent("Sources/CoworkerCode/KittenArt.swift"), encoding: .utf8)
guard let a = art.range(of: "static let \(name) = ##\""), let b = art.range(of: "\"##", range: a.upperBound..<art.endIndex),
      let img = NSImage(data: Data(art[a.upperBound..<b.lowerBound].utf8)),
      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { fatalError("no \(name)") }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high
img.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
