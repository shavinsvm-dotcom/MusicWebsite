import Foundation
import Security

/// The signed-in Google account. Nothing secret lives here: the identity token
/// is kept in the Keychain, and this is only what the profile screen draws.
struct GoogleAccount: Codable, Equatable {
    let id: String
    var name: String
    var email: String
    var pictureURL: URL?
    var signedInAt: Date

    var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first { return String(first).uppercased() }
        if let first = email.first { return String(first).uppercased() }
        return "L"
    }
}

/// Holds the current Google account across launches. The id token never touches
/// UserDefaults; it is written to the Keychain and read only when a request
/// needs it.
@MainActor
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()

    @Published private(set) var account: GoogleAccount?

    private static let storageKey = "motif.profile.account.v1"

    var isSignedIn: Bool { account != nil }

    init() {
        load()
    }

    func save(account: GoogleAccount, idToken: String) {
        self.account = account
        if let data = try? JSONEncoder().encode(account) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        ProfileKeychain.save(idToken)
    }

    func signOut() {
        account = nil
        UserDefaults.standard.removeObject(forKey: Self.storageKey)
        ProfileKeychain.delete()
    }

    /// The current identity token, if the account is still signed in.
    func idToken() -> String? {
        guard account != nil else { return nil }
        return ProfileKeychain.read()
    }

    private func load() {
        guard
            let data = UserDefaults.standard.data(forKey: Self.storageKey),
            let decoded = try? JSONDecoder().decode(GoogleAccount.self, from: data)
        else { return }
        account = decoded
    }
}

/// A tiny generic-password wrapper. The app only ever stores one item, so the
/// service/account pair is fixed and the token is readable after the first
/// unlock on this device only.
private enum ProfileKeychain {
    private static let service = "com.example.motif.google"
    private static let account = "idToken"

    static func save(_ value: String) {
        guard let data = value.data(using: .utf8) else { return }
        delete()

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
