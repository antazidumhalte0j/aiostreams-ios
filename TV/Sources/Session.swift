import Foundation
import Security
import SwiftUI

/// A server this Apple TV has connected to, as the web app's standalone build keeps them
/// (lib/jellyfin/servers.ts): each keeps its own sign-in, whose token is in the Keychain.
struct SavedServer: Codable, Identifiable, Equatable {
    var base: String
    var name: String?
    var logo: String?
    var lastUsed: Date
    var userId: String?
    var userName: String?

    var id: String { base }

    /// The address without its scheme, as the picker's cards show it.
    var address: String {
        base.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
    }

    var title: String { name ?? URL(string: base)?.host ?? address }

    var logoURL: URL? {
        guard let logo, !logo.isEmpty, let base = URL(string: base) else { return nil }
        return URL(string: logo, relativeTo: base)?.absoluteURL
    }
}

/// The servers this Apple TV signed in to, kept across launches, and the one it's on.
@MainActor
final class Session: ObservableObject {
    enum Stage: Equatable {
        case needsServer
        case needsSignIn
        case signedIn
    }

    @Published private(set) var stage: Stage = .needsServer
    @Published private(set) var serverName: String?
    /// A plain Jellyfin server rather than AIOStreams, as the web app tells: its libraries sort and
    /// filter as asked, where an AIOStreams catalog keeps its own order.
    @Published private(set) var isStock = false
    /// What the AIOStreams server offers, by the web app's feature names (`dropped`, `parties`…).
    @Published private(set) var features: [String: Int] = [:]
    /// The server's CSS and its community site, from its public info.
    @Published private(set) var serverCss: String?
    @Published private(set) var community: String?
    @Published private(set) var userName: String?
    /// Who's watching is asked before the pages show (Ask when the app opens).
    @Published private(set) var asking = false
    /// Every server connected to, the latest first.
    @Published private(set) var servers: [SavedServer] = []
    private var leftAt: Date?

    /// Ask when the app opens, and when it's come back to after half an hour, as the web app's
    /// Who's watching setting does (kept on this Apple TV).
    static var askWho: Bool {
        get { UserDefaults.standard.bool(forKey: "account.askWho") }
        set { UserDefaults.standard.set(newValue, forKey: "account.askWho") }
    }
    private(set) var client: JellyfinClient?
    private(set) var userId: String?

    private let defaults = UserDefaults.standard

    init() {
        servers = Self.load()
        migrate()
        guard let current = defaults.string(forKey: Keys.server),
              let server = servers.first(where: { $0.base == current }) else { return }
        enter(server, asking: Self.askWho)
    }

    private static func makeClient(_ base: URL) -> JellyfinClient {
        JellyfinClient(base: base, token: nil, deviceId: AppInfo.deviceId, deviceName: AppInfo.deviceName)
    }

    static func client(for server: SavedServer) -> JellyfinClient? {
        guard let base = URL(string: server.base) else { return nil }
        var client = makeClient(base)
        client.token = Keychain.read(Keys.token(server.base))
        return client
    }

