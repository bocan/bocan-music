import Foundation
import Observability
import Persistence
import Security

// MARK: - SubsonicCredential

/// The secret stored in the Keychain for one server.
/// Never stored on disk; JSON is only ever written to the Keychain data blob.
struct SubsonicCredential: Codable {
    /// Schema version, for forward-compatible migration.
    var version = 1
    /// Auth kind: "tokenSalt" or "apiKey".
    var kind: String
    /// The actual secret: password (tokenSalt) or API key (apiKey).
    var secret: String

    /// The stored blob spells the schema version `v`; the key must not change,
    /// or credentials already in the Keychain stop decoding.
    private enum CodingKeys: String, CodingKey {
        case version = "v"
        case kind
        case secret
    }
}

// MARK: - SubsonicServerStore

/// Owns the full lifecycle of `SubsonicServer` records: persistence (via
/// `SubsonicServerRepository`) and credentials (via the macOS Keychain).
///
/// **Security contract:**
/// - Credentials are written exclusively to the Keychain under service
///   `io.cloudcauldron.bocan.subsonic`, account `<serverID>`. The internal
///   test seam can inject another service so tests never touch a real item.
/// - `SubsonicServer` value types never carry the secret.
/// - Log messages never include raw credentials; the `AppLogger` redaction
///   layer ensures key names like "password"/"secret" are scrubbed, and we
///   additionally avoid logging credential fields explicitly.
public actor SubsonicServerStore {
    // MARK: - Constants

    private static let keychainService = "io.cloudcauldron.bocan.subsonic"

    // MARK: - Dependencies

    private let repository: SubsonicServerRepository
    private let keychainService: String
    private let log = AppLogger.make(.subsonic)

    // MARK: - Init

    /// Creates a store whose server rows live in `repository`. Credentials
    /// always go to the Keychain, whatever repository is passed.
    public init(repository: SubsonicServerRepository) {
        self.repository = repository
        self.keychainService = Self.keychainService
    }

    /// Internal test seam: the same store with its own Keychain service name,
    /// so a test never touches another suite's or a real server's credentials.
    init(repository: SubsonicServerRepository, keychainService: String) {
        self.repository = repository
        self.keychainService = keychainService
    }

    // MARK: - CRUD

    /// Adds a new server and stores its credential in the Keychain.
    ///
    /// - Parameters:
    ///   - server: The server record (must not carry the secret in any field).
    ///   - secret: The password (`.tokenSalt`) or API key (`.apiKey`).
    ///             This value is written to the Keychain and then discarded.
    public func add(_ server: SubsonicServer, secret: String) async throws {
        let dto = self.toDTO(server)
        // Write Keychain first; if persistence fails we delete the item.
        try self.keychainWrite(server: server, secret: secret)
        do {
            try await self.repository.insert(dto)
        } catch {
            // Roll back the Keychain item to keep them in sync.
            do {
                try self.keychainDelete(account: server.keychainAccount)
            } catch {
                self.log.warning("subsonic.store.rollback.keychain.failed", ["error": String(reflecting: error)])
            }
            throw error
        }
        self.log.info("subsonic.store.add", ["id": server.id.uuidString, "name": server.name])
    }

    /// Updates an existing server record. Pass a non-nil `newSecret` only when
    /// the credential has changed.
    public func update(_ server: SubsonicServer, newSecret: String? = nil) async throws {
        if let secret = newSecret {
            try self.keychainWrite(server: server, secret: secret)
        }
        let dto = self.toDTO(server)
        try await self.repository.update(dto)
        self.log.debug("subsonic.store.update", ["id": server.id.uuidString])
    }

    /// Removes the server, its Keychain item, and its metadata cache.
    public func remove(id: UUID) async throws {
        // Fetch so we can get the keychainAccount before deletion.
        if let dto = try await self.repository.fetch(id: id) {
            do {
                try self.keychainDelete(account: dto.keychainAccount)
            } catch {
                self.log.warning("subsonic.store.remove.keychain.failed", ["id": id.uuidString, "error": String(reflecting: error)])
            }
            try await self.repository.deleteCache(serverID: id)
        }
        try await self.repository.delete(id: id)
        self.log.info("subsonic.store.remove", ["id": id.uuidString])
    }

    /// Returns all servers in display order.
    public func fetchAll() async throws -> [SubsonicServer] {
        let dtos = try await self.repository.fetchAll()
        return dtos.compactMap { self.fromDTO($0) }
    }

    /// Returns a single server, or `nil` if not found.
    public func fetch(id: UUID) async throws -> SubsonicServer? {
        guard let dto = try await self.repository.fetch(id: id) else { return nil }
        return self.fromDTO(dto)
    }

    /// Persists a fresh capability snapshot for a server without rewriting the
    /// full record. Used by the capability refresh path (ADR-035 step 16).
    public func updateCapabilities(
        serverID: UUID,
        capabilitiesJSON: Data?,
        lastConnectedAt: Date = Date()
    ) async throws {
        try await self.repository.updateCapabilities(
            id: serverID,
            capabilitiesJSON: capabilitiesJSON,
            lastConnectedAt: lastConnectedAt
        )
    }

    // MARK: - Credential access

    /// Reads the credential secret from the Keychain for `serverID`.
    ///
    /// An item written a moment ago can read as "not found" while other
    /// Keychain writes are in progress (docs/GOTCHAS.md), so a miss is read
    /// again with a growing wait before it is reported.
    ///
    /// - Returns: The password or API key string.
    /// - Throws: `SubsonicError.keychain` if the item is absent.
    public func secret(for serverID: UUID) async throws -> String {
        let account = serverID.uuidString
        let credential = try await self.settledKeychainRead(account: account)
        return credential.secret
    }

    // MARK: - Orphan cleanup

    /// Removes Keychain items whose server row no longer exists in the database.
    /// Safe to call on every app launch.
    public func migrateOrphans() async throws {
        let live = try await self.repository.fetchAll().map(\.keychainAccount)
        let liveSet = Set(live)

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: self.keychainService,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let items = result as? [[CFString: Any]] else { return }

        var orphanCount = 0
        for item in items {
            guard let account = item[kSecAttrAccount] as? String else { continue }
            if !liveSet.contains(account) {
                do {
                    try self.keychainDelete(account: account)
                } catch {
                    self.log.warning("subsonic.store.orphan.keychain.failed", ["account": account, "error": String(reflecting: error)])
                }
                orphanCount += 1
            }
        }
        if orphanCount > 0 {
            self.log.info("subsonic.store.orphans.removed", ["count": orphanCount])
        }
    }

    // MARK: - Persistence → model conversions

    private func toDTO(_ server: SubsonicServer) -> SubsonicServerDTO {
        SubsonicServerDTO(
            id: server.id,
            name: server.name,
            serverURL: server.serverURL,
            authKind: server.authKind.rawValue,
            username: server.username,
            keychainAccount: server.keychainAccount,
            allowSelfSignedTLS: server.allowSelfSignedTLS,
            maxBitrate: server.maxBitrate.storedValue,
            preferredFormat: server.preferredFormat.rawValue,
            precacheNext: server.precacheNext,
            includeInSearch: server.includeInGlobalSearch,
            showInSidebar: server.showInSidebar,
            scrobble: server.scrobble,
            syncStars: server.syncStars,
            syncRatings: server.syncRatings,
            sortIndex: server.sortIndex,
            createdAt: server.createdAt,
            lastConnectedAt: server.lastConnectedAt,
            capabilitiesJSON: server.cachedCapabilitiesJSON
        )
    }

    private func fromDTO(_ dto: SubsonicServerDTO) -> SubsonicServer? {
        guard let authKind = SubsonicAuthKind(rawValue: dto.authKind),
              let format = SubsonicStreamFormat(rawValue: dto.preferredFormat) else {
            self.log.warning(
                "subsonic.store.invalid.dto",
                ["id": dto.id.uuidString, "authKind": dto.authKind]
            )
            return nil
        }
        return SubsonicServer(
            id: dto.id,
            name: dto.name,
            serverURL: dto.serverURL,
            authKind: authKind,
            username: dto.username,
            keychainAccount: dto.keychainAccount,
            allowSelfSignedTLS: dto.allowSelfSignedTLS,
            maxBitrate: SubsonicBitrate(storedValue: dto.maxBitrate),
            preferredFormat: format,
            precacheNext: dto.precacheNext,
            includeInGlobalSearch: dto.includeInSearch,
            showInSidebar: dto.showInSidebar,
            scrobble: dto.scrobble,
            syncStars: dto.syncStars,
            syncRatings: dto.syncRatings,
            sortIndex: dto.sortIndex,
            createdAt: dto.createdAt,
            lastConnectedAt: dto.lastConnectedAt,
            cachedCapabilitiesJSON: dto.capabilitiesJSON
        )
    }

    // MARK: - Keychain helpers

    // Credentials live in the login (file-based) Keychain, not the
    // data-protection Keychain. On macOS the data-protection Keychain is scoped
    // to the app's code-signing identity and did not survive local rebuilds
    // (writes succeeded but read back as errSecItemNotFound, blanking the
    // password every launch). The file Keychain persists across rebuilds. No
    // `kSecAttrAccessible` is set: those data-protection accessibility classes
    // are undefined on the macOS file Keychain and previously caused
    // intermittent read failures.

    private func keychainWrite(server: SubsonicServer, secret: String) throws {
        let credential = SubsonicCredential(
            kind: server.authKind.rawValue,
            secret: secret
        )
        let data = try JSONEncoder().encode(credential)
        try self.writeItem(account: server.keychainAccount, data: data)
        self.log.debug("subsonic.keychain.write", ["account": server.keychainAccount])
    }

    /// Writes `data` to the login Keychain (update-then-add).
    private func writeItem(account: String, data: Data) throws {
        let updateQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: self.keychainService,
            kSecAttrAccount: account,
        ]
        let updateStatus = SecItemUpdate(updateQuery as CFDictionary, [kSecValueData: data] as CFDictionary)

        if updateStatus == errSecItemNotFound {
            let addQuery: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: self.keychainService,
                kSecAttrAccount: account,
                kSecValueData: data,
            ]
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus != errSecSuccess {
                self.log.error("subsonic.keychain.add.failed", ["status": Int(addStatus), "account": account])
                throw SubsonicError.keychain(addStatus, "add")
            }
        } else if updateStatus != errSecSuccess {
            self.log.error("subsonic.keychain.update.failed", ["status": Int(updateStatus), "account": account])
            throw SubsonicError.keychain(updateStatus, "update")
        }
    }

    /// How many times a "not found" read is tried again. With the growing wait
    /// below, the last read is 300 ms after the first miss; the misses measured
    /// for #617 ended within 100 ms.
    private static let rereadAttempts = 5

    /// Reads the credential, and on "not found" reads again with a growing
    /// wait. Throws "not found" only when every read misses; any other status
    /// throws at once.
    private func settledKeychainRead(account: String) async throws -> SubsonicCredential {
        var read = self.keychainCopy(account: account)
        var attempt = 0
        while read.status == errSecItemNotFound, attempt < Self.rereadAttempts {
            attempt += 1
            try await Task.sleep(for: .milliseconds(20 * attempt))
            read = self.keychainCopy(account: account)
        }
        guard let data = read.data else {
            self.log.error("subsonic.keychain.read.failed", ["status": Int(read.status), "account": account, "attempts": attempt])
            throw SubsonicError.keychain(read.status, "read")
        }
        if attempt > 0 {
            self.log.debug("subsonic.keychain.read.settled", ["account": account, "attempt": attempt])
        }
        return try JSONDecoder().decode(SubsonicCredential.self, from: data)
    }

    /// One Keychain read. `data` is nil exactly when the read failed; a
    /// success without data reports `errSecDecode`.
    private func keychainCopy(account: String) -> (status: OSStatus, data: Data?) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: self.keychainService,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return (status == errSecSuccess ? errSecDecode : status, nil)
        }
        return (status, data)
    }

    private func keychainDelete(account: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: self.keychainService,
            kSecAttrAccount: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SubsonicError.keychain(status, "delete")
        }
        self.log.debug("subsonic.keychain.delete", ["account": account])
    }
}
