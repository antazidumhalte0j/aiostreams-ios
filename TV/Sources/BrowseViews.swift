import SwiftUI

/// Where a tapped item leads: a title's page, a library's grid, or a person's titles.
enum Route: Hashable {
    case item(Item)
    case library(Item)
    case person(Person)
    case playlist(Item)
}

extension View {
    func routes() -> some View {
        navigationDestination(for: Route.self) { route in
            Group {
                switch route {
                case .item(let item): DetailView(item: item).cssPage("item").artPage("item")
                case .library(let view): LibraryView(view: view).cssPage("library").artPage("browse")
                case .person(let person): PersonView(person: person).cssPage("person").artPage("browse")
                case .playlist(let playlist): PlaylistView(playlist: playlist).cssPage("playlists").artPage("other")
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

/// What a library holds by its type; one without a type holds both.
func libraryTypes(_ view: Item) -> String {
    switch view.collectionType {
    case "movies": return "Movie"
    case "tvshows": return "Series"
    case "boxsets": return "BoxSet"
    default: return "Movie,Series"
    }
}

/// Live TV, music and the like aren't played here.
func isBrowsable(_ view: Item) -> Bool {
    !["livetv", "music", "musicvideos", "books", "photos", "playlists"].contains(view.collectionType ?? "")
}

/// The genre a library opens with: None where offered, which a catalog that needs a genre reads
/// as all of it, else the first when it needs one (the web app's `defaultGenre`).
func openingGenre(_ client: JellyfinClient, userId: String, view: Item) async -> String? {
    guard view.aiostreams?.genreRequired == true else { return nil }
    let genres: ItemsResult? = try? await client.get("/Genres", ["userId": userId, "ParentId": view.id])
    let list = genres?.items ?? []
    return (list.first { $0.name == "None" } ?? list.first)?.id
}

/// Beside the docked rail a page starts flush against it, with 40 px on the far side.
let pageMargin = Theme.px(40)

/// Room beside the rail for a focused card's ring, drawn just outside the card.
let pageInset = Theme.px(8)

extension View {
    /// A page's edges: 8 px off the rail, which a focused card's ring needs, and 40 px on the far side.
    func pagePadding() -> some View { padding(.leading, pageInset).padding(.trailing, pageMargin) }

    /// The web app draws a TV's pages edge to edge. A scroll view otherwise insets its content
    /// by tvOS's TV-safe margins, even inside a screen that ignores them.
    func edgeToEdge() -> some View {
        scrollClipDisabled().ignoresSafeArea()
    }
}

/// A page's heading, as the web app's are.
struct PageTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .css("page-title")
            .font(Theme.font(Theme.xl3, .bold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .css("page-header")
            .pagePadding()
            .padding(.top, Theme.px(40))
    }
}

// MARK: - Home

struct HomeRow: Identifiable {
    let id: String
    let title: String
    let items: [Item]
    var library: Item?
    /// Stills rather than posters: what's under way.
    var wide = false
}

struct ItemRow: View {
    let row: HomeRow

    var body: some View {
        // Landscape when most of its art is, as a row of collections may be.
        let landscape = !row.wide && Item.landscape(row.items)
        VStack(alignment: .leading, spacing: Theme.px(12)) {
            Text(row.title)
                .css("media-row-title")
                .font(Theme.font(Theme.xl, .semibold))
                .pagePadding()
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Theme.px(16)) {
                    ForEach(Array(row.items.enumerated()), id: \.element.id) { index, item in
                        // Posters in a row open into a preview; a grid's would push its columns out.
                        PosterLink(item: item, wide: row.wide, landscape: landscape, previews: !row.wide)
                            .css("media-row-item", index: index + 1, count: row.items.count)
                    }
                    // The whole library, from the end of its row.
                    if let library = row.library {
                        SeeAllCard(library: library, wide: row.wide || landscape)
                    }
                }
                .pagePadding()
                .padding(.vertical, Theme.px(8))
            }
            .edgeToEdge()
        }
        .focusSection()
        // A catalog's row is `view:` and its id, as on the web app's home page.
        .css("media-row", ["data-row": row.library != nil ? "view:" + row.id : row.id,
                           "data-shape": row.wide ? "wide" : landscape ? "landscape" : "poster"])
    }
}

/// The last card in a library's row, the size of its posters, that opens the library.
struct SeeAllCard: View {
    let library: Item
    var wide = false

    private var size: CGSize {
        wide ? WideCard.size : CGSize(width: Theme.px(168), height: Theme.px(252))
    }

    var body: some View {
        NavigationLink(value: Route.library(library)) {
            SeeAllFace(name: library.name ?? L("Library"))
                .frame(width: size.width, height: size.height)
        }
        .buttonStyle(CardStyle())
    }
}

private struct SeeAllFace: View {
    @Environment(\.isFocused) private var focused
    let name: String

    var body: some View {
        VStack(spacing: Theme.px(12)) {
            ZStack {
                Circle().fill(focused ? Color.white : Color.white.opacity(0.1))
                Image(systemName: "arrow.right")
                    .font(.system(size: Theme.px(18), weight: .semibold))
                    .foregroundStyle(focused ? Color.black : Color.white)
            }
            .frame(width: Theme.px(48), height: Theme.px(48))
            VStack(spacing: Theme.px(2)) {
                Text(L("See all")).font(Theme.font(Theme.sm, .semibold))
                Text(name)
                    .font(Theme.font(Theme.xs))
                    .foregroundStyle(Theme.gray400)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, Theme.px(12))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Theme.px(8), style: .continuous)
                .fill(Color.white.opacity(focused ? 0.08 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.px(8), style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: Theme.px(1))
        )
    }
}

struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.px(6)) {
            configuration.title
            configuration.icon.font(.system(size: Theme.px(12), weight: .semibold))
        }
    }
}

