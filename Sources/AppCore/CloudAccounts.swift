import CloudDocuments
import Foundation
import Security

/// Who is connected, and how to reach the services. Nothing here runs before a menu item or an online document needs it.
@MainActor final class CloudAccounts {
    static var shared = CloudAccounts()

    /// Where the working copies are.
    let root: URL
    private var services: [CloudKind: any CloudService]

    /// Tests bring their own services and folder.
    init(root: URL = .applicationSupportDirectory.appending(path: "Sting/Online Documents"), services: [CloudKind: any CloudService] = [:]) {
        (self.root, self.services) = (root, services)
    }

    /// Google knows apps by an ID, which `scripts/build-app.sh` puts into the app if it has one.
    static let googleClient: GoogleSignIn.Client? = (Bundle.main.object(forInfoDictionaryKey: "STGoogleClientID") as? String).map {
        .init(id: $0, secret: Bundle.main.object(forInfoDictionaryKey: "STGoogleClientSecret") as? String)
    }

    static var available: [CloudKind] { googleClient == nil ? [.notion] : [.notion, .googleDocs] }

    func service(_ kind: CloudKind) throws -> any CloudService {
        if let service = services[kind] { return service }
        guard let secret = try Keychain.read(kind) else { throw CloudError.notConnected(kind.name) }
        let service: any CloudService
        switch kind {
        case .notion:
            service = Notion(token: String(decoding: secret, as: UTF8.self))
        case .googleDocs:
            guard let client = Self.googleClient else { throw CloudError.notConnected(kind.name) }
            let access = GoogleAccess(try JSONDecoder().decode(GoogleSignIn.Access.self, from: secret), signIn: GoogleSignIn(client: client)) {
                try Keychain.write(JSONEncoder().encode($0), for: .googleDocs)
            }
            service = GoogleDocs { try await access.token() }
        }
        services[kind] = service
        return service
    }

    func isConnected(_ kind: CloudKind) -> Bool { (try? service(kind)) != nil }

    func connect(_ kind: CloudKind, with secret: Data) throws {
        try Keychain.write(secret, for: kind)
        services[kind] = nil
    }

    func disconnect(_ kind: CloudKind) throws {
        try Keychain.delete(kind)
        services[kind] = nil
    }
}

/// Google's tokens last an hour. This gets the next one when it is time, once for all who wait.
private actor GoogleAccess {
    private var access: GoogleSignIn.Access
    private let signIn: GoogleSignIn
    private let store: @Sendable (GoogleSignIn.Access) throws -> Void
    private var renewal: Task<GoogleSignIn.Access, any Error>?

    init(_ access: GoogleSignIn.Access, signIn: GoogleSignIn, store: @escaping @Sendable (GoogleSignIn.Access) throws -> Void) {
        (self.access, self.signIn, self.store) = (access, signIn, store)
    }

    func token() async throws -> String {
        if access.expires.timeIntervalSinceNow > 60 { return access.token }
        let renewal = renewal ?? Task { [access, signIn] in try await signIn.renewed(access) }
        self.renewal = renewal
        defer { self.renewal = nil }
        let new = try await renewal.value
        if new != access { access = new; try store(new) }
        return new.token
    }
}

/// The user's login keychain. Tokens are kept nowhere else.
private enum Keychain {
    private static func query(_ kind: CloudKind) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.kevinformatics.sting.online", kSecAttrAccount: kind.rawValue]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Sting couldn’t use your keychain.",
                NSLocalizedRecoverySuggestionErrorKey: SecCopyErrorMessageString(status, nil) as String? ?? "",
            ])
        }
    }

    static func read(_ kind: CloudKind) throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query(kind).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return result as? Data
    }

    static func write(_ secret: Data, for kind: CloudKind) throws {
        let status = SecItemUpdate(query(kind) as CFDictionary, [kSecValueData: secret] as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        try check(SecItemAdd(query(kind).merging([kSecValueData: secret, kSecAttrLabel: "Sting: \(kind.name)"]) { $1 } as CFDictionary, nil))
    }

    static func delete(_ kind: CloudKind) throws {
        let status = SecItemDelete(query(kind) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}
