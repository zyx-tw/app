import AuthenticationServices
import SwiftUI

/// A title and one button: the sheet signs in through auth.zyx.tw and hands the app its token.
struct SignIn: View {
    let title: String
    /// Where the sheet ends: trip.zyx.tw's own address for an app it lists for that domain, or the app's scheme.
    var callback: ASWebAuthenticationSession.Callback = .https(host: "trip.zyx.tw", path: "/app/done")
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
        let started = Date()
        do {
            let callback = try await session.authenticate(using: Account.linkURL(challenge: challenge), callback: callback, additionalHeaderFields: [:])
            try await Account.finish(callback: callback, verifier: verifier)
            onDone()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Nobody closes the sheet within seconds of asking: iOS refused to open it, most often because it
            // has not verified trip.zyx.tw for this app yet.
            if Date().timeIntervalSince(started) < 5 {
                failure = "登入頁打不開（\(Self.describe(error))）"
            } else {
                failure = nil
            }
        } catch let error as Account.Failure {
            failure = error.message
        } catch {
            failure = "登入失敗，請再試一次（\(Self.describe(error))）"
        }
    }

    /// The error's domain and code, and what it wraps, for a sign-in that failed before it showed.
    private static func describe(_ error: Error) -> String {
        let e = error as NSError
        var text = "\(e.domain) \(e.code)"
        if let inner = e.userInfo[NSUnderlyingErrorKey] as? NSError { text += "，\(inner.domain) \(inner.code)" }
        return text
    }
}
