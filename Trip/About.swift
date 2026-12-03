import SwiftUI

/// The app's version, who is signed in, and signing out. Opened from the map's top left.
struct About: View {
    /// The signed-in person's name, when the trip lists them.
    let name: String?
    @Environment(\.dismiss) private var dismiss
    @State private var signingOut = false
    /// The form's full height, bar included: the sheet stops there instead of at half the screen.
    @State private var height: CGFloat?

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("版本", value: version)
                    Link(destination: Account.base) {
                        LabeledContent("網站", value: Account.base.host() ?? "")
                    }
                    .foregroundStyle(.primary)
                }
                Section {
                    if let name {
                        LabeledContent("登入身分", value: name)
                    }
                    Button("登出", role: .destructive) {
                        Task { await signOut() }
                    }
                    .disabled(signingOut)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { g in
                g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom
            } action: { _, new in
                height = new
            }
            .navigationTitle("trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents(height.map { [.height($0)] } ?? [.medium])
    }

    /// Ends the sign-in on trip.zyx.tw too, then the app goes back to signing in.
    private func signOut() async {
        signingOut = true
        await Account.signOut()
        dismiss()
        NotificationCenter.default.post(name: Account.signedOut, object: nil)
    }
}
