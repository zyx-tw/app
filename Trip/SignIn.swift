import AuthenticationServices
import SwiftUI

/// A title, Sign in with Apple for everyone, and the owner's passkey through auth.zyx.tw under it.
struct SignIn: View {
    let title: String
    let onDone: () -> Void
    @Environment(\.webAuthenticationSession) private var session
    @Environment(\.colorScheme) private var colorScheme
    @State private var failure: String?
    @State private var busy = false
    /// The nonce for the next Apple sign-in, fetched ahead: Apple's button asks for it at once.
    @State private var nonce: (nonce: String, hashed: String)?

    var body: some View {
        VStack(spacing: Space.section) {
            Text(title).font(.largeTitle.bold())
            SignInWithAppleButton(.signIn) { request in
                request.requestedScopes = [.fullName]
                request.nonce = nonce?.hashed
            } onCompletion: { result in
                Task { await apple(result) }
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(width: 240, height: 50)
            .clipShape(.capsule)
            .disabled(busy || nonce == nil)
            Button("用 passkey 登入") {
                Task { await passkey() }
            }
            .buttonStyle(.glass)
            .tint(.primary)
            .disabled(busy)
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(Space.wide)
        .task { await fetchNonce() }
    }

    private func fetchNonce() async {
        do {
            nonce = try await Account.appleNonce()
        } catch {
            failure = "連不上 trip.zyx.tw"
        }
    }

    private func apple(_ result: Result<ASAuthorization, Error>) async {
        busy = true
        defer { busy = false }
        // A nonce works once: whatever happens, the next try gets a new one.
        let used = nonce
        nonce = nil
        defer { Task { await fetchNonce() } }
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.identityToken, let token = String(data: data, encoding: .utf8), let used
            else {
                failure = "登入失敗，請再試一次"
                return
            }
            let name = credential.fullName.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) } ?? ""
            do {
                try await Account.finishApple(identityToken: token, nonce: used.nonce, name: name)
                onDone()
            } catch let error as Account.Failure {
                failure = error.message
            } catch {
                failure = "登入失敗，請再試一次"
            }
        case .failure(let error as ASAuthorizationError) where error.code == .canceled:
            failure = nil
        case .failure:
            failure = "登入失敗，請再試一次"
        }
    }

    private func passkey() async {
        busy = true
        defer { busy = false }
        let (verifier, challenge) = Account.pkce()
        let started = Date()
        do {
            let callback = try await session.authenticate(using: Account.linkURL(challenge: challenge), callback: .https(host: "trip.zyx.tw", path: "/app/done"), additionalHeaderFields: [:])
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
