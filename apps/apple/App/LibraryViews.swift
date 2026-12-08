import SwiftUI
import SafariServices
import LatrNativeCore

enum LibrarySection: String, CaseIterable, Identifiable {
    case unread, archive, tags, profile
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .unread: "bookmark"; case .archive: "archivebox"
        case .tags: "tag"; case .profile: "person.crop.circle"
        }
    }
}

enum ContentFilter: String, CaseIterable, Identifiable {
    case all, article, social, other
    var id: String { rawValue }
    var title: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .article: "Articles"
        case .social: "Social"
        case .other: "Other"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case newest, oldest, title, archived
    var id: String { rawValue }
    var titleResource: LocalizedStringResource {
        switch self {
        case .newest: "Newest first"
        case .oldest: "Oldest first"
        case .title: "Title"
        case .archived: "Recently archived"
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel
    @State private var selection: LibrarySection = .unread
    @State private var showSave = false
    @State private var filterTag: Data?

    var body: some View {
        Group {
            if model.session == nil { LoginView(model: model) }
            else {
                TabView(selection: $selection) {
                    Tab("Unread", systemImage: LibrarySection.unread.icon, value: .unread) {
                        AppTabNavigation(showSave: $showSave) {
                            LibraryView(model: model, archived: false, filterTag: $filterTag)
                        }
                    }
                    Tab("Archive", systemImage: LibrarySection.archive.icon, value: .archive) {
                        AppTabNavigation(showSave: $showSave) {
                            LibraryView(model: model, archived: true, filterTag: $filterTag)
                        }
                    }
                    Tab("Tags", systemImage: LibrarySection.tags.icon, value: .tags) {
                        AppTabNavigation(showSave: $showSave) {
                            TagsView(model: model) { tag in
                                filterTag = Data(tag.utf8)
                                selection = .unread
                            }
                        }
                    }
                    Tab("Profile", systemImage: LibrarySection.profile.icon, value: .profile) {
                        AppTabNavigation(showSave: $showSave) {
                            ProfileView(model: model)
                        }
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
                .defaultAdaptableTabBarPlacement(.tabBar)
            }
        }
        .sheet(isPresented: $showSave) { SaveLinkView(model: model) }
        .sensoryFeedback(.success, trigger: model.saveConfirmation)
        .onChange(of: model.saveConfirmation) {
            AccessibilityNotification.Announcement(String(localized: "Link saved")).post()
        }
        .alert("Unable to complete action", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .safeAreaInset(edge: .bottom) {
            if let notice = model.notice {
                HStack {
                    Text(notice).font(.footnote)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { model.notice = nil }.labelStyle(.iconOnly)
                }.padding().background(.regularMaterial)
            }
        }
    }
}

private struct AppTabNavigation<Content: View>: View {
    @Binding var showSave: Bool
    let content: Content

    init(showSave: Binding<Bool>, @ViewBuilder content: () -> Content) {
        _showSave = showSave
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            content
                .toolbar {
                    Button("Save link", systemImage: "plus") {
                        showSave = true
                    }
                    .keyboardShortcut("n")
                }
        }
    }
}

private struct LoginView: View {
    @Bindable var model: AppModel
    @State private var handle = ""
    @FocusState private var handleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LoginBackground()
            ScrollView {
                VStack(spacing: handleFocused ? 16 : 28) {
                    LoginHeader(isCompact: handleFocused)
                    LoginSignInCard(model: model, handle: $handle, handleFocused: $handleFocused)
                    LoginFooter()
                }
                .frame(maxWidth: 480)
                .padding(.horizontal, 24)
                .padding(.vertical, 36)
                .frame(maxWidth: .infinity)
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: handleFocused)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct LoginBackground: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            Circle()
                .fill(.blue.opacity(0.20))
                .frame(width: 400, height: 400)
                .blur(radius: 80)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: -80, y: -100)
            Circle()
                .fill(.indigo.opacity(0.16))
                .frame(width: 340, height: 340)
                .blur(radius: 90)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 80, y: 100)
        }
        .clipped()
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct LoginHeader: View {
    let isCompact: Bool

    var body: some View {
        VStack(spacing: isCompact ? 8 : 14) {
            Image("Brand")
                .resizable()
                .scaledToFit()
                .frame(width: isCompact ? 72 : 120, height: isCompact ? 72 : 120)
                .shadow(color: .blue.opacity(0.18), radius: 18, y: 8)
                .accessibilityHidden(true)
            Text(verbatim: String(localized: "Welcome to L@tr.link"))
                .font(isCompact ? .title2 : .largeTitle)
                .fontWeight(.bold)
            if !isCompact {
                Text("Make time for what matters. Save links now, read them later.")
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
    }
}

private struct LoginSignInCard: View {
    @Bindable var model: AppModel
    @Binding var handle: String
    @FocusState.Binding var handleFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Sign In").font(.title2.bold())
                Text("Use your Bluesky or AT Protocol handle.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            LoginHandleField(
                handle: $handle,
                signingIn: model.signingIn,
                focused: $handleFocused,
                submit: login
            )
            Button(action: login) {
                HStack {
                    if model.signingIn {
                        ProgressView()
                    }
                    Text(model.signingIn ? "Signing in…" : "Continue")
                    if !model.signingIn && !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityLabel(model.signingIn ? "Signing in…" : "Sign in")
            .accessibilityIdentifier("login-continue-button")
            .disabled(handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.signingIn)
        }
        .padding(22)
        .modifier(LoginCardSurface())
        .shadow(color: .black.opacity(0.08), radius: 24, y: 12)
    }

    private func login() {
        guard !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !model.signingIn else { return }
        Task { await model.signIn(handle: handle) }
    }
}

private struct LoginCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 24))
        } else {
            content.background(.regularMaterial, in: .rect(cornerRadius: 24))
        }
    }
}

