import Foundation
import LatrKit

public struct NativeProofSpec: Sendable, Codable, Equatable {
    public let nsid: String
    public let method: String
    public let count: Int
    init(_ nsid: String, _ method: String, _ count: Int) { self.nsid = nsid; self.method = method; self.count = count }
}

public enum NativeProofPlan {
    public static func specs(for method: LatrXRPCMethod, storage: NativeStorageMode = .space) -> [NativeProofSpec] {
        let list = "com.atproto.space.listRecords", get = "com.atproto.space.getRecord", write = "com.atproto.space.applyWrites"
        let specs: [NativeProofSpec]
        switch method {
        case .listBookmarks: specs = [.init(list,"GET",9)]
        case .listTags: specs = [.init(list,"GET",1)]
        case .getBookmark: specs = [.init(list,"GET",8),.init(get,"GET",1)]
        case .saveBookmark: specs = [.init(list,"GET",8),.init(get,"GET",2),.init(write,"POST",1)]
        case .setBookmarkTags: specs = [.init(get,"GET",3),.init(write,"POST",1)]
        case .renameBookmarkTag, .deleteBookmarkTag: specs = [.init(list,"GET",1),.init(write,"POST",1)]
        case .setBookmarkState, .deleteBookmark: specs = [.init(get,"GET",2),.init(write,"POST",1)]
        case .syncBookmarkMetadata: specs = [.init(list,"GET",9),.init(write,"POST",1)]
        case .migrateBookmarks: specs = [.init("com.atproto.repo.listRecords","GET",40),.init(list,"GET",200),.init(get,"GET",76),.init(write,"POST",25),.init("com.atproto.repo.applyWrites","POST",25)]
        case .authProbe: specs = [.init("com.atproto.server.getSession","GET",1),.init(list,"GET",2)]
        case .getOpenGraph, .resolveURL: specs = [.init("com.atproto.server.getSession","GET",1)]
        default: specs = []
        }
        switch method {
        case .getOpenGraph, .resolveURL: return specs
        case .migrateBookmarks: return [.init("com.atproto.space.createSpace", "POST", 1)] + specs
        default:
            if storage == .public {
                let publicSpecs = specs.map {
                    NativeProofSpec($0.nsid.replacingOccurrences(of: "com.atproto.space.", with: "com.atproto.repo."), $0.method, $0.count)
                }
                return [.init("com.atproto.space.listRecords", "GET", 1), .init("com.atproto.space.getRecord", "GET", 1)] + publicSpecs
            }
            return [.init("com.atproto.space.createSpace", "POST", 1)] + specs
        }
    }
}

