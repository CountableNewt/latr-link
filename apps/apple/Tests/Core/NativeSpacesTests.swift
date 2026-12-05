import Foundation
import Testing
@testable import LatrNativeCore

@Test func personalSpaceOwnershipUsesAuthorityAndAuthor() throws {
    let uri = "at:space/did:plc:reader/link.latr.personal/self/did:plc:reader/community.lexicon.bookmarks.bookmark/item"
    try NativeLibrary.validateOwner(uri, did: "did:plc:reader")
    try NativeLibrary.validateOwner("at://did:plc:reader/community.lexicon.bookmarks.bookmark/item", did: "did:plc:reader")
    for invalid in [
        uri.replacingOccurrences(of: "/self/", with: "/other/"),
        uri.replacingOccurrences(of: "/self/did:plc:reader/", with: "/self/did:plc:other/"),
        uri + "/extra", uri + "?query", uri + "#fragment"
    ] {
        #expect(throws: (any Error).self) { try NativeLibrary.validateOwner(invalid, did: "did:plc:reader") }
    }
}

@Test func partialPreferencesHavePortableDefaults() throws {
    let preferences = try JSONDecoder().decode(NativePreferences.self, from: Data(#"{"theme":"dark","future":"retained by server"}"#.utf8))
    #expect(preferences == NativePreferences(theme: "dark"))
    #expect(preferences.isValid)
    #expect(!NativePreferences(font: "unsupported").isValid)
}

@Test func bookmarkProofsTargetPrivateSpaceEndpoints() {
    let specs = NativeProofPlan.specs(for: .saveBookmark)
    #expect(specs.first == NativeProofSpec("com.atproto.space.createSpace", "POST", 1))
    #expect(specs.contains(NativeProofSpec("com.atproto.space.applyWrites", "POST", 1)))
    #expect(!specs.contains { $0.nsid.hasPrefix("com.atproto.repo.") })
    let fallback = NativeProofPlan.specs(for: .saveBookmark, storage: .public)
    #expect(fallback.contains(NativeProofSpec("com.atproto.repo.applyWrites", "POST", 1)))
    #expect(!fallback.contains { $0.nsid == "com.atproto.space.createSpace" })
}

@Test func nativePreferencesRequireCurrentAccountAndValidValues() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-space-preferences-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try NativeRuntime.preview(directory: directory)
    #expect(try await runtime.library.preferences() == NativePreferences())
    try await runtime.library.setPreferences(NativePreferences(theme: "dark", font: "mono", boldText: true), expectedDID: "did:plc:nativepreview")
    await #expect(throws: NativeError.invalidIdentity) {
        try await runtime.library.setPreferences(NativePreferences(), expectedDID: "did:plc:other")
    }
    await #expect(throws: NativeError.invalidResponse) {
        try await runtime.library.setPreferences(NativePreferences(theme: "invalid"), expectedDID: "did:plc:nativepreview")
    }
}

private actor PreferencesOutboxHTTP: NativeHTTPClient {
    var failing = true
    var preferences: [String: NativePreferences] = [:]
    var writes = 0
    func allowWrites() { failing = false }
    func send(_ request: URLRequest) throws -> HTTPResult {
        let url = request.url!
        var object: [String: Any] = [:]
        var status = 200
        if url.host == "pds.example.com" {
            status = request.httpMethod == "POST" ? 400 : 200
            object = status == 400 ? ["error": "InvalidRequest"] : ["records": []]
        } else if ["link.latr.spaces.migratePublic", "link.latr.bookmarks.migrateLegacy"].contains(url.lastPathComponent) {
            object = ["ok": true, "scanned": 0, "created": 0, "reused": 0, "duplicates": 0, "skippedConflict": 0, "cached": 0, "retired": 0, "storage": "space"]
        } else if url.lastPathComponent == "link.latr.preferences.setPreferences" {
            if failing { throw URLError(.notConnectedToInternet) }
            let payload = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let preferenceData = try JSONSerialization.data(withJSONObject: payload["preferences"]!)
            let preferences = try JSONDecoder().decode(NativePreferences.self, from: preferenceData)
            let token = request.value(forHTTPHeaderField: "X-Latr-User-Authorization") ?? ""
            self.preferences[token] = preferences
            writes += 1
            object = payload
        } else {
            let token = request.value(forHTTPHeaderField: "X-Latr-User-Authorization") ?? ""
            object = ["preferences": try preferences[token].map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? NSNull()]
        }
        return HTTPResult(data: try JSONSerialization.data(withJSONObject: object), response: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["DPoP-Nonce": UUID().uuidString])!)
    }
}