private struct LoginFooter: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("You’ll continue securely to your account provider.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Your saved links live in your own personal data repository.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Label("Save from the share sheet", systemImage: "square.and.arrow.up")
                .font(.headline)
            Text(verbatim: String(localized: "After signing in, open the share sheet in Safari or another app and choose Save to L@tr.link."))
                .font(.footnote)
                .foregroundStyle(.secondary)
            if Bundle.main.infoDictionary?["LATR_ENVIRONMENT"] as? String == "testing" {
                Label("Development environment", systemImage: "hammer")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .multilineTextAlignment(.center)
    }
}

struct LibraryView: View {
    @Bindable var model: AppModel
    let archived: Bool
    @Binding var filterTag: Data?
    @State private var filter: ContentFilter = .all
    @State private var sort: LibrarySort = .newest
    @State private var search = ""
    @State private var visibleCount = 40
    @State private var editing: BookmarkSelection?
    @State private var deleting: BookmarkSelection?
    @State private var browser: BrowserDestination?
    @State private var unavailable: String?
    @State private var filteredBookmarks: [BookmarkView] = []
    @Environment(\.openURL) private var openURL

    private var filterKey: LibraryFilterKey {
        LibraryFilterKey(
            archived: archived,
            filter: filter,
            filterTag: filterTag,
            search: search,
            sort: sort,
            bookmarksRevision: model.bookmarksRevision
        )
    }

    private func updateFilteredBookmarks() {
        filteredBookmarks = model.bookmarks.filter { bookmark in
            bookmark.isArchived == archived &&
            (filter == .all || bookmark.contentFilter == filter) &&
            (filterTag.map { selectedTag in
                (bookmark.value.tags ?? []).contains { Data($0.utf8) == selectedTag }
            } ?? true) &&
            (search.isEmpty || bookmark.displayTitle.localizedCaseInsensitiveContains(search) || bookmark.value.subject.localizedCaseInsensitiveContains(search))
        }.sorted { a, b in
            switch sort {
            case .title: a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            case .oldest: a.value.createdAt < b.value.createdAt
            case .newest: a.value.createdAt > b.value.createdAt
            case .archived: (model.archivedDates[a.uri] ?? a.value.createdAt) > (model.archivedDates[b.uri] ?? b.value.createdAt)
            }
        }
    }