struct NativeGatewayTransport: LatrXRPCTransport {
    let oauth: OAuthClient
    let configuration: NativeConfiguration
    let http: any NativeHTTPClient
    var expectedDID: String? = nil
    var prepareStorage: (@Sendable () async throws -> NativeStorageMode)? = nil
    static func effectiveVerb(for method: LatrXRPCMethod) -> String { method.verb }
    func send(method: LatrXRPCMethod, parameters: [URLQueryItem], body: Data?) async throws -> Data {
        var storage = NativeStorageMode.space
        if method.nsid.hasPrefix("link.latr.bookmarks."), method != .migrateBookmarks, let prepareStorage {
            storage = try await prepareStorage()
        }
        return try await send(nsid: method.nsid, verb: Self.effectiveVerb(for: method), parameters: parameters, body: body, specs: NativeProofPlan.specs(for: method, storage: storage), migration: method == .migrateBookmarks)
    }
    func send(nsid: String, verb: String, parameters: [URLQueryItem] = [], body: Data? = nil, specs: [NativeProofSpec], migration: Bool = false) async throws -> Data {
        try await oauth.authenticated { session, signer in
            guard expectedDID == nil || expectedDID == session.did else { throw NativeError.invalidIdentity }
            var components = URLComponents(url: configuration.gatewayURL.appending(path: "xrpc/\(nsid)"), resolvingAgainstBaseURL: false)!
            components.queryItems = parameters.isEmpty ? nil : parameters
            guard let url = components.url else { throw NativeError.invalidSubject }
            for attempt in 0..<3 {
                let pool = try await proofPool(specs: specs, session: session, signer: signer)
                var request = URLRequest(url: url)
                request.httpMethod = verb
                request.httpBody = body
                if migration {
                    var object = try body.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                    object?["upstreamDpopProof"] = pool
                    request.httpBody = try JSONSerialization.data(withJSONObject: object ?? [:])
                } else if !pool.isEmpty { request.setValue(pool, forHTTPHeaderField: "X-ATProto-Upstream-DPoP") }
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                if request.httpBody != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
                request.setValue("DPoP \(session.accessToken)", forHTTPHeaderField: "X-Latr-User-Authorization")
                // htu binds the externally visible same-origin proxy URL, matching web clients.
                request.setValue(try await signer.proof(method: verb, url: url, accessToken: session.accessToken), forHTTPHeaderField: "X-Latr-User-DPoP")
                let result = try await http.send(request)
                await signer.update(from: result.response, for: url)
                let error = (try? JSONSerialization.jsonObject(with: result.data) as? [String: Any])?["error"] as? String
                if [400, 401].contains(result.response.statusCode), error == "use_dpop_nonce",
                   result.response.value(forHTTPHeaderField: "DPoP-Nonce") != nil, attempt < 2 { continue }
                return try result.checked()
            }
            throw NativeError.invalidResponse
        }
    }
    private func proofPool(specs: [NativeProofSpec], session: NativeSession, signer: DPoPSigner) async throws -> String {
        var proofs: [String] = []
        for spec in specs {
            for _ in 0..<spec.count {
                try Task.checkCancellation()
                let target = session.pdsURL.appending(path: "xrpc/\(spec.nsid)")
                if proofs.isEmpty, try await primeByReading(session: session, signer: signer) {
                    proofs.append(try await signer.proof(method: spec.method, url: target, accessToken: session.accessToken))
                    continue
                }
                // Match the web proof pool: each invalid write probe obtains the next nonce.
                // The empty body cannot create, update, or delete a PDS record.
                let probeNSID = spec.method == "GET" ? "com.atproto.repo.createRecord" : spec.nsid
                let probeURL = session.pdsURL.appending(path: "xrpc/\(probeNSID)")
                for attempt in 0..<3 {
                    var probe = URLRequest(url: probeURL)
                    probe.httpMethod = "POST"; probe.httpBody = Data("{}".utf8)
                    probe.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    probe.setValue("DPoP \(session.accessToken)", forHTTPHeaderField: "Authorization")
                    probe.setValue(try await signer.proof(method: "POST", url: probeURL, accessToken: session.accessToken), forHTTPHeaderField: "DPoP")
                    let result = try await http.send(probe)
                    await signer.update(from: result.response, for: probeURL)
                    if result.response.statusCode == 401, result.response.value(forHTTPHeaderField: "DPoP-Nonce") != nil, attempt < 2 { continue }
                    guard await signer.hasNonce(for: probeURL) else { throw NativeError.invalidResponse }
                    // Only the expected schema rejection or nonce challenge can prime a pool.
                    guard [400,401,422].contains(result.response.statusCode) else { _ = try result.checked(); throw NativeError.invalidResponse }
                    break
                }
                proofs.append(try await signer.proof(method: spec.method, url: target, accessToken: session.accessToken))
            }
        }
        return proofs.joined(separator: ",")
    }
    private func primeByReading(session: NativeSession, signer: DPoPSigner) async throws -> Bool {
        var parts = URLComponents(url: session.pdsURL.appending(path: "xrpc/com.atproto.repo.listRecords"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "repo", value: session.did), URLQueryItem(name: "collection", value: "community.lexicon.bookmarks.bookmark"), URLQueryItem(name: "limit", value: "1")]
        let url = parts.url!
        for attempt in 0..<3 {
            var request = URLRequest(url: url)
            request.setValue("DPoP \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue(try await signer.proof(method: "GET", url: url, accessToken: session.accessToken), forHTTPHeaderField: "DPoP")
            let result = try await http.send(request)
            await signer.update(from: result.response, for: url)
            let error = (try? JSONSerialization.jsonObject(with: result.data) as? [String: Any])?["error"] as? String
            if [400,401].contains(result.response.statusCode), error == "use_dpop_nonce", result.response.value(forHTTPHeaderField: "DPoP-Nonce") != nil, attempt < 2 { continue }
            _ = try result.checked()
            return result.response.value(forHTTPHeaderField: "DPoP-Nonce") != nil
        }
        return false
    }
}
