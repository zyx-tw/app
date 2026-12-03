import SwiftUI

/// The app's version, who is signed in, signing out and deleting the account. Opened from the top left.
struct About: View {
    /// The signed-in person's name, when the trip lists them.
    let name: String?
    /// False for the owner, whose account the app cannot delete.
    var deletable = true
    @Environment(\.dismiss) private var dismiss
    @State private var signingOut = false
    @State private var confirmDelete = false
    @State private var failure: String?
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
                if deletable {
                    Section {
                        Button("刪除帳號", role: .destructive) { confirmDelete = true }
                            .disabled(signingOut)
                    } footer: {
                        if let failure { Text(failure) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { g in
                g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom
            } action: { _, new in
                height = new
            }
            .confirmationDialog("刪除帳號？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("刪除帳號", role: .destructive) { Task { await delete() } }
            } message: {
                Text("你的收藏、分享和只有你去的行程會一起刪除，無法復原。")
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

    /// Deletes the account on trip.zyx.tw, then the app goes back to signing in.
    private func delete() async {
        signingOut = true
        defer { signingOut = false }
        do {
            try await Account.deleteAccount()
            dismiss()
            NotificationCenter.default.post(name: Account.signedOut, object: nil)
        } catch let error as Account.Failure {
            failure = error.message
        } catch {
            failure = "刪除失敗，請再試一次"
        }
    }

    /// Ends the sign-in on trip.zyx.tw too, then the app goes back to signing in.
    private func signOut() async {
        signingOut = true
        await Account.signOut()
        dismiss()
        NotificationCenter.default.post(name: Account.signedOut, object: nil)
    }
}
