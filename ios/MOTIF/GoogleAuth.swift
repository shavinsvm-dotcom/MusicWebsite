import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// Google sign-in for an installed app: OAuth 2.0 authorization code with PKCE
/// over `ASWebAuthenticationSession`. No SDK and no client secret, because an
/// installed app cannot keep one. The client ID comes from the app's
/// Info.plist, and the reversed client ID is the callback URL scheme Google
/// issues to iOS OAuth clients.
enum GoogleAuth {
    enum AuthError: LocalizedError {
        case notConfigured
        case cancelled
        case noWindow
        case stateMismatch
        case tokenExchange(String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "Google sign-in isn’t set up yet. Add MOTIFGoogleClientID to Info.plist."
            case .cancelled:
                return "Google sign-in was cancelled."
            case .noWindow:
                return "Google sign-in couldn’t open a browser window."
            case .stateMismatch:
                return "Google sign-in returned an unexpected response. Please try again."
            case .tokenExchange(let message):
                return message
            case .invalidResponse:
                return "Google sign-in returned an unreadable response."
            }
        }
    }

    /// Google issues a client ID like `123-abc.apps.googleusercontent.com` and
    /// expects the reverse-DNS form as the iOS callback scheme.
    static var clientID: String {
        (Bundle.main.object(forInfoDictionaryKey: "MOTIFGoogleClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var isConfigured: Bool { !clientID.isEmpty }

    static func signIn() async throws -> (account: GoogleAccount, idToken: String) {
        guard isConfigured else { throw AuthError.notConfigured }

        let verifier = randomURLSafeString(byteCount: 48)
        guard let challenge = sha256Base64URL(verifier) else {
            throw AuthError.invalidResponse
        }
        let state = randomURLSafeString(byteCount: 24)
        let nonce = randomURLSafeString(byteCount: 24)
        let redirectScheme = reversedClientID(clientID)
        let redirectURI = "\(redirectScheme):/oauth2redirect"

        guard var components = URLComponents(
            string: "https://accounts.google.com/o/oauth2/v2/auth"
        ) else { throw AuthError.invalidResponse }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "prompt", value: "select_account")
        ]
        guard let authorizationURL = components.url else {
            throw AuthError.invalidResponse
        }

        let callback = try await present(
            authorizationURL,
            callbackURLScheme: redirectScheme
        )

        guard let callbackComponents = URLComponents(
            url: callback,
            resolvingAgainstBaseURL: false
        ) else { throw AuthError.invalidResponse }

        let items = callbackComponents.queryItems ?? []
        if items.first(where: { $0.name == "error" })?.value != nil {
            throw AuthError.cancelled
        }
        guard items.first(where: { $0.name == "state" })?.value == state else {
            throw AuthError.stateMismatch
        }
        guard let code = items.first(where: { $0.name == "code" })?.value,
              !code.isEmpty
        else { throw AuthError.invalidResponse }

        let idToken = try await exchange(
            code: code,
            verifier: verifier,
            redirectURI: redirectURI
        )
        let account = try account(from: idToken, nonce: nonce)

        return (account: account, idToken: idToken)
    }

    // MARK: - Browser

    private static func present(
        _ url: URL,
        callbackURLScheme: String
    ) async throws -> URL {
        let presenter = AuthPresenter()
        activePresenter = presenter

        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackURLScheme
            ) { callback, error in
                defer { activePresenter = nil }

                if error != nil {
                    // The browser sheet only closes early when the user backs
                    // out of the account picker or the flow is dismissed.
                    continuation.resume(throwing: AuthError.cancelled)
                    return
                }
                guard let callback else {
                    continuation.resume(throwing: AuthError.invalidResponse)
                    return
                }
                continuation.resume(returning: callback)
            }
            session.presentationContextProvider = presenter
            session.prefersEphemeralWebBrowserSession = false

            guard session.start() else {
                activePresenter = nil
                continuation.resume(throwing: AuthError.noWindow)
                return
            }
        }
    }

    /// The session does not retain its presentation context provider, and a
    /// deallocated anchor closes the sheet immediately, so keep one alive for
    /// the lifetime of the flow.
    private static var activePresenter: AuthPresenter?

    private final class AuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            let window = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow }
            return window ?? ASPresentationAnchor()
        }
    }

    // MARK: - Token exchange

    private struct TokenResponse: Decodable {
        let idToken: String?

        enum CodingKeys: String, CodingKey {
            case idToken = "id_token"
        }
    }

    private static func exchange(
        code: String,
        verifier: String,
        redirectURI: String
    ) async throws -> String {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else {
            throw AuthError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(
            "application/x-www-form-urlencoded; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI)
        ]
        request.httpBody = body.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AuthError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? ""
            throw AuthError.tokenExchange(
                message.isEmpty
                    ? "Google rejected the sign-in (HTTP \(http.statusCode))."
                    : "Google rejected the sign-in: \(message.prefix(180))"
            )
        }
        guard let payload = try? JSONDecoder().decode(TokenResponse.self, from: data),
              let idToken = payload.idToken,
              !idToken.isEmpty
        else { throw AuthError.invalidResponse }

        return idToken
    }

    // MARK: - Identity token

    private static func account(from idToken: String, nonce: String) throws -> GoogleAccount {
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2,
              let payloadData = base64URLDecoded(String(parts[1])),
              let json = try? JSONSerialization.jsonObject(with: payloadData),
              let payload = json as? [String: Any]
        else { throw AuthError.invalidResponse }

        // A token minted for another app must never be accepted.
        if let audience = payload["aud"] as? String, audience != clientID {
            throw AuthError.invalidResponse
        }
        if let tokenNonce = payload["nonce"] as? String, tokenNonce != nonce {
            throw AuthError.stateMismatch
        }

        guard let subject = payload["sub"] as? String, !subject.isEmpty else {
            throw AuthError.invalidResponse
        }
        let email = (payload["email"] as? String) ?? ""
        let name = (payload["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (email.split(separator: "@").first.map(String.init) ?? "Listener")
        let picture = (payload["picture"] as? String).flatMap(URL.init(string:))

        return GoogleAccount(
            id: subject,
            name: name.isEmpty ? "Listener" : name,
            email: email,
            pictureURL: picture,
            signedInAt: Date()
        )
    }

    // MARK: - PKCE helpers

    private static func reversedClientID(_ clientID: String) -> String {
        clientID
            .split(separator: ".")
            .reversed()
            .joined(separator: ".")
    }

    private static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        if SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes) != errSecSuccess {
            bytes = (0..<byteCount).map { _ in UInt8.random(in: 0...255) }
        }
        return Data(bytes).base64URLEncodedString()
    }

    private static func sha256Base64URL(_ value: String) -> String? {
        guard let data = value.data(using: .utf8) else { return nil }
        let digest = SHA256.hash(data: data)
        return Data(digest).base64URLEncodedString()
    }

    private static func base64URLDecoded(_ value: String) -> Data? {
        var normalized = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while normalized.count % 4 != 0 {
            normalized.append("=")
        }
        return Data(base64Encoded: normalized)
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
