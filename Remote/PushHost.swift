import Foundation

/// Which of Apple's push hosts this build's tokens belong to.
enum PushHost {
    /// Apple's push host follows the signing, not the build: a development profile gets
    /// sandbox tokens even in a Release build. An App Store build carries no profile.
    static let sandbox: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let profile = try? Data(contentsOf: url),
              // The profile is a plist inside a signature: cut out the plist and read it as one.
              let open = profile.range(of: Data("<?xml".utf8)),
              let close = profile.range(of: Data("</plist>".utf8), in: open.lowerBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: profile[open.lowerBound..<close.upperBound], format: nil)
                as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return false }
        return entitlements["aps-environment"] as? String == "development"
        #endif
    }()
}