@Test func preferenceOutboxSurvivesFailureAndSeparatesAccounts() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-outbox-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let configuration = NativeConfiguration(environment: .testing, appGroupIdentifier: "test", keychainAccessGroup: "test")
    let http = PreferencesOutboxHTTP()
    let vault = MemorySessionVault(session: NativeRuntime.previewSession())
    let oauth = OAuthClient(configuration: configuration, vault: vault, http: http, directory: directory)
    let store = try NativeStore(directory: directory)
    let library = NativeLibrary(configuration: configuration, oauth: oauth, store: store, http: http, directory: directory)
    let desired = NativePreferences(theme: "dark", font: "mono", boldText: true)
    await #expect(throws: URLError.self) { try await library.setPreferences(desired, expectedDID: "did:plc:nativepreview") }
    let reopened = NativeLibrary(configuration: configuration, oauth: oauth, store: try NativeStore(directory: directory), http: http, directory: directory)
    await vault.save(NativeRuntime.previewSession(did: "did:plc:other"))
    #expect(try await reopened.preferences() == nil)
    #expect(await http.writes == 0)
    await vault.save(NativeRuntime.previewSession())
    await #expect(throws: URLError.self) { try await reopened.preferences() }
    await http.allowWrites()
    #expect(try await reopened.preferences() == desired)
    #expect(await http.writes == 1)
    #expect(try await reopened.preferences() == desired)
    #expect(await http.writes == 1)
}

@Test func acknowledgedPreferenceCannotClearNewerQueuedValue() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-outbox-cas-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try NativeStore(directory: directory)
    try await store.set("newer", for: "outbox")
    try await store.remove("outbox", matching: "older")
    #expect(try await store.value(String.self, for: "outbox") == "newer")
    try await store.remove("outbox", matching: "newer")
    #expect(try await store.value(String.self, for: "outbox") == nil)
}

private actor StorageSetupHTTP: NativeHTTPClient {
    var storage = "space"
    var failSetup = false
    var routes: [String] = []
    func configure(storage: String = "space", fail: Bool = false) { self.storage = storage; failSetup = fail }
    func send(_ request: URLRequest) throws -> HTTPResult {
        let url = request.url!
        let route = url.lastPathComponent
        var status = 200
        var object: [String: Any]
        if url.host == "pds.example.com" {
            status = request.httpMethod == "POST" ? 400 : 200
            object = status == 400 ? ["error": "InvalidRequest"] : ["records": []]
        } else {
            routes.append(route)
            switch route {
            case "link.latr.spaces.migratePublic", "link.latr.bookmarks.migrateLegacy":
                if failSetup { throw URLError(.timedOut) }
                object = ["ok": true, "storage": storage, "scanned": 0, "created": 0, "reused": 0, "duplicates": 0, "skippedConflict": 0, "cached": 0, "retired": 0]
            case "link.latr.bookmarks.listBookmarks": object = ["bookmarks": []]
            case "link.latr.preferences.getPreferences": object = ["preferences": NSNull()]
            default: object = ["ok": true, "scanned": 0, "created": 0, "reused": 0, "skippedConflict": 0]
            }
        }
        return HTTPResult(data: try JSONSerialization.data(withJSONObject: object), response: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["DPoP-Nonce": UUID().uuidString])!)
    }
}

private func setupLibrary(directory: URL, http: any NativeHTTPClient) throws -> NativeLibrary {
    let configuration = NativeConfiguration(environment: .testing, appGroupIdentifier: "test", keychainAccessGroup: "test")
    let oauth = OAuthClient(configuration: configuration, vault: MemorySessionVault(session: NativeRuntime.previewSession()), http: http, directory: directory)
    return NativeLibrary(configuration: configuration, oauth: oauth, store: try NativeStore(directory: directory), http: http, directory: directory)
}

@Test func bookmarkReadsAutomaticallyInitializeSpaceOnce() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-auto-space-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let http = StorageSetupHTTP()
    let library = try setupLibrary(directory: directory, http: http)
    _ = try await library.listBookmarks()
    _ = try await library.listBookmarks()
    let routes = await http.routes
    #expect(Array(routes.prefix(2)) == ["link.latr.spaces.migratePublic", "link.latr.bookmarks.migrateLegacy"])
    #expect(routes.filter { $0 == "link.latr.spaces.migratePublic" }.count == 1)
    #expect(routes.filter { $0 == "link.latr.bookmarks.migrateLegacy" }.count == 1)
}