/// A title's poster, 168 × 252, with its name and year under it, as the web app's TV rows show;
/// with `wide`, a still instead.
struct PosterLink: View {
    @Environment(\.cardFocused) private var cardFocused
    @FocusState private var focused: Bool
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var prefs: Preferences
    let item: Item
    var wide: Bool = false
    /// One of a row or grid drawn landscape, whose art is mostly landscape: its own landscape art
    /// in a 16:9 card, without the name and year a still has.
    var landscape: Bool = false
    /// A landscape card as wide as a grid's column, whatever that is, and 16:9.
    var fill = false
    /// Opens into a card preview when focus rests on it (Settings > Interface > Card previews).
    var previews = false
    @State private var opened = false

    /// A poster's width at the web app's Poster size: small, medium or large.
    static func width(_ size: String) -> CGFloat {
        Theme.px(size == "small" ? 136 : size == "large" ? 200 : 168)
    }

    private var stillWide: Bool { wide || item.isEpisode }
    /// The card's shape where it isn't a still: the row's landscape, else its own art's.
    private var shape: Item.CardShape { landscape ? .landscape : item.cardShape }
    private var size: CGSize {
        let width = Self.width(prefs.posterSize)
        let base = stillWide || shape == .landscape ? WideCard.size
            : CGSize(width: width, height: shape == .square ? width : width * 1.5)
        // Opened, the card is as tall as the poster and as wide as a 16:9 picture that tall.
        return opened ? CGSize(width: base.height * 16 / 9, height: base.height) : base
    }

    /// The card's `data-ui` names' start, as the web app's cards (components/media/cards.tsx).
    private var cssName: String { stillWide ? "wide-card" : "poster-card" }

    /// The card's attributes, as Custom CSS matches them.
    private var cssAttributes: [String: String?] {
        let watched = cssFlag(item.userData?.played == true)
        let inProgress = cssFlag((item.userData?.playedPercentage ?? 0) > 0)
        if stillWide { return ["data-watched": watched, "data-in-progress": inProgress] }
        let shapeName: String
        switch shape {
        case .poster: shapeName = "poster"
        case .landscape: shapeName = "landscape"
        case .square: shapeName = "square"
        }
        return ["data-shape": shapeName, "data-type": item.type, "data-watched": watched,
                "data-favourite": cssFlag(item.userData?.isFavorite == true), "data-in-progress": inProgress]
    }

    /// Movies, shows and episodes preview; a collection's card already shows all it has.
    private var previewable: Bool {
        previews && prefs.cardPreviews && (item.type == "Movie" || item.isSeries || item.isEpisode)
    }

