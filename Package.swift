// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Zyx",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "kilod", targets: ["kilod"]),
        .executable(name: "kilo-tui", targets: ["kilo-tui"]),
    ],
    dependencies: [
        // CryptoKit's API on Linux: kilod signs its pushes with it.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
    ],
    targets: [
        // The version, commit and build time `scripts/stamp.sh` bakes into a build.
        .target(name: "Stamp"),
        // The logic without UI, shared by kilod and the apps, tested on its own.
        .target(name: "ZyxKit", dependencies: [
            "Stamp",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        // What each request to kilod may do: its sessions and tabs, and the routes the phone uses.
        .target(name: "RemoteHost", dependencies: ["ZyxKit"]),
        // kilod, on kilo (VM 108): the daemon that keeps the Claude Code sessions.
        .executableTarget(name: "kilod", dependencies: [
            "ZyxKit", "RemoteHost",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        // What kilo-tui knows of tmux and of Claude Code's screen and transcript: kilo-tui alone uses it.
        .target(name: "KiloTUI", dependencies: ["ZyxKit"]),
        // One of kilod's tabs as Claude Code's interactive mode, spoken to in stream-json as `claude -p` was.
        // Swift 5 mode: one process whose threads share its state under one lock, as top-level code.
        .executableTarget(name: "kilo-tui", dependencies: ["KiloTUI", "ZyxKit", "RemoteHost"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "ZyxKitTests", dependencies: [
            "ZyxKit",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .testTarget(name: "KiloTUITests", dependencies: ["KiloTUI", "ZyxKit"]),
        // kilod's own decisions, read from Claude Code's words and requests with no process behind them.
        .testTarget(name: "RemoteHostTests", dependencies: ["RemoteHost", "KiloTUI", "ZyxKit"]),
    ]
)

#if os(macOS)
// The Mac's own targets: they need AppKit, so Linux leaves them out and runs `swift test` too.
package.products.append(.executable(name: "Zyx", targets: ["Zyx"]))
// ZyxUI (ui.zyx.tw's SwiftUI side) needs macOS 26, as Desk does: the Mac's targets alone take it.
package.platforms = [.macOS(.v26)]
package.dependencies.append(.package(url: "https://github.com/zyx-tw/ui", exact: "1.3.0"))
package.targets += [
    // The conversation's pieces the Mac and the iPhone share, one implementation: bubbles, steps, the composer's
    // card. The iPhone app compiles the same folder (iOS/project.yml).
    .target(name: "Chat", dependencies: ["ZyxKit", .product(name: "ZyxUI", package: "ui")], path: "Chat"),
    // stick's macOS desktop daemon, kept as close to stick's copy as
    // possible, so it builds in the Swift 5 language mode as stick does.
    .target(name: "Stickd", swiftSettings: [.swiftLanguageMode(.v5)]),
    // Desk, the window onto the tabs kilod keeps, one tab each.
    .target(name: "Desk", dependencies: ["ZyxKit", "Chat", .product(name: "ZyxUI", package: "ui")]),
    // zyx on the Mac: Desk's window onto the sessions kilo keeps, the home conversation with Kilo first,
    // and the Mac's own switches (stickd and Dopamine).
    .executableTarget(name: "Zyx", dependencies: ["Desk", "Stickd", "ZyxKit"]),
    // The shared conversation pieces, drawn on the Mac.
    .testTarget(name: "ChatTests", dependencies: ["Chat", .product(name: "ZyxUI", package: "ui")]),
    // Desk's composer: its height and its marks, without a window.
    .testTarget(name: "DeskTests", dependencies: ["Desk", "ZyxKit"]),
]
#endif
