import Foundation

/// Usenet and torrent versions on Apple TV, streamed by AIOStreams' engine inside the app
/// (EngineHost), as the web app streams them where its host has the engine
/// (packages/web/src/lib/hosts/shell/streams.ts and lib/playback/start.ts): the release or torrent
/// goes to the engine, which answers with a loopback address the player reads like any other.
@MainActor
final class EngineStreams {
    static let shared = EngineStreams()

    /// Whether versions are asked for as usenet releases: this build has the engine and the
    /// setting is on (as the web app's, on by default).
    nonisolated static var usenet: Bool {
        EngineHost.available && (UserDefaults.standard.object(forKey: "engine.usenet") as? Bool ?? true)
    }

    /// Whether versions are asked for as torrents: off until the setting is turned on.
    nonisolated static var torrents: Bool {
        EngineHost.available && UserDefaults.standard.bool(forKey: "engine.torrents")
    }

    /// Sent when fetching a release's NZB, the web app's default (SABnzbd's header preset).
    private static let userAgent = "SABnzbd/5.1.3"

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private var waiting: [String: CheckedContinuation<URL, Error>] = [:]
    /// Picks one of a release's files when it holds several and names none.
    private var choosers: [String: ([(selector: String, name: String, size: Int64)]) async -> String?] = [:]
    private var live: Set<String> = []
    private var opened = 0
    /// The settings last sent, sent again when they change.
    private var sentSettings: String?
    /// Told when a stream gave the player bytes that turned out wrong, so it loads again.
    private var corrupted: [String: () -> Void] = [:]

    /// Whom to tell when an open stream's bytes turn out wrong, for one opened before its player.
    func onCorrupt(_ id: String, _ handler: @escaping () -> Void) {
        if live.contains(id) { corrupted[id] = handler }
    }

    private init() {
        EngineHost.shared.send = { [weak self] json in self?.received(json) }
    }

    /// Opens the version's release; its address once the start of the file can be read. Close
    /// the id it gives once done with it.
    func open(_ source: MediaSource, itemId: String, client: JellyfinClient,
              onCorrupt: @escaping () -> Void = {}) async throws -> (id: String, url: URL) {
        var what: [String: Any]
        if let release = source.aiostreams?.usenet {
            what = ["usenet": ["nzbUrl": release.nzbUrl, "servers": release.servers, "userAgent": Self.userAgent]]
        } else if let torrent = source.aiostreams?.torrent {
            var ref: [String: Any] = ["infoHash": torrent.infoHash]
            if let fileIdx = torrent.fileIdx { ref["fileIdx"] = fileIdx }
            if let filename = source.aiostreams?.filename { ref["filename"] = filename }
            if let sources = torrent.sources { ref["sources"] = sources }
            what = ["torrent": ref]
        } else {
            throw Failure(errorDescription: L("This version has no address to play."))
        }
        configure()
        opened += 1
        let id = "tv\(opened)"
        let sourceId = source.id
        choosers[id] = { files in
            let index = await client.chooseFile(itemId: itemId, sourceId: sourceId, files: files.map { ($0.name, $0.size) })
            let chosen = index.flatMap { files.indices.contains($0) ? files[$0] : nil }
                ?? files.max { $0.size < $1.size }
            return chosen?.selector
        }
        live.insert(id)
        corrupted[id] = onCorrupt
        what["type"] = "stream-open"
        what["id"] = id
        what["bitrate"] = NSNull()
        send(what)
        AppLog.info("engine", "opening \(what["torrent"] == nil ? "usenet" : "torrent") stream \(id)")
        do {
            let url: URL = try await withTaskCancellationHandler(operation: {
                try await self.ready(id)
            }, onCancel: {
                Task { @MainActor in EngineStreams.shared.settle(id, .failure(CancellationError())) }
            })
            return (id, url)
        } catch {
            close(id)
            throw error
        }
    }

    /// The stream's address once the engine has it.
    private func ready(_ id: String) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                waiting[id] = continuation
            }
        }
    }

    func close(_ id: String) {
        settle(id, .failure(CancellationError()))
        choosers[id] = nil
        corrupted[id] = nil
        guard live.remove(id) != nil else { return }
        send(["type": "stream-close", "id": id])
    }

    /// What the engine takes from the device, as the web app's engineSettings has it on a TV: no
    /// disk cache and no incoming connections. Each engine takes them up when it next starts.
    private func configure() {
        let upload = UserDefaults.standard.object(forKey: "engine.upload") as? Int ?? 0
        let settings: [String: Any] = [
            "type": "engine-settings",
            "upload": upload < 0 ? NSNull() : upload,
            "cache": 0,
            "incoming": false,
            "clientVersion": AppInfo.version,
            "torrent": Self.torrents,
            "usenet": Self.usenet,
            "vpn": NSNull(),
        ]
        guard let json = JSON.encode(settings), json != sentSettings else { return }
        sentSettings = json
        EngineHost.shared.receive(json)
    }

    private func send(_ message: [String: Any]) {
        guard let json = JSON.encode(message) else { return }
        EngineHost.shared.receive(json)
    }

    private func settle(_ id: String, _ result: Result<URL, Error>) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        continuation.resume(with: result)
    }

    private func received(_ text: String) {
        guard let data = text.data(using: .utf8),
              let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = message["type"] as? String,
              let id = message["id"] as? String, live.contains(id)
        else { return }
        switch type {
        case "stream-ready":
            if let address = message["url"] as? String, let url = URL(string: address) {
                AppLog.info("engine", "stream \(id) ready")
                settle(id, .success(url))
            }
        case "stream-files":
            let files = (message["files"] as? [[String: Any]] ?? []).compactMap { file -> (selector: String, name: String, size: Int64)? in
                guard let selector = file["selector"] as? String else { return nil }
                return (selector, file["name"] as? String ?? "", (file["size"] as? NSNumber)?.int64Value ?? 0)
            }
            guard let choose = choosers[id] else { return }
            Task { [weak self] in
                guard let selector = await choose(files) else {
                    self?.settle(id, .failure(Failure(errorDescription: L("This version didn't start."))))
                    return
                }
                guard let self, self.live.contains(id) else { return }
                self.send(["type": "stream-choose", "id": id, "selector": selector])
            }
        case "stream-failed":
            let reason = message["reason"] as? String ?? ""
            AppLog.warn("engine", "stream \(id) failed: \(reason)")
            settle(id, .failure(Failure(errorDescription: Self.describe(reason))))
        case "stream-problem":
            let problem = message["problem"] as? String ?? ""
            AppLog.warn("engine", "stream \(id): \(problem)")
            settle(id, .failure(Failure(errorDescription: Self.describe(problem))))
        case "stream-corrupt":
            AppLog.warn("engine", "stream \(id) sent bytes that were wrong; loading again")
            corrupted[id]?()
        default:
            break
        }
    }

    /// The web app's wording for an engine's problems (lib/streams problemText).
    private static func describe(_ problem: String) -> String {
        switch problem {
        case "noPeers": L("No peers found")
        case "noMetadata": L("No peer sent the torrent's details")
        case "unavailable": L("No peer has the part being played")
        case "noFile": L("The torrent has no such file")
        case "corrupt": L("Bytes already played were wrong")
        case "refused": L("The usenet servers refused the sign-in")
        case "unreachable": L("No usenet server could be reached")
        case "damaged": L("Articles the file can't play without are missing")
        case "closed": L("The stream was closed")
        case "": L("This version didn't start.")
        default: problem
        }
    }
}
