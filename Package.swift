// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CoworkerCode",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Updates (Updater.swift): checks and downloads by itself, installs when the app quits.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
        // The terminal in the side panel (Terminal.swift): a real xterm, a login shell in the chat's folder.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6"),
    ],
    targets: [
        .executableTarget(
            name: "CoworkerCode",
            dependencies: [.product(name: "Sparkle", package: "Sparkle"), .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/CoworkerCode",
            // The app finds Sparkle.framework in Contents/Frameworks (build.sh puts it there); the bare binary in
            // .build/release (--units and the other developer runs) finds the copy SwiftPM leaves beside it.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                                           "-Xlinker", "-rpath", "-Xlinker", "@loader_path"])]
        )
    ]
)