    private var imageURL: URL? {
        guard let client = session.client else { return nil }
        return stillWide ? client.still(item, height: Int(size.height * 2))
            : client.card(item, shape: shape, height: Int(size.height * 2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.px(8)) {
            NavigationLink(value: item.isFolder ? Route.library(item) : Route.item(item)) {
                ZStack(alignment: .topTrailing) {
                    if opened {
                        CardPreview(item: item, size: size)
                    } else if fill {
                        RemoteImage(url: imageURL).css("artwork")
                    } else {
                        RemoteImage(url: imageURL)
                            .css("artwork")
                            .frame(width: size.width, height: size.height)
                    }
                    if item.isSeries, let left = item.userData?.unplayedItemCount, left > 0, item.userData?.played != true {
                        Text(String(left))
                            .font(Theme.font(Theme.xs, .semibold))
                            .padding(.horizontal, Theme.px(8))
                            .padding(.vertical, Theme.px(2))
                            .background(Capsule().fill(Theme.brand500))
                            .css("unwatched-count")
                            .padding(Theme.px(8))
                    }
                    if item.userData?.played == true {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: Theme.px(18)))
                            .foregroundStyle(.white, Theme.brand500)
                            .css("watched-badge")
                            .padding(Theme.px(8))
                    }
                }
                .overlay(alignment: .bottom) {
                    if let progress = item.userData?.playedPercentage, progress > 0, item.userData?.played != true {
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.25))
                                Rectangle().fill(Theme.brand500).css("progress-bar-fill").frame(width: geometry.size.width * progress / 100)
                            }
                        }
                        .frame(height: Theme.px(4))
                        .css("progress-bar")
                    }
                }
                .cardFrame(fill ? nil : size)
                .css(cssName + "-image", clip: Theme.px(8))
            }
            .buttonStyle(CardStyle())
            .focused($focused)
            .onChange(of: focused) { _, on in
                if on { cardFocused(item) }
                if !on { withAnimation(.easeOut(duration: 0.25)) { opened = false } }
            }
            // Focus resting on it opens it out, as the web app's TV layout does.
            .task(id: focused) {
                guard focused, previewable else { return }
                try? await Task.sleep(for: CardPreviewTiming.rest)
                guard !Task.isCancelled, focused else { return }
                withAnimation(.easeOut(duration: 0.3)) { opened = true }
            }
            .itemMenu(item)
            // What the web app's Poster text asks for: the title, the year, both or neither.
            let lines = stillWide ? ["title", "year"] : prefs.posterLines
            VStack(alignment: .leading, spacing: Theme.px(2)) {
                if lines.contains("title") {
                    Text(item.isEpisode ? (item.seriesName ?? item.displayTitle) : (item.name ?? ""))
                        .css(cssName + "-title")
                        .font(Theme.font(Theme.sm, .medium))
                        .lineLimit(1)
                }
                let second = item.isEpisode ? item.displayTitle : item.productionYear.map(String.init)
                if lines.contains("year"), let second {
                    Text(second)
                        .css(cssName + "-subtitle")
                        .font(Theme.font(Theme.xs))
                        .foregroundStyle(Theme.gray400)
                        .lineLimit(1)
                }
            }
            .css(cssName + "-text")
            .padding(.horizontal, Theme.px(2))
            .frame(width: fill ? nil : size.width, alignment: .leading)
            .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
        }
        .css(cssName, cssAttributes, focused: focused)
    }
}

private extension View {
    /// A card's set size, or, with none, the width it's offered at 16:9.
    @ViewBuilder func cardFrame(_ size: CGSize?) -> some View {
        if let size {
            frame(width: size.width, height: size.height)
        } else {
            frame(maxWidth: .infinity).aspectRatio(16 / 9, contentMode: .fit)
        }
    }
}

/// An image that fills its frame, with a plain card while it loads or where there is none.
struct RemoteImage: View {
    let url: URL?

    var body: some View {
        // Takes exactly the frame it's given and clips the picture to it; a filling image would
        // otherwise spill past its frame over whatever is around it.
        Color.clear
            .overlay {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        Rectangle().fill(Theme.gray900)
                    }
                }
            }
            .clipped()
    }
}

extension View {
    /// Loads again when the screen comes back, as watch state may have moved.
    func refreshOnReturn(_ action: @escaping () async -> Void) -> some View {
        modifier(RefreshOnReturn(action: action))
    }
}

private struct RefreshOnReturn: ViewModifier {
    let action: () async -> Void
    @State private var appeared = false

    func body(content: Content) -> some View {
        content.onAppear {
            if appeared { Task { await action() } }
            appeared = true
        }
    }
}

/// Posters in rows of six, which a page of items shows.
struct PosterGrid: View {
    @EnvironmentObject private var prefs: Preferences
    let items: [Item]
    var onLast: (() -> Void)? = nil
    /// As many columns as fit, rather than six, for a page that may be narrower than the screen.
    var fitting = false

    private var columns: [GridItem] {
        let size = PosterLink.width(prefs.posterSize)
        if fitting { return [GridItem(.adaptive(minimum: size, maximum: size), spacing: Theme.px(16))] }
        // Six across at the usual size; as many as the page held at it otherwise.
        let count = Int((Theme.px(168) * 6 + Theme.px(16) * 5 + Theme.px(16)) / (size + Theme.px(16)))
        return Array(repeating: GridItem(.fixed(size), spacing: Theme.px(16)), count: max(count, 1))
    }

    /// Landscape when most of its art is, as a grid of collections may be.
    private var landscape: Bool { Item.landscape(items) }

    /// Landscape cards across the page, as many as the web app's grid at a large screen for the
    /// poster size (components/media/media-row.tsx GRID_COLUMNS): five, four or three. The columns
    /// share whatever width the page gives the grid, which is less than the screen beside the rail.
    private var wideColumns: [GridItem] {
        if fitting {
            let size = WideCard.size.width
            return [GridItem(.adaptive(minimum: size, maximum: size), spacing: Theme.px(16))]
        }
        let count = prefs.posterSize == "small" ? 5 : prefs.posterSize == "large" ? 3 : 4
        return Array(repeating: GridItem(.flexible(), spacing: Theme.px(16), alignment: .top), count: count)
    }

