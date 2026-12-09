import Foundation

/// The versions that failed for a title on this device, until one of its versions plays, as the
/// web app keeps them (lib/playback/failover.ts): failing over skips them.
@MainActor
enum FailedVersions {
    private static var failed: [String: Set<String>] = [:]

    static func note(_ itemId: String, _ sourceId: String) {
        failed[itemId, default: []].insert(sourceId)
    }

    static func started(_ itemId: String) {
        failed[itemId] = nil
    }

    /// The versions after `source` in the list that haven't failed here.
    static func after(_ source: MediaSource, in versions: [MediaSource], itemId: String) -> [MediaSource] {
        let tried = failed[itemId] ?? []
        let at = versions.firstIndex { $0.ownId == source.ownId } ?? -1
        return versions.dropFirst(at + 1).filter { $0.ownId != source.ownId && !tried.contains($0.ownId) }
    }
}

/// Starting playback's other settings, the web app's lib/playback/start.ts: starts the first
/// version, then the ones after it a few seconds apart while none is ready, and settles on the
/// earliest in the list that gets ready, an earlier one given a grace period over a later one
/// already ready. The rest are closed.
@MainActor
final class VersionRace {
    struct Won {
        let source: MediaSource
        /// The torrent or usenet stream the engine opened for it, for the player to read.
        let stream: (id: String, url: URL)?
    }

    private final class Attempt {
        let index: Int
        let source: MediaSource
        var done = false
        var stream: (id: String, url: URL)?
        var task: Task<Void, Never>?
        init(index: Int, source: MediaSource) {
            self.index = index
            self.source = source
        }
    }

    /// How long versions have to start before none is played.
    private static let maxWait: Double = 90

    private let client: JellyfinClient
    private let itemId: String
    private let parallel: Int
    private let stagger: Double
    private let grace: Double
    private var candidates: [MediaSource]
    private var rest: (() async -> [MediaSource])?
    private var listing = false
    private var attempts: [Attempt] = []
    private var best: (index: Int, won: Won)?
    private var settled = false
    private var timers: [Task<Void, Never>] = []
    private var continuation: CheckedContinuation<Won?, Never>?

    init(client: JellyfinClient, itemId: String, first: MediaSource, parallel: Int, stagger: Double, grace: Double,
         rest: @escaping () async -> [MediaSource]) {
        self.client = client
        self.itemId = itemId
        self.parallel = max(parallel, 1)
        self.stagger = stagger
        self.grace = grace
        candidates = [first]
        self.rest = rest
    }

    /// The version to play, or nil where none got ready.
    func run() async -> Won? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                later(Self.maxWait) { [weak self] in self?.finish(self?.best?.won) }
                launch()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(nil) }
        }
    }

    private var pending: Int { attempts.filter { !$0.done }.count }

    private func later(_ seconds: Double, _ run: @escaping @MainActor () -> Void) {
        timers.append(Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { run() }
        })
    }

    private func launch() {
        guard !settled else { return }
        if attempts.count < candidates.count { return launchNext() }
        guard let rest else { return listing ? () : giveUp() }
        self.rest = nil
        listing = true
        Task { @MainActor [weak self] in
            let more = await rest()
            guard let self else { return }
            self.listing = false
            self.candidates += more
            if self.settled || self.best != nil || self.pending >= self.parallel { return }
            if self.attempts.count < self.candidates.count { self.launchNext() } else { self.giveUp() }
        }
    }

    private func giveUp() {
        if !settled, best == nil, pending == 0 { finish(nil) }
    }

    private func launchNext() {
        let attempt = Attempt(index: attempts.count, source: candidates[attempts.count])
        attempts.append(attempt)
        let client = client
        let itemId = itemId
        attempt.task = Task { @MainActor [weak self] in
            do {
                let stream = try await Self.ready(attempt.source, itemId: itemId, client: client)
                self?.succeeded(attempt, stream)
            } catch {
                self?.failed(attempt, error)
            }
        }
        if pending < parallel {
            later(stagger) { [weak self] in
                guard let self, self.best == nil, self.pending < self.parallel else { return }
                self.launch()
            }
        }
    }

    private func succeeded(_ attempt: Attempt, _ stream: (id: String, url: URL)?) {
        attempt.done = true
        attempt.stream = stream
        if settled {
            if let stream { EngineStreams.shared.close(stream.id) }
            return
        }
        if attempt.index < (best?.index ?? .max) {
            best = (attempt.index, Won(source: attempt.source, stream: stream))
        }
        decide()
        if !settled { later(grace) { [weak self] in self?.finish(self?.best?.won) } }
    }

    private func failed(_ attempt: Attempt, _ error: Error) {
        attempt.done = true
        guard !settled else { return }
        AppLog.info("start", "version \(attempt.index + 1) failed: \(error.localizedDescription)")
        FailedVersions.note(itemId, attempt.source.ownId)
        decide()
        if !settled, best == nil, pending < parallel { launch() }
    }

    /// Settles on the best version once no earlier one is still starting.
    private func decide() {
        guard !settled, let best else { return }
        if !attempts.contains(where: { !$0.done && $0.index < best.index }) { finish(best.won) }
    }

    private func finish(_ won: Won?) {
        guard !settled else { return }
        settled = true
        timers.forEach { $0.cancel() }
        timers = []
        for attempt in attempts {
            if !attempt.done { attempt.task?.cancel() }
            if let stream = attempt.stream, stream.id != won?.stream?.id { EngineStreams.shared.close(stream.id) }
        }
        if let won, won.source.ownId != candidates.first?.ownId,
           let index = candidates.firstIndex(where: { $0.ownId == won.source.ownId }) {
            AppLog.info("start", "playing version \(index + 1) instead")
        }
        continuation?.resume(returning: won)
        continuation = nil
    }

    /// A version ready to play: a torrent or usenet release once the engine can read its file, or
    /// a link once it serves the version's file.
    private static func ready(_ source: MediaSource, itemId: String, client: JellyfinClient) async throws -> (id: String, url: URL)? {
        if EngineHost.available, source.aiostreams?.usenet != nil || source.aiostreams?.torrent != nil {
            return try await EngineStreams.shared.open(source, itemId: itemId, client: client)
        }
        guard let url = client.streamURL(itemId: itemId, source: source) else {
            throw EngineStreams.Failure(errorDescription: L("This version has no address to play."))
        }
        try await probe(url, headers: source.requiredHttpHeaders ?? [:], size: source.size)
        return nil
    }

    /// Asks a link for its first byte, which has an addon find the file (and can add it to the
    /// debrid service), and checks it answers with the file rather than an error clip.
    private static func probe(_ url: URL, headers: [String: String], size: Int64?) async throws {
        var request = URLRequest(url: url, timeoutInterval: 60)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse else { return }
        guard http.statusCode < 400 else {
            throw EngineStreams.Failure(errorDescription: "the link answered \(http.statusCode)")
        }
        // The file's length: after the slash of a ranged answer, else the whole answer's.
        let range = http.value(forHTTPHeaderField: "Content-Range")
        let served = range.flatMap { $0.split(separator: "/").last.flatMap { Int64($0) } }
            ?? (http.statusCode == 200 && http.expectedContentLength > 0 ? http.expectedContentLength : nil)
        // An addon's error clip is a few MB beside the file it stands in for.
        if let served, let size, size > 0, served < size / 4 {
            throw EngineStreams.Failure(errorDescription: "the link served something other than the file")
        }
    }
}