    /// Reads whether the server is AIOStreams or plain Jellyfin.
    func readServerKind() async {
        guard let client else { return }
        if let info: PublicSystemInfo = try? await client.get("/System/Info/Public") {
            isStock = info.aiostreams == nil
            features = info.aiostreams?.features ?? [:]
            serverCss = info.aiostreams?.css.flatMap { $0.isEmpty ? nil : $0 }
            community = info.aiostreams?.community.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// Checks the address answers as this kind of server before keeping it, then goes to it:
    /// signed in already where this Apple TV has been before.
    func connect(to address: String) async throws {
        guard let base = JellyfinClient.normalize(address) else {
            throw JellyfinError(status: 0, message: L("That is not a valid address."))
        }
        let info: PublicSystemInfo = try await Self.makeClient(base).get("/System/Info/Public")
        var server = servers.first(where: { $0.base == base.absoluteString })
            ?? SavedServer(base: base.absoluteString, lastUsed: Date())
        server.name = info.serverName
        server.logo = info.aiostreams?.logo
        AppLog.info("session", "connected to \(base.host ?? "?") (\(info.serverName ?? "unnamed"))")
        enter(server, asking: false)
    }

    /// Goes to a saved server, signed in as whoever was last there.
    func choose(_ server: SavedServer) {
        enter(server, asking: false)
    }

    private func enter(_ server: SavedServer, asking: Bool) {
        guard var client = Self.client(for: server) else { return }
        var server = server
        server.lastUsed = Date()
        save(server)
        defaults.set(server.base, forKey: Keys.server)
        serverName = server.name
        isStock = false
        features = [:]
        if client.token != nil, let user = server.userId {
            userId = user
            userName = server.userName
            stage = .signedIn
            self.asking = asking
        } else {
            client.token = nil
            userId = nil
            userName = nil
            stage = .needsSignIn
            self.asking = false
        }
        self.client = client
    }

    func signIn(_ result: AuthResult) {
        guard var client, var server = current else { return }
        client.token = result.accessToken
        self.client = client
        userId = result.user.id
        userName = result.user.name
        Keychain.write(Keys.token(server.base), result.accessToken)
        server.userId = result.user.id
        server.userName = result.user.name
        save(server)
        stage = .signedIn
        asking = false
    }

    func signOut() {
        guard let server = current else {
            stage = .needsServer
            return
        }
        signOut(of: server)
    }

    /// Ends a server's sign-in, this one's or another's from the picker.
    func signOut(of server: SavedServer) {
        if let client = Self.client(for: server), client.token != nil {
            Task { await client.fire("/Sessions/Logout", body: [:]) }
        }
        Keychain.delete(Keys.token(server.base))
        var signedOut = server
        signedOut.userId = nil
        signedOut.userName = nil
        save(signedOut)
        guard server.base == current?.base else { return }
        client?.token = nil
        userId = nil
        userName = nil
        asking = false
        stage = .needsSignIn
    }

    /// Whoever was watching carries on, without signing in again.
    func carryOn() { asking = false }

    /// Who's watching, asked again while still signed in, so another profile is entered through
    /// this session (as the web app switches profile) rather than signed in to afresh: a profile
    /// signed in with a Quick Connect code has no password to type.
    func ask() {
        guard stage == .signedIn else { return }
        asking = true
    }

    /// The app went to the background, or came back: after half an hour away, who's watching is asked.
    func left() { leftAt = Date() }

    func returned() {
        defer { leftAt = nil }
        guard stage == .signedIn, Self.askWho, let leftAt, Date().timeIntervalSince(leftAt) >= 1800 else { return }
        asking = true
    }

    /// Back to the servers, keeping this one's sign-in for when it's chosen again.
    func leaveServer() {
        defaults.removeObject(forKey: Keys.server)
        client = nil
        userId = nil
        userName = nil
        serverName = nil
        asking = false
        stage = .needsServer
    }

    /// Removes a server from this Apple TV, signing out of it.
    func forget(_ server: SavedServer) {
        signOut(of: server)
        servers.removeAll { $0.base == server.base }
        store()
        if server.base == defaults.string(forKey: Keys.server) { leaveServer() }
    }

    /// Removes the server this Apple TV is on.
    func forgetServer() {
        if let current { forget(current) } else { leaveServer() }
    }

    /// The token expired or was revoked on the configure page.
    func expired() {
        AppLog.warn("session", "the server no longer accepts this sign-in")
        signOut()
    }

    /// Where a saved server stands, as its card shows it: who's signed in there, signed out, or
    /// not answering. Its name and logo now are saved over the old ones.
    enum Status: Equatable {
        case signedIn(String)
        case signedOut
        case unreachable
    }

    func check(_ server: SavedServer) async -> Status {
        guard let client = Self.client(for: server) else { return .unreachable }
        async let info = Self.publicInfo(client)
        async let me = Self.me(client)
        let (answer, user) = await (info, me)
        if let answer, var saved = servers.first(where: { $0.base == server.base }) {
            let before = saved
            saved.name = answer.serverName ?? saved.name
            saved.logo = answer.aiostreams?.logo
            if saved != before { save(saved) }
        }
        switch user {
        case .success(let user)?: return .signedIn(user.name ?? server.userName ?? "")
        // As the session reads it: only a refused token means signed out.
        case .failure(let error)? where error.status == 401: return .signedOut
        case .failure?: return .unreachable
        case nil: return answer == nil ? .unreachable : .signedOut
        }
    }

    private nonisolated static func publicInfo(_ client: JellyfinClient) async -> PublicSystemInfo? {
        try? await client.get("/System/Info/Public")
    }

    /// Who the server's token is, or why not; nil without one.
    private nonisolated static func me(_ client: JellyfinClient) async -> Result<AuthResult.User, JellyfinError>? {
        guard client.token != nil else { return nil }
        do {
            return .success(try await client.get("/Users/Me"))
        } catch let error as JellyfinError {
            return .failure(error)
        } catch {
            return .failure(JellyfinError(status: 0, message: error.localizedDescription))
        }
    }

    private var current: SavedServer? {
        guard let base = defaults.string(forKey: Keys.server) else { return nil }
        return servers.first { $0.base == base }
    }

    /// Keeps a server's details, in the order they were last used.
    private func save(_ server: SavedServer) {
        if let index = servers.firstIndex(where: { $0.base == server.base }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        servers.sort { $0.lastUsed > $1.lastUsed }
        store()
    }

    private func store() {
        if let data = try? JSONEncoder().encode(servers) { defaults.set(data, forKey: Keys.servers) }
    }

    private static func load() -> [SavedServer] {
        guard let data = UserDefaults.standard.data(forKey: Keys.servers),
              let servers = try? JSONDecoder().decode([SavedServer].self, from: data) else { return [] }
        return servers.sorted { $0.lastUsed > $1.lastUsed }
    }

    /// The one server earlier versions kept becomes the first saved one, still signed in.
    private func migrate() {
        guard servers.isEmpty, let base = defaults.string(forKey: Keys.server) else { return }
        var server = SavedServer(base: base, name: defaults.string(forKey: Keys.oldServerName), lastUsed: Date())
        if let token = Keychain.read(Keys.oldToken) {
            Keychain.write(Keys.token(base), token)
            Keychain.delete(Keys.oldToken)
            server.userId = defaults.string(forKey: Keys.oldUserId)
            server.userName = defaults.string(forKey: Keys.oldUserName)
        }
        for key in [Keys.oldServerName, Keys.oldUserId, Keys.oldUserName] { defaults.removeObject(forKey: key) }
        servers = [server]
        store()
        AppLog.info("session", "kept the server from before as the first of several")
    }

    private enum Keys {
        /// The server this Apple TV is on.
        static let server = "server.base"
        static let servers = "servers"
        static func token(_ base: String) -> String { "token \(base)" }
        // Where earlier versions kept their one server's sign-in.
        static let oldServerName = "server.name"
        static let oldUserId = "user.id"
        static let oldUserName = "user.name"
        static let oldToken = "user.token"
    }
}

/// Generic password items for this app alone.
enum Keychain {
    private static let service = "io.github.aiostreams-ios.tv"

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    static func read(_ key: String) -> String? {
        var query = query(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ key: String, _ value: String) {
        delete(key)
        var item = query(key)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }
}
