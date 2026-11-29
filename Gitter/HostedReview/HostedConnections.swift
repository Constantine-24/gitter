import Foundation
import Observation
import Security

@MainActor
protocol HostedCredentialStore {
    func token(account: String) throws -> String?
    func save(token: String, account: String) throws
    func remove(account: String) throws
}

@MainActor
struct HostedKeychainCredentialStore: HostedCredentialStore {
    private static let service = "dev.penzin.Gitter.HostedReview"

    func token(account: String) throws -> String? {
        var query = attributes(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let token = String(data: data, encoding: .utf8), HostedHTTPClient.isValidToken(token) else {
            throw HostedReviewError.credentials
        }
        return token
    }

    func save(token: String, account: String) throws {
        guard HostedHTTPClient.isValidToken(token) else { throw HostedReviewError.credentials }
        let attributes = attributes(account: account)
        let data = Data(token.utf8)
        var item = attributes
        item[kSecValueData as String] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let value = [kSecValueData as String: data]
            guard SecItemUpdate(attributes as CFDictionary, value as CFDictionary) == errSecSuccess else {
                throw HostedReviewError.credentials
            }
        } else if status != errSecSuccess {
            throw HostedReviewError.credentials
        }
    }

    func remove(account: String) throws {
        let status = SecItemDelete(attributes(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw HostedReviewError.credentials }
    }

    private func attributes(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: account]
    }
}

@MainActor
@Observable
final class HostedConnectionStore {
    private static let defaultsKey = "hostedReviewConnections"
    private let defaults: UserDefaults
    private let credentials: any HostedCredentialStore

    private(set) var connections: [HostedConnection]

    init(defaults: UserDefaults, credentials: any HostedCredentialStore) {
        self.defaults = defaults
        self.credentials = credentials
        connections = Self.readConnections(from: defaults)
    }

    func token(for connection: HostedConnection) throws -> String? {
        let connection = try Self.canonical(connection)
        return try credentials.token(account: Self.account(for: connection))
    }

    func save(_ connection: HostedConnection, token: String) throws {
        let connection = try Self.canonical(connection)
        guard HostedHTTPClient.isValidToken(token) else { throw HostedReviewError.credentials }
        let account = Self.account(for: connection)
        var updated = Self.readConnections(from: defaults)
        if let index = updated.firstIndex(where: { Self.account(for: $0) == account }) {
            updated[index] = connection
        } else {
            updated.append(connection)
        }
        let metadata = try JSONEncoder().encode(updated)
        try credentials.save(token: token, account: account)
        defaults.set(metadata, forKey: Self.defaultsKey)
        connections = updated
    }

    func remove(_ connection: HostedConnection) throws {
        let account = Self.account(for: try Self.canonical(connection))
        let updated = Self.readConnections(from: defaults).filter { Self.account(for: $0) != account }
        let metadata = try JSONEncoder().encode(updated)
        try credentials.remove(account: account)
        defaults.set(metadata, forKey: Self.defaultsKey)
        connections = updated
    }

    private static func readConnections(from defaults: UserDefaults) -> [HostedConnection] {
        guard let metadata = defaults.data(forKey: defaultsKey),
              let connections = try? JSONDecoder().decode([HostedConnection].self, from: metadata) else { return [] }
        return connections.compactMap { try? canonical($0) }
    }

    private static func canonical(_ connection: HostedConnection) throws -> HostedConnection {
        guard let base = HostedRemote.baseURL(for: connection.provider, input: connection.baseURL.absoluteString) else {
            throw HostedReviewError.invalidEndpoint
        }
        guard !connection.identity.id.isEmpty else { throw HostedReviewError.invalidResponse }
        return HostedConnection(provider: connection.provider, baseURL: base, identity: connection.identity)
    }

    private static func account(for connection: HostedConnection) -> String {
        "\(connection.provider.rawValue):\(connection.baseURL.absoluteString)#\(connection.identity.id)"
    }
}