@Test func unsupportedPDSKeepsBookmarksPublicAndPreferencesLocal() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-public-fallback-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let http = StorageSetupHTTP()
    await http.configure(storage: "public")
    let library = try setupLibrary(directory: directory, http: http)
    _ = try await library.listBookmarks()
    let desired = NativePreferences(theme: "dark")
    try await library.setPreferences(desired, expectedDID: "did:plc:nativepreview")
    #expect(try await library.preferences() == desired)
    let routes = await http.routes
    #expect(!routes.contains("link.latr.bookmarks.migrateLegacy"))
    #expect(!routes.contains { $0.hasPrefix("link.latr.preferences.") })
    #expect(routes.contains("link.latr.bookmarks.listBookmarks"))
    // A new runtime probes again rather than remembering unsupported capability on disk.
    await http.configure(storage: "space")
    let reopened = try setupLibrary(directory: directory, http: http)
    #expect(try await reopened.ensurePersonalStorage() == .space)
    #expect(await http.routes.contains("link.latr.bookmarks.migrateLegacy"))
}

@Test func transientSetupFailureDoesNotPermitBookmarkFallback() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-private-fail-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let http = StorageSetupHTTP()
    await http.configure(fail: true)
    let library = try setupLibrary(directory: directory, http: http)
    await #expect(throws: URLError.self) { try await library.listBookmarks() }
    #expect(!((await http.routes).contains("link.latr.bookmarks.listBookmarks")))
    await http.configure()
    _ = try await library.listBookmarks()
    #expect(await http.routes.contains("link.latr.bookmarks.listBookmarks"))
}

private struct CapabilityHTTP: NativeHTTPClient {
    let status: Int
    let error: String
    var message: String? = nil
    func send(_ request: URLRequest) throws -> HTTPResult {
        var object = ["error": error]
        if let message { object["message"] = message }
        return HTTPResult(data: try JSONSerialization.data(withJSONObject: object), response: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Test(arguments: [400, 404, 501, 401, 403, 500])
func nativeAuthorizationOnlyDropsSpaceScopeForUnknownMethod(_ status: Int) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-scope-probe-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configuration = NativeConfiguration(environment: .testing, appGroupIdentifier: "test", keychainAccessGroup: "test")
    let oauth = OAuthClient(configuration: configuration, vault: MemorySessionVault(), http: CapabilityHTTP(status: status, error: "XRPCNotSupported"), directory: directory)
    let scope = await oauth.authorizationScopes(for: URL(string: "https://pds.example.com")!)
    #expect(scope.contains("space:link.latr.personal") == ![400, 404, 501].contains(status))
    #expect(scope.contains("include:app.userinput.authFull"))
    #expect(scope.contains("repo:community.lexicon.bookmarks.bookmark"))
}

@Test(arguments: ["MethodNotImplemented", "MethodNotFound", "UnknownMethod", "NotImplemented", "XRPCNotSupported", "XrpcNotSupported", "UnsupportedMethod", "InvalidRequest"])
func nativeCapabilityWhitelistIsExplicit(_ error: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-scope-whitelist-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configuration = NativeConfiguration(environment: .testing, appGroupIdentifier: "test", keychainAccessGroup: "test")
    let oauth = OAuthClient(configuration: configuration, vault: MemorySessionVault(), http: CapabilityHTTP(status: 404, error: error), directory: directory)
    let scope = await oauth.authorizationScopes(for: URL(string: "https://pds.example.com")!)
    #expect(scope.contains("space:link.latr.personal") == ["UnsupportedMethod", "InvalidRequest"].contains(error))
}

@Test(arguments: ["Unknown handler", "unknown handler", "Unknown handler for route", "Service unavailable"])
func nativeUnknownHandlerRequiresExactMessage(_ message: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "latr-scope-handler-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configuration = NativeConfiguration(environment: .testing, appGroupIdentifier: "test", keychainAccessGroup: "test")
    let oauth = OAuthClient(configuration: configuration, vault: MemorySessionVault(), http: CapabilityHTTP(status: 404, error: "InvalidRequest", message: message), directory: directory)
    let scope = await oauth.authorizationScopes(for: URL(string: "https://pds.example.com")!)
    #expect(scope.contains("space:link.latr.personal") == (message != "Unknown handler"))
}
