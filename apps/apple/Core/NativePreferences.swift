import Foundation

/// Account preferences shared with web and extension clients through the personal space.
public struct NativePreferences: Codable, Sendable, Equatable {
    public var theme: String
    public var font: String
    public var boldText: Bool
    public init(theme: String = "system", font: String = "sans", boldText: Bool = false) {
        self.theme = theme; self.font = font; self.boldText = boldText
    }
    enum CodingKeys: String, CodingKey { case theme, font, boldText }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        theme = try values.decodeIfPresent(String.self, forKey: .theme) ?? "system"
        font = try values.decodeIfPresent(String.self, forKey: .font) ?? "sans"
        boldText = try values.decodeIfPresent(Bool.self, forKey: .boldText) ?? false
    }
    var isValid: Bool {
        ["system", "light", "dark"].contains(theme) && ["sans", "serif", "mono"].contains(font)
    }
}

private struct QueuedPreferences: Codable, Sendable, Equatable {
    let revision: UUID
    let preferences: NativePreferences
}

public extension NativeLibrary {
    func preferences() async throws -> NativePreferences? {
        guard let session = try await oauth.restoreSession() else { throw NativeError.notAuthenticated }
        if try await ensurePersonalStorage(expectedDID: session.did) == .public {
            return try await store.value(NativePreferences.self, for: localPreferencesKey(session.did))
        }
        try await flushPreferences(expectedDID: session.did)
        let transport = NativeGatewayTransport(oauth: oauth, configuration: configuration, http: http, expectedDID: session.did)
        struct Response: Decodable { let preferences: NativePreferences? }
        let data = try await transport.send(nsid: "link.latr.preferences.getPreferences", verb: "GET", specs: [
            .init("com.atproto.space.createSpace", "POST", 1), .init("com.atproto.space.getRecord", "GET", 1)
        ])
        let preferences = try JSONDecoder().decode(Response.self, from: data).preferences
        guard preferences?.isValid != false else { throw NativeError.invalidResponse }
        if let pending = try await store.value(QueuedPreferences.self, for: preferencesOutboxKey(session.did)) {
            return pending.preferences
        }
        if let preferences { try await store.set(preferences, for: localPreferencesKey(session.did)) }
        return preferences
    }
    func setPreferences(_ preferences: NativePreferences, expectedDID: String) async throws {
        guard preferences.isValid else { throw NativeError.invalidResponse }
        guard let session = try await oauth.restoreSession() else { throw NativeError.notAuthenticated }
        guard session.did == expectedDID else { throw NativeError.invalidIdentity }
        try await store.set(preferences, for: localPreferencesKey(expectedDID))
        try await store.set(QueuedPreferences(revision: UUID(), preferences: preferences), for: preferencesOutboxKey(expectedDID))
        if try await ensurePersonalStorage(expectedDID: expectedDID) == .public { return }
        try await flushPreferences(expectedDID: expectedDID)
    }

    private func localPreferencesKey(_ did: String) -> String {
        "\(configuration.environment.rawValue):\(did):localPreferences"
    }

    private func preferencesOutboxKey(_ did: String) -> String {
        "\(configuration.environment.rawValue):\(did):preferencesOutbox"
    }

    private func flushPreferences(expectedDID: String) async throws {
        try await preferencesLock.withLock {
            try await self.flushLockedPreferences(expectedDID: expectedDID)
        }
    }

    private func flushLockedPreferences(expectedDID: String) async throws {
        struct Input: Encodable { let preferences: NativePreferences }
        let key = preferencesOutboxKey(expectedDID)
        let transport = NativeGatewayTransport(oauth: oauth, configuration: configuration, http: http, expectedDID: expectedDID)
        while let pending = try await store.value(QueuedPreferences.self, for: key) {
            try Task.checkCancellation()
            _ = try await transport.send(nsid: "link.latr.preferences.setPreferences", verb: "POST", body: JSONEncoder().encode(Input(preferences: pending.preferences)), specs: [
                .init("com.atproto.space.createSpace", "POST", 1), .init("com.atproto.space.getRecord", "GET", 1), .init("com.atproto.space.applyWrites", "POST", 1)
            ])
            try await store.remove(key, matching: pending)
        }
    }
}
