import AuthenticationServices
import SwiftUI

/// A title and one button: the sheet signs in through auth.zyx.tw and hands the app its token.
struct SignIn: View {
    let title: String
    let onDone: () -> Void
    @Environment(\.webAuthenticationSession) private var session
    @State private var failure: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: Space.section) {
            Text(title).font(.largeTitle.bold())
            Button {
                Task { await signIn() }
            } label: {
                Text("登入").frame(minWidth: 120)
            }
            .buttonStyle(.glass)
            .tint(.primary)
            .controlSize(.large)
            .disabled(busy)
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func signIn() async {
        busy = true
        defer { busy = false }
        let (verifier, challenge) = Account.pkce()
        do {
            let callback = try await session.authenticate(using: Account.linkURL(challenge: challenge), callback: .https(host: "trip.zyx.tw", path: "/app/done"), additionalHeaderFields: [:])
            try await Account.finish(callback: callback, verifier: verifier)
            onDone()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            failure = nil
        } catch let error as Account.Failure {
            failure = error.message
        } catch {
            failure = "登入失敗，請再試一次"
        }
    }
}
