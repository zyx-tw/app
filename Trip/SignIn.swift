import AuthenticationServices
import SwiftUI

/// A title and Sign in with Apple.
struct SignIn: View {
    let title: String
    let onDone: () -> Void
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
}
