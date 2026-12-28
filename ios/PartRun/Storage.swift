import Foundation
import Security
import SQLite3

enum SessionVault {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.corvusar.partrun",
            kSecAttrAccount as String: "active-session",
        ]
    }

    static func load() -> StoredSession? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }

    static func save(_ session: StoredSession) throws {
        let data = try JSONEncoder().encode(session)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw PartRunError.storage }
        } else if status != errSecSuccess {
            throw PartRunError.storage
        }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PartRunError.storage }
    }
}

/// A random ID for this iPhone, sent only when it creates an account. The Keychain usually keeps it through a
/// reinstall, and signing out leaves it alone. It never moves to another device.
enum DeviceVault {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.corvusar.partrun",
            kSecAttrAccount as String: "device",
        ]
    }

    /// Nil when the Keychain can't be used.
    static func id() -> UUID? {
        if let saved = load() { return saved }
        let new = UUID()
        var item = query
        item[kSecValueData as String] = Data(new.uuidString.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess ? new : nil
    }

    private static func load() -> UUID? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return UUID(uuidString: String(decoding: data, as: UTF8.self))
    }
}

/// Single-row, atomic snapshots couple cached quantities to their outbox commands.
/// All SQLite calls run on a dedicated serial queue. User mutations write immediately, and `synchronous = FULL`
/// puts each one on disk before it returns, so a recorded purchase survives power loss as well as a force quit.
/// Background sync snapshots can persist off the main actor.
final class OfflineDatabase: @unchecked Sendable {
    private let db: OpaquePointer
    private let queue = DispatchQueue(label: "PartRun.Storage", qos: .userInitiated)
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init() throws {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        .appending(path: "PartRun")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var pointer: OpaquePointer?
        let status = sqlite3_open_v2(directory.appending(path: "cache.sqlite3").path, &pointer,
                                     SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let pointer else {
            if let pointer { sqlite3_close(pointer) }
            throw PartRunError.storage
        }
        guard sqlite3_exec(pointer, """
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = FULL;
            CREATE TABLE IF NOT EXISTS state (id TEXT PRIMARY KEY, body BLOB NOT NULL);
            """, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(pointer)
            throw PartRunError.storage
        }
        db = pointer
    }

    deinit {
        let pointer = db
        _ = queue.sync { sqlite3_close(pointer) }
    }

    func load(_ key: String) throws -> OfflineState {
        try queue.sync {
            let statement = try prepare("SELECT body FROM state WHERE id = ?", key: key)
            defer { sqlite3_finalize(statement) }
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return OfflineState() }
            guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else {
                throw PartRunError.storage
            }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            return try JSONDecoder().decode(OfflineState.self, from: data)
        }
    }

    /// Durable synchronous write for purchases and user edits (survives a force quit or power loss).
    func save(_ state: OfflineState, key: String) throws {
        try queue.sync {
            try writeSync(state, key: key)
        }
    }

    /// Off-main-thread write for background sync snapshots and non-critical cache updates.
    func saveInBackground(_ state: OfflineState, key: String) {
        queue.async { [weak self] in
            try? self?.writeSync(state, key: key)
        }
    }

    private func writeSync(_ state: OfflineState, key: String) throws {
        let data = try JSONEncoder().encode(state)
        let statement = try prepare(
            "INSERT INTO state (id, body) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET body = excluded.body", key: key
        )
        defer { sqlite3_finalize(statement) }
        let status = data.withUnsafeBytes {
            sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient)
        }
        guard status == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw PartRunError.storage }
    }

    /// Moves an account's cache to its new key unless that key already has one.
    func adopt(account: String, as key: String) throws {
        try queue.sync {
            let statement = try prepare("""
                UPDATE OR IGNORE state SET id = ?1 WHERE rowid =
                (SELECT rowid FROM state WHERE id <> ?1 AND substr(id, instr(id, '|') + 1) = ?2 LIMIT 1)
                """, key: key)
            defer { sqlite3_finalize(statement) }
            guard sqlite3_bind_text(statement, 2, account, -1, transient) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE else { throw PartRunError.storage }
        }
    }

    func clear(_ key: String) throws {
        try queue.sync {
            let statement = try prepare("DELETE FROM state WHERE id = ?", key: key)
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw PartRunError.storage }
        }
    }

    private func prepare(_ sql: String, key: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw PartRunError.storage }
        guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else {
            sqlite3_finalize(statement)
            throw PartRunError.storage
        }
        return statement
    }
}