    var body: some View {
        LazyVGrid(
            columns: landscape ? wideColumns : columns,
            alignment: .leading,
            spacing: Theme.px(28)
        ) {
            ForEach(items) { item in
                PosterLink(item: item, landscape: landscape, fill: landscape && !fitting)
                    .onAppear { if item.id == items.last?.id { onLast?() } }
            }
        }
        .css("card-grid", ["data-shape": landscape ? "wide" : "poster", "data-size": prefs.posterSize])
        .pagePadding()
        .padding(.vertical, Theme.px(16))
    }
}

// MARK: - Discover

/// The kinds Discover's tabs switch between, by the catalog type that holds each.
enum DiscoverKind: String, CaseIterable {
    case movie = "Movie", series = "Series", boxSet = "BoxSet"

    var collectionType: String {
        switch self {
        case .movie: return "movies"
        case .series: return "tvshows"
        case .boxSet: return "boxsets"
        }
    }

    var title: String {
        switch self {
        case .movie: return L("Movies")
        case .series: return L("Shows")
        case .boxSet: return L("Collections")
        }
    }

    init?(_ view: Item?) {
        guard let match = Self.allCases.first(where: { $0.collectionType == view?.collectionType }) else { return nil }
        self = match
    }

    /// The catalog last browsed for this kind on this device, as the web app keeps it.
    var lastCatalog: String? {
        get { UserDefaults.standard.string(forKey: "discover.catalog.\(rawValue)") }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "discover.catalog.\(rawValue)") }
    }
}

/// The web app's Discover page (app/discover/page.tsx): a catalog's posters, with its kind as tabs,
/// a catalog picker, its genres and the watched filter.
struct DiscoverView: View {
    @EnvironmentObject private var session: Session
    @State private var views: [Item] = []
    @State private var viewsLoaded = false
    @State private var viewId: String?
    @State private var kind: DiscoverKind = .movie
    @State private var genres: [Item] = []
    /// The genre by name, which carries from one catalog to another; nil is All.
    @State private var genre: String?
    @State private var genresFor: String?
    @State private var filter: ItemFilter?
    @State private var sort: SortKey = .name
    @State private var descending = false
    @State private var items: [Item] = []
    @State private var total = Int.max
    @State private var loading = false
    @State private var failed = false
    /// Which request the items on show answer, so a slow page of an earlier one is dropped.
    @State private var generation = 0

    private static let page = 60
    private static let lastViewKey = "discover.catalog"

    private var view: Item? { views.first { $0.id == viewId } }
    private var untyped: Bool { views.contains { DiscoverKind($0) == nil } }

    /// This kind's catalogs, the untyped ones that hold it too, and the one on show.
    private var siblings: [Item] {
        views.filter { v in
            DiscoverKind(v) == kind || (DiscoverKind(v) == nil && kind != .boxSet) || v.id == viewId
        }
    }

    private var offered: [DiscoverKind] {
        DiscoverKind.allCases.filter { k in
            k == kind || views.contains { DiscoverKind($0) == k } || (untyped && k != .boxSet)
        }
    }

    private var required: Bool { view?.aiostreams?.genreRequired == true }
    private var opening: Item? { genres.first { $0.name == "None" } ?? (required ? genres.first : nil) }
    private var pickable: [Item] { genres.filter { $0.name != "None" } }
    /// A catalog that needs a genre and lacks None has no All.
    private var withAll: Bool { !required || opening?.name == "None" }
    private var genreItem: Item? {
        if let genre { return genres.first { $0.name?.lowercased() == genre.lowercased() } }
        return opening
    }
    private var genreAsPills: Bool {
        let names = pickable.map { $0.name ?? "" }
        return names.count <= 12 && names.reduce(0) { $0 + $1.count } <= 120
    }

    private var filters: [ItemFilter] { session.isStock ? ItemFilter.allCases : [.unplayed] }

