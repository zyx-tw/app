// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Zyx",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Zyx", targets: ["Zyx"]),
        .executable(name: "zyx-remote", targets: ["zyx-remote"]),
        .executable(name: "Kilo", targets: ["Kilo"]),
    ],
    targets: [
        // The pmset and sudoers logic, without UI, so it is tested on its own.
        .target(name: "ZyxKit"),
        // stick's macOS desktop daemon, kept as close to stick's copy as
        // possible, so it builds in the Swift 5 language mode as stick does.
        .target(name: "Stickd", swiftSettings: [.swiftLanguageMode(.v5)]),
        // The phone's remote without its listener: what each request may do, the same on the Mac and on Linux.
        .target(name: "RemoteHost", dependencies: ["ZyxKit"]),
        .executableTarget(name: "Zyx", dependencies: ["ZyxKit", "RemoteHost", "Stickd", "Desk"]),
        // The phone's remote on a Linux host, such as the VM that runs Claude Code all day.
        .executableTarget(name: "zyx-remote", dependencies: ["ZyxKit", "RemoteHost"]),
        // Desk, zyx's window onto Claude Code sessions that run on another machine, one tab each.
        .target(name: "Desk", dependencies: ["ZyxKit"]),
        // kilo on the Mac: Desk's window onto the sessions kilo keeps, the ones the phone's kilo app shows.
        .executableTarget(name: "Kilo", dependencies: ["Desk"]),
        .testTarget(name: "ZyxKitTests", dependencies: ["ZyxKit"]),
    ]
)