    var body: some View {
        List {
            Section {
                LibraryContentPicker(selection: $filter)
                if let filterTag {
                    HStack { Label(String(decoding: filterTag, as: UTF8.self), systemImage: "tag"); Spacer(); Button("Clear filter") { self.filterTag = nil } }
                }
                Text("\(filteredBookmarks.count) saved links · about \(filteredBookmarks.reduce(0) { $0 + $1.readingMinutes }) min of reading")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(filteredBookmarks.prefix(visibleCount), id: \.uri) { bookmark in
                Button { open(bookmark) } label: {
                    BookmarkRow(bookmark: bookmark)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.thinMaterial, in: .rect(cornerRadius: 16))
                        .clipShape(.rect(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .task(id: bookmark.preview) { await model.enrichPreview(for: bookmark) }
                    .contextMenu {
                        Button(archived ? "Move to unread" : "Archive", systemImage: archived ? "tray.and.arrow.up" : "archivebox") { changeState(bookmark) }
                        Button("Edit tags", systemImage: "tag") { editing = BookmarkSelection(bookmark: bookmark) }
                        ShareLink(item: bookmark.value.subject)
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = BookmarkSelection(bookmark: bookmark) }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = BookmarkSelection(bookmark: bookmark) }
                            .tint(.red)
                            .labelStyle(.titleAndIcon)
                        Button(archived ? "Restore to unread" : "Archive", systemImage: archived ? "tray.and.arrow.up" : "archivebox") { changeState(bookmark) }
                            .tint(.indigo)
                            .labelStyle(.titleAndIcon)
                    }
                    .swipeActions(edge: .leading) {
                        Button("Tags", systemImage: "tag") { editing = BookmarkSelection(bookmark: bookmark) }
                            .tint(.orange)
                            .labelStyle(.titleAndIcon)
                            .accessibilityIdentifier("bookmark-tags-action")
                    }
            }
            if visibleCount < filteredBookmarks.count || model.cursor != nil {
                Button(model.loadingMore ? "Loading…" : "Load more") {
                    if visibleCount >= filteredBookmarks.count { Task { await model.loadMore(); visibleCount += 40 } }
                    else { visibleCount += 40 }
                }.disabled(model.loadingMore)
            }
            if filteredBookmarks.isEmpty && !model.loading {
                LibraryEmptyState(
                    archived: archived,
                    isFiltered: !search.isEmpty || filter != .all || filterTag != nil
                )
            }
        }
        .overlay {
            if model.loading && filteredBookmarks.isEmpty {
                ProgressView("Loading library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .navigationTitle(archived ? "Archive" : "Unread")
        .searchable(text: $search, prompt: "Search saved links")
        .task(id: filterKey) { updateFilteredBookmarks() }
        .refreshable { await model.refresh() }
        .toolbar {
            Menu("Sort", systemImage: "arrow.up.arrow.down") { Picker("Sort", selection: $sort) { ForEach(LibrarySort.allCases) { Text($0.titleResource).tag($0) } } }
        }
        .sheet(item: $editing) { EditBookmarkTagsView(model: model, bookmark: $0.bookmark) }
        .sheet(item: $browser) { SafariView(url: $0.url).ignoresSafeArea() }
        .confirmationDialog("Delete this saved link?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let bookmark = deleting?.bookmark, let runtime = model.runtime else { return }
                deleting = nil
                Task { await model.mutate { try await runtime.library.deleteBookmark(uri: bookmark.uri) } }
            }
        }
        .alert("Link unavailable", isPresented: Binding(get: { unavailable != nil }, set: { if !$0 { unavailable = nil } })) {
            Button("Copy link") { UIPasteboard.general.string = unavailable }
            Button("Retry") { if let subject = unavailable, let bookmark = model.bookmarks.first(where: { $0.value.subject == subject }) { open(bookmark) } }
            Button("Cancel", role: .cancel) { unavailable = nil }
        } message: { Text("This AT Protocol link could not be resolved to a web page.") }
    }

    private func changeState(_ bookmark: BookmarkView) {
        guard let runtime = model.runtime else { return }
        Task { await model.mutate { try await runtime.library.setState(bookmarkURI: bookmark.uri, archived: !bookmark.isArchived); model.recordArchivedDate(for: bookmark.uri, archived: !bookmark.isArchived) } }
    }

    private func open(_ bookmark: BookmarkView) {
        guard let runtime = model.runtime else { return }
        Task {
            do {
                guard let url = try await runtime.library.readingURL(for: bookmark) else { unavailable = bookmark.value.subject; return }
                if bookmark.contentFilter == .article { openURL(url) } else { browser = BrowserDestination(url: url) }
            } catch { unavailable = bookmark.value.subject }
        }
    }

}

private struct LibraryContentPicker: View {
    @Binding var selection: ContentFilter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker("Content", selection: $selection) {
                ForEach(ContentFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        } else {
            Picker("Content", selection: $selection) {
                ForEach(ContentFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }
}

private struct LibraryEmptyState: View {
    let archived: Bool
    let isFiltered: Bool

    var body: some View {
        if isFiltered {
            ContentUnavailableView(
                "No matching links",
                systemImage: "magnifyingglass",
                description: Text("Try another search or change your content and tag filters.")
            )
        } else if archived {
            ContentUnavailableView(
                "No archived links",
                systemImage: "archivebox",
                description: Text("Links you archive will appear here.")
            )
        } else {
            ContentUnavailableView(
                "No saved links",
                systemImage: "bookmark",
                description: Text("Save a link from the share sheet or the + button.")
            )
        }
    }
}

private struct BookmarkRow: View {
    let bookmark: BookmarkView
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                BookmarkRowLayout(bookmark: bookmark, compact: true)
            } else {
                ViewThatFits(in: .horizontal) {
                    BookmarkRowLayout(bookmark: bookmark, compact: false)
                        .frame(minWidth: 440)
                    BookmarkRowLayout(bookmark: bookmark, compact: true)
                }
            }
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }
}

private struct BookmarkRowLayout: View {
    let bookmark: BookmarkView
    let compact: Bool

    var body: some View {
        HStack(alignment: .center, spacing: compact ? 12 : 14) {
            BookmarkThumbnail(
                url: bookmark.preview?.image.flatMap(URL.init(string:)),
                width: compact ? 112 : 156,
                height: compact ? 84 : 104
            )
            BookmarkRowDetails(
                title: bookmark.displayTitle,
                summary: bookmark.preview?.description,
                publisher: bookmark.preview?.siteName.flatMap { $0.isEmpty ? nil : $0 }
                    ?? URL(string: bookmark.subject)?.host ?? bookmark.subject,
                author: bookmark.preview?.author,
                savedAt: bookmark.value.createdAt,
                tags: bookmark.tags
            )
        }
    }
}

private struct BookmarkThumbnail: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(Color(.tertiarySystemFill))
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                    }
                }
            } else {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: 10))
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct BookmarkRowDetails: View {
    let title: String
    let summary: String?
    let publisher: String
    let author: String?
    let savedAt: String
    let tags: [String]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var savedDate: Date? {
        (try? Date.ISO8601FormatStyle().parse(savedAt))
            ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(savedAt))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(publisher)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.leading, -10)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
            if let summary, !summary.isEmpty {
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                if let author, !author.isEmpty {
                    Text(author)
                    if savedDate != nil { Text("·") }
                }
                if let savedDate {
                    Text(savedDate, format: .dateTime.month(.abbreviated).day().year())
                }
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            if !tags.isEmpty {
                SavedTagChips(tags: tags)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct BookmarkSelection: Identifiable { let bookmark: BookmarkView; var id: String { bookmark.uri } }
private struct BrowserDestination: Identifiable { let url: URL; var id: URL { url } }
private struct LibraryFilterKey: Equatable {
    let archived: Bool
    let filter: ContentFilter
    let filterTag: Data?
    let search: String
    let sort: LibrarySort
    let bookmarksRevision: Int
}
private struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

extension BookmarkView {
    var displayTitle: String { nativeDisplayTitle }
    var readingMinutes: Int { estimatedReadingMinutes }
    var contentFilter: ContentFilter {
        switch nativeContentKind {
        case .article: .article
        case .social: .social
        case .other: .other
        }
    }
}