    /// What the grid shows; a change starts it again from the top.
    private var query: String {
        "\(viewId ?? "")|\(kind.rawValue)|\(genresFor == viewId ? genreItem?.id ?? "" : "-")|\(filter?.rawValue ?? "")|\(sort.rawValue)|\(descending)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.px(16)) {
                if viewsLoaded && views.isEmpty {
                    PageTitle(text: L("Discover"))
                    Text(L("Nothing here."))
                        .foregroundStyle(Theme.gray400)
                        .pagePadding()
                        .focusable()
                } else {
                    header
                    controls
                    if failed {
                        Text(L("Could not load this catalog"))
                            .font(Theme.font(Theme.lg, .semibold))
                            .pagePadding()
                            .focusable()
                    } else {
                        PosterGrid(items: items) { Task { await more() } }
                        if loading { ProgressView().frame(maxWidth: .infinity) }
                        if !loading && total != Int.max && items.isEmpty {
                            Text(L("Nothing here."))
                                .foregroundStyle(Theme.gray400)
                                .pagePadding()
                                .focusable()
                        }
                    }
                }
            }
            .padding(.bottom, pageMargin)
        }
        .edgeToEdge()
        .task { await loadViews() }
        .task(id: viewId) { await loadGenres() }
        .task(id: query) {
            guard viewId != nil, genresFor == viewId else { return }
            await reload()
        }
    }

    // MARK: - Header

    /// The catalog's name with its type beside it, and its pickers at the far side.
    private var header: some View {
        HStack(alignment: .center, spacing: Theme.px(12)) {
            Text(view?.name ?? L("Discover"))
                .css("page-title")
                .font(Theme.font(Theme.xl3, .bold))
                .lineLimit(1)
            if let label = DiscoverKind(view)?.title {
                Text(label)
                    .css("discover-label")
                    .font(Theme.font(Theme.lg))
                    .foregroundStyle(Theme.gray400)
            }
            // A catalog's total is a guess until it has been read to the end.
            if filter == nil, total != Int.max, session.isStock || items.count >= total {
                Text(L("%ld titles", total))
                    .css("discover-count")
                    .font(Theme.font(Theme.sm))
                    .foregroundStyle(Theme.gray400)
            }
            Spacer(minLength: Theme.px(16))
            HStack(spacing: Theme.px(8)) {
                if siblings.count > 1 { catalogPicker }
                if !pickable.isEmpty && !genreAsPills { genreMenu }
            }
            .css("page-actions")
        }
        .css("page-header")
        .pagePadding()
        .padding(.top, Theme.px(40))
        .focusSection()
    }

    private var catalogPicker: some View {
        Menu {
            ForEach(siblings) { v in
                Button { open(v.id, kind: DiscoverKind(v) ?? (kind == .boxSet ? .movie : kind)) } label: {
                    if v.id == viewId { Label(v.name ?? "", systemImage: "checkmark") } else { Text(v.name ?? "") }
                }
            }
        } label: {
            Label(view?.name ?? L("Catalog"), systemImage: "chevron.down")
                .labelStyle(TrailingIconLabel())
        }
        .buttonStyle(SoftPillStyle())
        .css("catalog-picker")
    }

    /// A long list of genres, years or services, which pills would run on for.
    private var genreMenu: some View {
        Menu {
            if withAll {
                Button { genre = nil } label: {
                    if genreName == nil { Label(L("All"), systemImage: "checkmark") } else { Text(L("All")) }
                }
            }
            ForEach(pickable) { g in
                Button { genre = g.name } label: {
                    if genreName == g.name { Label(g.name ?? "", systemImage: "checkmark") } else { Text(g.name ?? "") }
                }
            }
        } label: {
            Label(genreName ?? L("All"), systemImage: "chevron.down")
                .labelStyle(TrailingIconLabel())
        }
        .buttonStyle(SoftPillStyle(selected: genreName != nil))
        .css("genre-picker")
    }

    /// The genre picked, or the one the catalog opens with when it has no All.
    private var genreName: String? { genre ?? (withAll ? nil : opening?.name) }

    // MARK: - Tabs and pills

    private var controls: some View {
        VStack(alignment: .leading, spacing: Theme.px(4)) {
            if offered.count > 1 {
                HStack(spacing: Theme.px(4)) {
                    ForEach(offered, id: \.self) { k in
                        Button(k.title) { switchKind(k) }
                            .buttonStyle(SoftPillStyle(selected: k == kind))
                            .css("pill-tab", ["data-selected": cssFlag(k == kind)])
                    }
                }
                .css("pill-tabs", ["data-name": "discover-type"])
                .padding(Theme.px(4))
                .background(Capsule().fill(Color.white.opacity(0.06)))
                .pagePadding()
                .padding(.vertical, Theme.px(4))
                .focusSection()
            }
            if !pickable.isEmpty && genreAsPills {
                ScrollView(.horizontal) {
                    HStack(spacing: Theme.px(8)) {
                        if withAll {
                            Button(L("All")) { genre = nil }
                                .buttonStyle(SoftPillStyle(selected: genreName == nil))
                                .css("genre-pill", ["data-selected": cssFlag(genreName == nil)])
                        }
                        ForEach(pickable) { g in
                            Button(g.name ?? "") { genre = g.name }
                                .buttonStyle(SoftPillStyle(selected: genreName == g.name))
                                .css("genre-pill", ["data-selected": cssFlag(genreName == g.name)])
                        }
                    }
                    .css("genre-pills")
                    .pagePadding()
                    .padding(.vertical, Theme.px(8))
                }
                .scrollClipDisabled()
                .focusSection()
            }
            SortFilterBar(filters: filters, filter: $filter,
                          sorts: session.isStock ? SortKey.allCases : [], sort: $sort, descending: $descending)
        }
        .css("discover-filters")
    }

    // MARK: - Choosing

    private func open(_ id: String, kind next: DiscoverKind) {
        if id != viewId {
            filter = nil
            items = []
            total = Int.max
        }
        kind = next
        viewId = id
    }

    /// The catalog of the same name in the other kind when there is one, else this catalog filtered
    /// when it holds both, else the one of that kind last browsed.
    private func switchKind(_ next: DiscoverKind) {
        guard next != kind else { return }
        if let sibling = views.first(where: { $0.name == view?.name && DiscoverKind($0) == next && $0.id != viewId }) {
            return open(sibling.id, kind: next)
        }
        if view != nil && DiscoverKind(view) == nil { return open(viewId!, kind: next) }
        if items.contains(where: { $0.type == next.rawValue }) { return open(viewId!, kind: next) }
        let target = views.first { $0.id == next.lastCatalog && DiscoverKind($0) == next }
            ?? views.first { DiscoverKind($0) == next }
        if let target { open(target.id, kind: next) }
    }

    // MARK: - Loading

    private func loadViews() async {
        guard !viewsLoaded, let client = session.client, let userId = session.userId else { return }
        let result: ItemsResult? = try? await client.get("/UserViews", ["userId": userId])
        views = (result?.items ?? []).filter(isBrowsable)
        viewsLoaded = true
        // The catalog last browsed on this device, or the first.
        let last = UserDefaults.standard.string(forKey: Self.lastViewKey)
        if let target = views.first(where: { $0.id == last }) ?? views.first {
            open(target.id, kind: DiscoverKind(target) ?? .movie)
        }
    }

    private func loadGenres() async {
        guard let viewId, let client = session.client, let userId = session.userId else { return }
        let result: ItemsResult? = try? await client.get("/Genres", ["userId": userId, "ParentId": viewId])
        guard !Task.isCancelled else { return }
        genres = result?.items ?? []
        // A genre carried from another catalog is dropped when this one lacks it.
        if let genre, !genres.contains(where: { $0.name?.lowercased() == genre.lowercased() }) { self.genre = nil }
        genresFor = viewId
    }

    private func reload() async {
        guard let viewId else { return }
        UserDefaults.standard.set(viewId, forKey: Self.lastViewKey)
        kind.lastCatalog = viewId
        generation += 1
        items = []
        total = Int.max
        failed = false
        loading = false
        await more()
    }

    private func more() async {
        guard !loading, items.count < total, let viewId, let client = session.client,
              let userId = session.userId else { return }
        let asked = generation
        loading = true
        defer { if asked == generation { loading = false } }
        let types = view.map { DiscoverKind($0) == kind ? libraryTypes($0) : kind.rawValue } ?? kind.rawValue
        do {
            let result: ItemsResult = try await client.get("/Items", [
                "userId": userId,
                "ParentId": viewId,
                "StartIndex": String(items.count),
                "Limit": String(Self.page),
                "IncludeItemTypes": types,
                "GenreIds": genreItem?.id,
                "Recursive": "true",
                "EnableTotalRecordCount": "true",
                "Filters": filter?.jellyfin,
                "SortBy": session.isStock ? sort.fields : nil,
                "SortOrder": session.isStock ? (descending ? "Descending" : "Ascending") : nil,
            ])
            guard asked == generation else { return }
            let page = result.items ?? []
            items.append(contentsOf: page.filter { new in !items.contains { $0.id == new.id } })
            total = page.isEmpty ? items.count : (result.totalRecordCount ?? Int.max)
        } catch {
            guard asked == generation, !Task.isCancelled else { return }
            if items.isEmpty { failed = true } else { total = items.count }
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var session: Session
    let view: Item
    /// Unwatched on any server; the rest, and the sorts, on a plain Jellyfin server, as the web app
    /// offers them: an AIOStreams catalog keeps its own order, and finds those few only page by page.
    @State private var filter: ItemFilter?
    @State private var sort: SortKey = .name
    @State private var descending = false
    @State private var items: [Item] = []
    @State private var total = Int.max
    @State private var genre: String?
    @State private var loading = false
    @State private var started = false

    private static let page = 60

    var body: some View {
        ScrollView {
            PageTitle(text: view.name ?? L("Library"))
            SortFilterBar(filters: session.isStock ? ItemFilter.allCases : [.unplayed], filter: $filter,
                          sorts: session.isStock ? SortKey.allCases : [], sort: $sort, descending: $descending)
            PosterGrid(items: items) { Task { await more() } }
            if loading { ProgressView().padding() }
            if !loading && started && items.isEmpty {
                Text(L("Nothing in this library.")).foregroundStyle(Theme.gray400)
            }
        }
        .edgeToEdge()
        .task {
            guard !started, let client = session.client, let userId = session.userId else { return }
            started = true
            genre = await openingGenre(client, userId: userId, view: view)
            await more()
        }
        .onChange(of: "\(filter?.rawValue ?? "")|\(sort.rawValue)|\(descending)") { _, _ in
            Task { await reload() }
        }
    }

    private func reload() async {
        items = []
        total = Int.max
        await more()
    }

    private func more() async {
        guard !loading, items.count < total, let client = session.client, let userId = session.userId else { return }
        loading = true
        defer { loading = false }
        let result: ItemsResult? = try? await client.get("/Items", [
            "userId": userId,
            "ParentId": view.id,
            "StartIndex": String(items.count),
            "Limit": String(Self.page),
            "IncludeItemTypes": view.type == "BoxSet" ? nil : libraryTypes(view),
            "GenreIds": genre,
            "Recursive": "true",
            "EnableTotalRecordCount": "true",
            "Filters": filter?.jellyfin,
            "SortBy": session.isStock ? sort.fields : nil,
            "SortOrder": session.isStock ? (descending ? "Descending" : "Ascending") : nil,
        ])
        let page = result?.items ?? []
        items.append(contentsOf: page.filter { new in !items.contains { $0.id == new.id } })
        total = page.isEmpty ? items.count : (result?.totalRecordCount ?? Int.max)
    }
}

// MARK: - Favourites

struct FavouritesView: View {
    @EnvironmentObject private var session: Session
    /// The web app's favourites sorts, newest added first.
    @State private var sort: SortKey = .added
    @State private var descending = true
    @State private var items: [Item] = []
    @State private var loaded = false

    var body: some View {
        ScrollView {
            PageTitle(text: L("Favourites"))
            SortFilterBar(filter: .constant(nil), sorts: [.added, .name, .released, .rating], sort: $sort, descending: $descending)
            if loaded && items.isEmpty {
                Text(L("Titles you favourite show here."))
                    .font(Theme.font(Theme.base))
                    .foregroundStyle(Theme.gray400)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pagePadding()
                    .padding(.vertical, pageMargin)
                    .focusable()
            }
            PosterGrid(items: items)
        }
        .edgeToEdge()
        .task { await load() }
        .refreshOnReturn { await load() }
        .reloadOnWatchChange { await load() }
        .onChange(of: "\(sort.rawValue)|\(descending)") { _, _ in Task { await load() } }
    }

    private func load() async {
        guard let client = session.client, let userId = session.userId else { return }
        let result: ItemsResult? = try? await client.get("/Items", [
            "userId": userId,
            "Filters": "IsFavorite",
            "Recursive": "true",
            "IncludeItemTypes": "Movie,Series,Episode",
            "SortBy": sort.fields,
            "SortOrder": descending ? "Descending" : "Ascending",
        ])
        items = result?.items ?? []
        loaded = true
    }
}

// MARK: - Search

struct SearchView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var prefs: Preferences
    /// A channel picked from the results, which plays live.
    @State private var choice: VersionChoice?
    @State private var term = ""
    @State private var results: [Item] = []
    @State private var searching = false
    /// How far in from the left the search keeps its content, which the grid keyboard makes wide.
    @State private var leadingInset: CGFloat = 0

    /// The grid keyboard, down the left side, rather than the full one across the top.
    private var sideKeyboard: Bool { leadingInset > Theme.px(200) }

    var body: some View {
        ZStack {
            // Measures the room the keyboard leaves, from a view that keeps to it.
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading } action: { leadingInset = $0 }
            grid(in: sideKeyboard ? .trailing : .horizontal)
        }
        .searchable(text: $term, prompt: L("Movies, shows and channels"))
        .playFlow($choice)
        .task(id: term) { await search() }
    }

    private func grid(in edges: Edge.Set) -> some View {
        ScrollView {
            // Live TV channels the search finds (server v2.38), which play rather than open a page.
            let channels = prefs.liveTv == "off" ? [] : results.filter(\.isChannel)
            if !channels.isEmpty {
                VStack(alignment: .leading, spacing: Theme.px(8)) {
                    Text(L("Channels")).font(Theme.font(Theme.xl, .semibold)).pagePadding()
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: Theme.px(16)) {
                            ForEach(channels) { channel in
                                ChannelCard(channel: channel, airing: nil) {
                                    RecentChannels.note(channel.id)
                                    choice = VersionChoice(item: channel, startMs: nil, mode: .straight)
                                }
                            }
                        }
                        .pagePadding()
                        .padding(.vertical, Theme.px(8))
                    }
                    .scrollClipDisabled()
                }
                .focusSection()
            }
            if prefs.combineSearch {
                PosterGrid(items: results.filter { !$0.isChannel }, fitting: true)
            } else {
                // A section each, as the web app's search shows them unless they're combined.
                let movies = results.filter { $0.type == "Movie" }
                let shows = results.filter(\.isSeries)
                VStack(alignment: .leading, spacing: Theme.px(8)) {
                    if !movies.isEmpty {
                        Text(L("Movies")).font(Theme.font(Theme.xl, .semibold)).pagePadding()
                        PosterGrid(items: movies, fitting: true)
                    }
                    if !shows.isEmpty {
                        Text(L("Shows")).font(Theme.font(Theme.xl, .semibold)).pagePadding()
                        PosterGrid(items: shows, fitting: true)
                    }
                }
            }
            if searching { ProgressView() }
            if !searching && term.count >= 2 && results.isEmpty {
                Text(L("No results for “%@”.", "\(term)")).font(Theme.font(Theme.base)).foregroundStyle(Theme.gray400)
            }
        }
        .css("search-results")
        // Edge to edge across, but under the full keyboard, which takes the top of the screen:
        // ignoring that inset or drawing past the scroll view put results behind it. The grid
        // keyboard takes the left instead, so then only the right is ignored.
        .ignoresSafeArea(edges: edges)
    }

    private func search() async {
        guard term.count >= 2 else {
            results = []
            return
        }
        // Waits for typing to pause.
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled, let client = session.client, let userId = session.userId else { return }
        searching = true
        defer { searching = false }
        let result: ItemsResult? = try? await client.get("/Items", [
            "userId": userId,
            "SearchTerm": term,
            "Recursive": "true",
            "IncludeItemTypes": prefs.liveTv == "off" ? "Movie,Series" : "Movie,Series,TvChannel",
            "Limit": "48",
        ])
        if !Task.isCancelled { results = result?.items ?? [] }
    }
}

