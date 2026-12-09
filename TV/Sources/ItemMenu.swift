import SwiftUI

// The web app's item menu (components/item-menu.tsx), which a TV opens by holding select
// on a card: play, go to the show or open the title, watched, watched up to here, remove
// from Continue watching, and favourite.

extension Notification.Name {
    /// Watched or favourite state changed, so pages showing it load again.
    static let watchStateChanged = Notification.Name("aiostreams.watchStateChanged")
}

private struct PlayItemKey: EnvironmentKey {
    static let defaultValue: (Item, PlayMode) -> Void = { _, _ in }
}

private struct OpenRouteKey: EnvironmentKey {
    static let defaultValue: (Route) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Plays a title from anywhere: its versions, or one straight away, then the player.
    var playItem: (Item, PlayMode) -> Void {
        get { self[PlayItemKey.self] }
        set { self[PlayItemKey.self] = newValue }
    }

    /// Opens a page on the current place's stack.
    var openRoute: (Route) -> Void {
        get { self[OpenRouteKey.self] }
        set { self[OpenRouteKey.self] = newValue }
    }
}

struct ItemMenu: ViewModifier {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var prefs: Preferences
    @Environment(\.playItem) private var play
    @Environment(\.openRoute) private var openRoute
    @Environment(\.removeFromPlaylist) private var removeFromPlaylist
    let item: Item
    @State private var adding = false
    /// On the title's own page, where Open would lead nowhere.
    var onPage = false
    /// A Next up episode, whose show can be dropped from there.
    var offerDrop = false

    private var played: Bool { item.userData?.played == true }

    /// Whether Play would start a version without listing them.
    private var playsStraight: Bool {
        prefs.autoPlayFirst || (item.resumeMs != nil && LastVersions.get(item.id) != nil)
    }
    private var favourite: Bool { item.userData?.isFavorite == true }

    /// Whether Custom CSS leaves the menu's item in, as the web app's `item-menu` names them.
    private func shows(_ name: String) -> Bool {
        let menu = StyleNode(ui: "item-menu")
        let entry = StyleNode(tag: "div", attributes: ["data-name": name], classes: ["UI-ContextMenu__item"])
        return !CustomStyles.shared.engine.style([menu, entry]).hidden
    }

