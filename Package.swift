// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Zyx",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "kilod", targets: ["kilod"]),
        .executable(name: "Kilo", targets: ["Kilo"]),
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
        // Desk, kilo's window onto Claude Code sessions that run on another machine, one tab each.
        .target(name: "Desk", dependencies: ["ZyxKit"]),
        // kilo on the Mac: Desk's window onto the sessions kilo keeps, the ones the phone's kilo app shows,
        // and the Mac's own switches (stickd and Dopamine).
        .executableTarget(name: "Kilo", dependencies: ["Desk", "Stickd", "ZyxKit"]),
        .testTarget(name: "ZyxKitTests", dependencies: ["ZyxKit"]),
    ]
)
