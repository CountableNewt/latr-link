import Foundation
import CryptoKit

public enum NativeStorageMode: String, Sendable { case space, `public` }

public extension NativeLibrary {
    /// Only the current runtime remembers a PDS capability result, so upgrades are retried on launch.
    @discardableResult
    func ensurePersonalStorage(expectedDID: String? = nil, retry: Bool = false) async throws -> NativeStorageMode {
        guard let session = try await oauth.restoreSession() else { throw NativeError.notAuthenticated }
        guard expectedDID == nil || expectedDID == session.did else { throw NativeError.invalidIdentity }
        let key = "\(configuration.environment.rawValue):\(session.did):\(session.pdsURL.absoluteString)"
        if let existing = personalStorageTasks[key] { return try await existing.value }
        if !retry, let mode = personalStorageModes[key] { return mode }
        personalStorageModes.removeValue(forKey: key)
        let task = Task { try await self.initializePersonalStorage(did: session.did) }
        personalStorageTasks[key] = task
        do {
            let mode = try await task.value
            personalStorageTasks.removeValue(forKey: key)
            personalStorageModes[key] = mode
            return mode
        } catch {
            personalStorageTasks.removeValue(forKey: key)
            throw error
        }
    }

    private func initializePersonalStorage(did: String) async throws -> NativeStorageMode {
        let lockName = Data(SHA256.hash(data: Data("\(configuration.environment.rawValue):\(did)".utf8))).base64URL
        let lock = ProcessLock(file: storageDirectory.appending(path: "personal-storage-\(lockName).lock"))
        return try await lock.withLock(timeout: .seconds(60)) {
            let mode = try await self.migratePublicToSpace(expectedDID: did)
            if mode == .space { try await self.migrateLegacyRecords(expectedDID: did) }
            return mode
        }
    }

    /// Move public bookmarks into the personal space; the gateway deletes verified originals.
    @discardableResult
    func migratePublicToSpace(expectedDID: String? = nil) async throws -> NativeStorageMode {
        guard let session = try await oauth.restoreSession() else { throw NativeError.notAuthenticated }
        guard expectedDID == nil || expectedDID == session.did else { throw NativeError.invalidIdentity }
        let key = "\(configuration.environment.rawValue):\(session.did):publicSpaceMigration"
        struct Progress: Codable { var cursor: String?; var conflicts: Int = 0 }
        struct Page: Decodable { let ok: Bool; let skippedConflict: Int; let cursor: String?; let storage: String? }
        struct Input: Encodable { let limit: Int; let cursor: String? }
        var progress = try await store.value(Progress.self, for: key) ?? Progress()
        var seen = Set(progress.cursor.map { [$0] } ?? [])
        let transport = NativeGatewayTransport(oauth: oauth, configuration: configuration, http: http, expectedDID: session.did)
        repeat {
            try Task.checkCancellation()
            let data = try await transport.send(nsid: "link.latr.spaces.migratePublic", verb: "POST", body: JSONEncoder().encode(Input(limit: 25, cursor: progress.cursor)), specs: [
                .init("com.atproto.space.createSpace", "POST", 1),
                .init("com.atproto.repo.listRecords", "GET", 1),
                .init("com.atproto.repo.getRecord", "GET", 25),
                .init("com.atproto.space.getRecord", "GET", 101),
                .init("com.atproto.space.applyWrites", "POST", 25),
                .init("com.atproto.repo.applyWrites", "POST", 25)
            ], migration: true)
            let page = try JSONDecoder().decode(Page.self, from: data)
            guard page.ok else { throw NativeError.invalidResponse }
            if page.storage == "public" {
                try await store.remove(key)
                return .public
            }
            guard page.storage == nil || page.storage == "space" else { throw NativeError.invalidResponse }
            if let cursor = page.cursor, !seen.insert(cursor).inserted { throw NativeError.invalidResponse }
            progress.cursor = page.cursor
            progress.conflicts += page.skippedConflict
            try await store.set(progress, for: key)
        } while progress.cursor != nil
        try await store.remove(key)
        guard progress.conflicts == 0 else {
            throw NativeError.storage("Some public bookmarks could not be moved safely. Review them and retry. Conflicting originals remain public.")
        }
        return .space
    }
}