// MARK: - Sorts and filters

/// The web app's sorts (components/media/sort-picker.tsx), by Jellyfin's sort fields.
enum SortKey: String, CaseIterable {
    case name, added, released, rating, runtime

    var title: String {
        switch self {
        case .name: return L("Name")
        case .added: return L("Date added")
        case .released: return L("Release date")
        case .rating: return L("Rating")
        case .runtime: return L("Runtime")
        }
    }

    var fields: String {
        switch self {
        case .name: return "SortName"
        case .added: return "DateCreated,SortName"
        case .released: return "PremiereDate,ProductionYear,SortName"
        case .rating: return "CommunityRating,SortName"
        case .runtime: return "Runtime,SortName"
        }
    }

    /// Names read A to Z first; the rest newest, highest or longest first.
    var startsDescending: Bool { self != .name }
}

/// The web app's library filters, by Jellyfin's filter names.
enum ItemFilter: String, CaseIterable {
    case unplayed, resumable, played, favorite

    var title: String {
        switch self {
        case .unplayed: return L("Unwatched")
        case .resumable: return L("In progress")
        case .played: return L("Watched")
        case .favorite: return L("Favourites")
        }
    }

    var jellyfin: String {
        switch self {
        case .unplayed: return "IsUnplayed"
        case .resumable: return "IsResumable"
        case .played: return "IsPlayed"
        case .favorite: return "IsFavorite"
        }
    }
}