    func body(content: Content) -> some View {
        content.contextMenu {
            if item.playable {
                if shows("play") {
                    Button { play(item, .usual) } label: {
                        Label(item.resumeMs != nil ? L("Resume") : L("Play"), systemImage: "play.fill")
                    }
                }
                // The other way to start, as holding Play does in the web app.
                if !shows(playsStraight ? "choose-version" : "play-now") {
                    // Left out by Custom CSS.
                } else if playsStraight {
                    Button { play(item, .list) } label: {
                        Label(L("Choose a version"), systemImage: "list.bullet")
                    }
                } else {
                    Button { play(item, .straight) } label: {
                        Label(L("Play straight away"), systemImage: "forward.end")
                    }
                }
            }
            if !shows("open") {
                // Left out by Custom CSS.
            } else if item.isEpisode, let seriesId = item.seriesId {
                Button {
                    openRoute(.item(Item(id: seriesId, name: item.seriesName, type: "Series")))
                } label: {
                    Label(L("Go to show"), systemImage: "tv")
                }
            } else if !onPage {
                Button {
                    openRoute(item.isFolder ? .library(item) : .item(item))
                } label: {
                    Label(L("Open"), systemImage: "info.circle")
                }
            }
            if item.type != "BoxSet" {
                // Watched before but started again: marking it watched finishes this time through.
                if shows("watched"), !played || item.resumeMs != nil {
                    Button {
                        act { client, userId in
                            try await client.call("POST", "/UserPlayedItems/\(item.id)", ["userId": userId])
                        }
                    } label: {
                        Label(L("Mark watched"), systemImage: "checkmark")
                    }
                }
                if shows("watched"), played {
                    Button {
                        act { client, userId in
                            try await client.call("DELETE", "/UserPlayedItems/\(item.id)", ["userId": userId])
                        }
                    } label: {
                        Label(L("Mark unwatched"), systemImage: "arrow.uturn.backward")
                    }
                }
                if shows("watched-up-to"), item.isEpisode, item.seriesId != nil {
                    Button {
                        act { client, userId in try await markUpTo(client: client, userId: userId) }
                    } label: {
                        Label(L("Mark watched up to here"), systemImage: "checkmark.circle")
                    }
                }
                if shows("remove-resume"), item.resumeMs != nil {
                    Button {
                        act { client, userId in
                            let _: UserData? = try await client.post(
                                "/UserItems/\(item.id)/UserData",
                                ["userId": userId],
                                body: ["PlaybackPositionTicks": 0]
                            )
                        }
                    } label: {
                        Label(L("Remove from continue watching"), systemImage: "arrow.counterclockwise")
                    }
                }
            }
            // Dropping a show takes it off Next up for good, on a server that keeps it (a
            // dislike, which a like undoes).
            if offerDrop, session.features["dropped"] ?? 0 > 0, let seriesId = item.seriesId {
                Button {
                    act { client, userId in
                        try await client.call("POST", "/UserItems/\(seriesId)/Rating", ["userId": userId, "Likes": "false"])
                    }
                } label: {
                    Label(L("Drop show"), systemImage: "hand.thumbsdown")
                }
            }
            if shows("favourite"), favourite || item.type == "Movie" || item.isSeries {
                Button {
                    act { client, userId in
                        try await client.call(favourite ? "DELETE" : "POST", "/UserFavoriteItems/\(item.id)", ["userId": userId])
                    }
                } label: {
                    Label(favourite ? L("Remove favourite") : L("Add favourite"), systemImage: favourite ? "heart.slash" : "heart")
                }
            }
            if item.playable || item.isSeries {
                Button { adding = true } label: { Label(L("Add to playlist"), systemImage: "text.badge.plus") }
            }
            if let removeFromPlaylist {
                Button(role: .destructive) { removeFromPlaylist(item) } label: {
                    Label(L("Remove from playlist"), systemImage: "minus.circle")
                }
            }
        }
        .fullScreenCover(isPresented: $adding) {
            AddToPlaylist(item: item) { adding = false }
                .environmentObject(session)
                .presentationBackground(.clear)
        }
    }

    private func act(_ change: @escaping (JellyfinClient, String) async throws -> Void) {
        guard let client = session.client, let userId = session.userId else { return }
        Task {
            do {
                try await change(client, userId)
            } catch {
                AppLog.warn("menu", "\(error.localizedDescription)")
            }
            NotificationCenter.default.post(name: .watchStateChanged, object: nil)
        }
    }

    /// The server's own endpoint where it has one; otherwise each aired episode up to this one.
    private func markUpTo(client: JellyfinClient, userId: String) async throws {
        do {
            try await client.call("POST", "/AIOStreams/PlayedUpTo/\(item.id)")
            return
        } catch let failure as JellyfinError where failure.status == 404 || failure.status == 405 {
            // An older server: mark them one by one.
        }
        guard let seriesId = item.seriesId else { return }
        let all: ItemsResult = try await client.get("/Shows/\(seriesId)/Episodes", ["userId": userId])
        let season = item.parentIndexNumber ?? 0
        let episode = item.indexNumber ?? 0
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let wanted = (all.items ?? []).filter { candidate in
            guard candidate.userData?.played != true,
                  let s = candidate.parentIndexNumber, let e = candidate.indexNumber else { return false }
            let upTo = s == season ? e <= episode : (season > 0 && s > 0 && s < season)
            let aired = candidate.premiereDate.flatMap { iso.date(from: $0) }.map { $0 <= now } ?? true
            return upTo && aired
        }
        for candidate in wanted {
            try await client.call("POST", "/UserPlayedItems/\(candidate.id)", ["userId": userId])
        }
    }
}

extension View {
    func itemMenu(_ item: Item, onPage: Bool = false, offerDrop: Bool = false) -> some View {
        modifier(ItemMenu(item: item, onPage: onPage, offerDrop: offerDrop))
    }

    /// Loads again when a menu changes what's watched or favourite.
    func reloadOnWatchChange(_ action: @escaping () async -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: .watchStateChanged)) { _ in
            Task { await action() }
        }
    }
}
