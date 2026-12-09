// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Zyx",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "kilod", targets: ["kilod"]),
        .executable(name: "kilo-tui", targets: ["kilo-tui"]),
        .executable(name: "Zyx", targets: ["Zyx"]),
    ],
    dependencies: [
        // CryptoKit's API on Linux: kilod signs the Live Activity's pushes with it.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
    ],
    targets: [
        // The pmset and sudoers logic, without UI, so it is tested on its own.
        .target(name: "ZyxKit", dependencies: [
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        // stick's macOS desktop daemon, kept as close to stick's copy as
        // possible, so it builds in the Swift 5 language mode as stick does.
        .target(name: "Stickd", swiftSettings: [.swiftLanguageMode(.v5)]),
        // The phone's remote without its listener: what each request may do, the same on the Mac and on Linux.
        .target(name: "RemoteHost", dependencies: ["ZyxKit"]),
        // The phone's remote on a Linux host, such as the VM that runs Claude Code all day.
        .executableTarget(name: "kilod", dependencies: [
            "ZyxKit", "RemoteHost",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        // One of kilod's tabs as Claude Code's interactive mode, spoken to in stream-json as `claude -p` was.
        // Swift 5 mode: one process whose threads share its state under one lock, as top-level code.
        .executableTarget(name: "kilo-tui", dependencies: ["ZyxKit", "RemoteHost"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // Desk, zyx's window onto Claude Code sessions that run on another machine, one tab each.
        .target(name: "Desk", dependencies: ["ZyxKit"]),
        // zyx on the Mac: Desk's window onto the sessions kilo keeps, the home conversation with Kilo first,
        // and the Mac's own switches (stickd and Dopamine).
        .executableTarget(name: "Zyx", dependencies: ["Desk", "Stickd", "ZyxKit"]),
        .testTarget(name: "ZyxKitTests", dependencies: ["ZyxKit"]),
    ]
)