/// Pills for a page's filters and sorts: choosing the sort it's on turns its direction round.
struct SortFilterBar: View {
    var filters: [ItemFilter] = []
    @Binding var filter: ItemFilter?
    var sorts: [SortKey] = []
    @Binding var sort: SortKey
    @Binding var descending: Bool

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.px(8)) {
                if !filters.isEmpty {
                    Button(L("All")) { filter = nil }
                        .buttonStyle(SoftPillStyle(selected: filter == nil))
                    ForEach(filters, id: \.self) { option in
                        Button(option.title) { filter = option }
                            .buttonStyle(SoftPillStyle(selected: filter == option))
                    }
                }
                if !filters.isEmpty && !sorts.isEmpty {
                    Rectangle().fill(.white.opacity(0.15)).frame(width: Theme.px(1), height: Theme.px(24))
                        .padding(.horizontal, Theme.px(8))
                }
                ForEach(sorts, id: \.self) { option in
                    Button {
                        if sort == option { descending.toggle() } else {
                            sort = option
                            descending = option.startsDescending
                        }
                    } label: {
                        HStack(spacing: Theme.px(4)) {
                            Text(option.title)
                            if sort == option {
                                Image(systemName: descending ? "arrow.down" : "arrow.up")
                                    .font(.system(size: Theme.px(11), weight: .semibold))
                            }
                        }
                    }
                    .buttonStyle(SoftPillStyle(selected: sort == option))
                }
            }
            .pagePadding()
            .padding(.vertical, Theme.px(8))
        }
        .scrollClipDisabled()
        .focusSection()
    }
}
