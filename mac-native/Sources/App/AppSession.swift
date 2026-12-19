import Foundation
import JellyfinAPI
import Observation
import Security

/// Stores the access token.
///
/// A build signed with a developer team uses the login keychain. An ad-hoc
/// development build has a new code identity on every build, so the keychain
/// would ask for the Mac password each time; those builds keep the token in a
/// file only the user can read instead.
enum TokenStore {

    private static let service = "com.ratedcounsel.reelfin.mac"

    private static let isTeamSigned: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any] else { return false }
        return info[kSecCodeInfoTeamIdentifier as String] != nil
    }()

    private static func fileURL(_ account: String) -> URL? {
        guard let directory = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appending(path: "Reelfin", directoryHint: .isDirectory) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let safe = account.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return directory.appending(path: "token-\(safe)")
    }

    static func read(account: String) -> String? {
        guard isTeamSigned else {
            guard let url = fileURL(account), let data = try? Data(contentsOf: url) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        // A login saved by an unsigned build is newer than anything already in the
        // keychain, so it replaces that entry and moves in once.
        if let url = fileURL(account), let data = try? Data(contentsOf: url),
           let token = String(data: data, encoding: .utf8), !token.isEmpty
        {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ] as CFDictionary)
            let attributes: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrLabel as String: "Reelfin login",
                kSecValueData as String: data,
            ]
            if SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess {
                try? FileManager.default.removeItem(at: url)
            }
            return token
        }

        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Where the login is kept, for the Account settings.
    static var storageDescription: String { isTeamSigned ? "macOS Keychain" : "Private file (unsigned build)" }

    @discardableResult
    static func write(_ token: String, account: String) -> Bool {
        guard isTeamSigned else {
            guard let url = fileURL(account) else { return false }
            return FileManager.default.createFile(atPath: url.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        }

        delete(account: account)
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Reelfin login",
            kSecValueData as String: Data(token.utf8),
        ]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func delete(account: String) {
        guard isTeamSigned else {
            if let url = fileURL(account) { try? FileManager.default.removeItem(at: url) }
            return
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

struct SignedInUser: Codable, Equatable {
    var serverURL: URL
    var userID: String
    var userName: String
    var serverName: String?
}

@MainActor
@Observable
final class AppSession {

    private(set) var user: SignedInUser?
    private(set) var client: JellyfinClient?

    private let defaults = UserDefaults.standard

    private var deviceID: String {
        if let id = defaults.string(forKey: "deviceID") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "deviceID")
        return id
    }

    init() {
        guard let data = defaults.data(forKey: "signedInUser"),
              let saved = try? JSONDecoder().decode(SignedInUser.self, from: data),
              let token = TokenStore.read(account: saved.userID),
              !token.isEmpty
        else { return }

        user = saved
        client = makeClient(url: saved.serverURL, token: token)
    }

    func makeClient(url: URL, token: String? = nil) -> JellyfinClient {
        JellyfinClient(configuration: .init(
            url: url,
            accessToken: token,
            client: "Reelfin Mac",
            deviceName: Host.current().localizedName ?? "Mac",
            deviceID: deviceID,
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        ))
    }

    /// Adopts a client that has just authenticated.
    func completeSignIn(client: JellyfinClient, result: AuthenticationResult, serverName: String?) throws {
        guard let token = result.accessToken, let id = result.user?.id else {
            throw ReelfinError("The server did not return a login.")
        }
        guard TokenStore.write(token, account: id), TokenStore.read(account: id) == token else {
            throw ReelfinError("Keychain could not save your login.")
        }

        let saved = SignedInUser(
            serverURL: client.configuration.url,
            userID: id,
            userName: result.user?.name ?? "User",
            serverName: serverName
        )
        defaults.set(try? JSONEncoder().encode(saved), forKey: "signedInUser")
        self.client = client
        user = saved
    }

    /// Checks the saved login with the server. A login the server no longer
    /// accepts returns the app to the sign-in screen instead of failing every request.
    func validate() async {
        guard let client, let user else { return }
        do {
            _ = try await client.send(Paths.getUserByID(userID: user.userID))
        } catch {
            guard "\(error)".contains("401") else { return }
            TokenStore.delete(account: user.userID)
            defaults.removeObject(forKey: "signedInUser")
            self.user = nil
            self.client = nil
        }
    }

    func signOut() {
        let old = client
        if let id = user?.userID { TokenStore.delete(account: id) }
        defaults.removeObject(forKey: "signedInUser")
        user = nil
        client = nil
        Task { try? await old?.signOut() }
    }
}

struct ReelfinError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
