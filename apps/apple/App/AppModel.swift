import SwiftUI
import AuthenticationServices
import LatrNativeCore

@MainActor @Observable
final class AppModel {
    let runtime: NativeRuntime?
    var session: NativeSession?
    var bookmarks: [BookmarkView] = [] {
        didSet { bookmarksRevision &+= 1 }
    }
    private(set) var bookmarksRevision = 0
    var pending: [PendingSave] = []
    var cursor: String?
    var loadingMore = false
    var archivedDates: [String: String] = [:]
    var error: String?
    var notice: String?
    private(set) var saveConfirmation = 0
    var loading = false
    var signingIn = false
    var migrationStatus = "Spaces initialize automatically. Public bookmarks remain available on PDSes that do not support spaces."
    var tagProgress: String?
    private var authPresenter: AuthenticationPresenter?
    private var accountGeneration = UUID()
    private var preferencesTask: Task<Void, Never>?
    private var loadingPreferences = false
    private var preferencesLoadGeneration: UUID?
    private var previewRequests = Set<String>()
    private var previewFailures: [String: Date] = [:]
    private var previewFields: [String: OpenGraphPreview] = [:]

    init() {
        do {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-test-library") || ProcessInfo.processInfo.arguments.contains("--ui-test-signed-out") {
                let directory = FileManager.default.temporaryDirectory.appending(path: "latr-ui-tests-\(UUID().uuidString)")
                runtime = try NativeRuntime.preview(directory: directory, authenticated: !ProcessInfo.processInfo.arguments.contains("--ui-test-signed-out"))
            } else { runtime = try RuntimeConfiguration.make() }
            #else
            runtime = try RuntimeConfiguration.make()
            #endif
        }
        catch { runtime = nil; self.error = error.localizedDescription }
    }

    func restore() async {
        guard let runtime else { return }
        let generation = accountGeneration
        do {
            let restoredSession = try await runtime.oauth.restoreSession()
            guard generation == accountGeneration else { return }
            session = restoredSession
            if session != nil {
                let cached = try await runtime.library.cachedBookmarks()
                guard generation == accountGeneration else { return }
                bookmarks = cached
                archivedDates = (UserDefaults.standard.dictionary(forKey: archiveDatesKey) as? [String: String]) ?? [:]
            }
            await activate()
        } catch { self.error = error.localizedDescription }
    }

    func activate() async {
        guard let runtime, session != nil else { return }
        let generation = accountGeneration
        do {
            let storage = try await runtime.library.ensurePersonalStorage(expectedDID: session?.did)
            guard generation == accountGeneration else { return }
            migrationStatus = storage == .public
                ? "This PDS does not support spaces. Bookmarks use the public repository; preferences stay on this device."
                : "Your personal space is ready. Verified public originals have been removed."
        } catch {
            guard generation == accountGeneration else { return }
            self.error = error.localizedDescription
            return
        }
        await synchronizePreferences()
        do {
            try? await runtime.library.drainPendingSaves()
            let saves = try await runtime.library.pendingSaves()
            guard generation == accountGeneration else { return }
            pending = saves.filter { $0.did == nil || $0.did == session?.did }
        } catch { self.error = error.localizedDescription }
        await refresh()
    }

    func synchronizePreferences() async {
        guard let runtime, let did = session?.did else { return }
        let generation = accountGeneration
        guard preferencesLoadGeneration != generation else { return }
        preferencesLoadGeneration = generation
        loadingPreferences = true
        defer {
            if preferencesLoadGeneration == generation {
                preferencesLoadGeneration = nil
                loadingPreferences = false
            }
        }
        do {
            if let preferences = try await runtime.library.preferences() {
                guard generation == accountGeneration, session?.did == did else { return }
                UserDefaults.standard.set(preferences.theme, forKey: "appearance")
                UserDefaults.standard.set(preferences.font, forKey: "fontDesign")
                UserDefaults.standard.set(preferences.boldText, forKey: "boldText")
                UserDefaults.standard.set(did, forKey: "latr.preferences.owner")
            } else {
                guard generation == accountGeneration, session?.did == did else { return }
                let owner = UserDefaults.standard.string(forKey: "latr.preferences.owner")
                let preferences = owner == nil || owner == did ? currentPreferences : NativePreferences()
                UserDefaults.standard.set(did, forKey: "latr.preferences.owner")
                try await runtime.library.setPreferences(preferences, expectedDID: did)
                guard generation == accountGeneration, session?.did == did else { return }
                UserDefaults.standard.set(preferences.theme, forKey: "appearance")
                UserDefaults.standard.set(preferences.font, forKey: "fontDesign")
                UserDefaults.standard.set(preferences.boldText, forKey: "boldText")
                UserDefaults.standard.set(did, forKey: "latr.preferences.owner")
            }
        } catch {
            guard generation == accountGeneration else { return }
            self.error = error.localizedDescription
        }
    }

    private var currentPreferences: NativePreferences {
        NativePreferences(theme: UserDefaults.standard.string(forKey: "appearance") ?? "system",
                          font: UserDefaults.standard.string(forKey: "fontDesign") ?? "sans",
                          boldText: UserDefaults.standard.bool(forKey: "boldText"))
    }

    func preferencesChanged() {
        guard !loadingPreferences, let runtime, let did = session?.did else { return }
        preferencesTask?.cancel()
        let preferences = currentPreferences
        UserDefaults.standard.set(did, forKey: "latr.preferences.owner")
        let generation = accountGeneration
        preferencesTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(300))
                guard generation == accountGeneration, session?.did == did else { return }
                try await runtime.library.setPreferences(preferences, expectedDID: did)
                guard generation == accountGeneration, session?.did == did else { return }
                UserDefaults.standard.set(did, forKey: "latr.preferences.owner")
            } catch is CancellationError { }
            catch {
                guard generation == accountGeneration else { return }
                self.error = error.localizedDescription
            }
        }
    }

    func refreshPending() async {
        guard let runtime else { return }
        let generation = accountGeneration
        do {
            let saves = try await runtime.library.pendingSaves()
            guard generation == accountGeneration else { return }
            pending = saves.filter { $0.did == nil || $0.did == session?.did }
        } catch { self.error = error.localizedDescription }
    }

    func signIn(handle: String) async {
        guard let runtime, !signingIn else { return }
        accountGeneration = UUID()
        let generation = accountGeneration
        signingIn = true
        defer { signingIn = false; authPresenter = nil }
        do {
            let url = try await runtime.oauth.authorizationURL(for: handle.trimmingCharacters(in: .whitespacesAndNewlines))
            let presenter = AuthenticationPresenter()
            authPresenter = presenter
            let callback = try await presenter.authenticate(url: url, scheme: Bundle.main.infoDictionary?["LATR_ENVIRONMENT"] as? String == "production" ? "link.latr" : "link.latr.testing")
            let authenticated = try await runtime.oauth.completeAuthorization(callback: callback)
            guard generation == accountGeneration else { return }
            session = authenticated
            await activate()
        } catch let authError as ASWebAuthenticationSessionError where authError.code == .canceledLogin {
            try? await runtime.oauth.cancelAuthorization()
            notice = "Sign-in cancelled."
        } catch { self.error = error.localizedDescription }
    }

    /// ASWebAuthenticationSession owns callbacks while a login is active. URL delivery only
    /// resumes a persisted authorization after the process has been restarted.
    func handleCallback(_ url: URL) async {
        guard let runtime, url.scheme == runtime.configuration.callbackScheme,
              !signingIn, session == nil else { return }
        accountGeneration = UUID()
        let generation = accountGeneration
        signingIn = true
        defer { signingIn = false }
        do {
            let authenticated = try await runtime.oauth.completeAuthorization(callback: url)
            guard generation == accountGeneration else { return }
            session = authenticated
            await activate()
        } catch { self.error = error.localizedDescription }
    }

    func refresh() async {
        guard let runtime, session != nil, !loading else { return }
        let generation = accountGeneration
        loading = true
        defer { loading = false }
        do {
            let page = try await runtime.library.bookmarkPage()
            guard generation == accountGeneration else { return }
            bookmarks = page.bookmarks
            cursor = page.cursor
        }
        catch { self.error = error.localizedDescription }
    }

    func enrichPreview(for bookmark: BookmarkView) async {
        guard bookmark.needsPreview, let runtime, let did = session?.did else { return }
        let generation = accountGeneration
        let key = "\(generation):\(did):\(bookmark.subject)"
        if let fields = previewFields[key] {
            applyPreview(fields, to: bookmark.uri)
            return
        }
        if let failedAt = previewFailures[key], Date().timeIntervalSince(failedAt) < 60 { return }
        guard previewRequests.insert(key).inserted else { return }
        defer { previewRequests.remove(key) }
        do {
            guard let fields = try await runtime.library.preview(for: bookmark) else { return }
            guard !Task.isCancelled, generation == accountGeneration else {
                previewRequests.remove(key)
                return
            }
            previewFields[key] = fields
            applyPreview(fields, to: bookmark.uri)
        } catch {
            // A missing preview must never prevent reading a saved link.
            if !Task.isCancelled { previewFailures[key] = Date() }
        }
    }

    private func applyPreview(_ fields: OpenGraphPreview, to uri: String) {
        guard let index = bookmarks.firstIndex(where: { $0.uri == uri }) else { return }
        let updated = bookmarks[index].fillingPreview(from: fields)
        if updated.preview != bookmarks[index].preview { bookmarks[index] = updated }
    }

    func loadMore() async {
        guard let runtime, let cursor, !loadingMore, !loading else { return }
        let generation = accountGeneration
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await runtime.library.bookmarkPage(cursor: cursor)
            guard generation == accountGeneration else { return }
            let existing = Set(bookmarks.map(\.uri))
            bookmarks += page.bookmarks.filter { !existing.contains($0.uri) }
            self.cursor = page.cursor
        } catch { self.error = error.localizedDescription }
    }

    private var archiveDatesKey: String { "archiveDates.\(session?.environment.rawValue ?? "").\(session?.did ?? "")" }
    func recordArchivedDate(for uri: String, archived: Bool) {
        if archived { archivedDates[uri] = ISO8601DateFormatter().string(from: Date()) }
        else { archivedDates.removeValue(forKey: uri) }
        UserDefaults.standard.set(archivedDates, forKey: archiveDatesKey)
    }

    func save(subject: String, tags: [String]) async -> Bool {
        guard let runtime, let displayedDID = session?.did else { return false }
        let generation = accountGeneration
        do {
            let queued = try await runtime.library.enqueueSave(subject: subject, tags: tags, expectedDID: displayedDID)
            try? await runtime.library.drainPendingSaves()
            let saves = try await runtime.library.pendingSaves()
            guard generation == accountGeneration else { return true }
            pending = saves.filter { $0.did == nil || $0.did == session?.did }
            let remainsPending = pending.contains(where: { $0.id == queued.id })
            if remainsPending {
                notice = "Pending — saved on this device and will retry when you open L@tr.link."
            } else {
                notice = nil
                await refresh()
                saveConfirmation &+= 1
            }
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    func mutate(_ action: () async throws -> Void) async {
        do { try await action(); await refresh() }
        catch { self.error = error.localizedDescription }
    }

    func reportTagProgress(_ count: Int) { tagProgress = "Updated \(count) bookmarks…" }

    func migrate() async {
        guard let runtime else { return }
        migrationStatus = "Preparing account storage…"
        do {
            try await runtime.library.migrateLegacy()
            await activate()
        } catch { migrationStatus = "Needs retry: \(error.localizedDescription)" }
    }

    func signOut() async {
        guard let runtime else { return }
        preferencesTask?.cancel()
        accountGeneration = UUID()
        do { try await runtime.oauth.signOut(); session = nil; bookmarks = []; pending = []; archivedDates = [:]; cursor = nil }
        catch { self.error = error.localizedDescription }
    }
}

@MainActor
private final class AuthenticationPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var authentication: ASWebAuthenticationSession?

    func authenticate(url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let authentication = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, error in
                if let callback { continuation.resume(returning: callback) }
                else { continuation.resume(throwing: error ?? URLError(.cancelled)) }
            }
            self.authentication = authentication
            authentication.presentationContextProvider = self
            authentication.prefersEphemeralWebBrowserSession = false
            if !authentication.start() { continuation.resume(throwing: URLError(.cannotLoadFromNetwork)) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
