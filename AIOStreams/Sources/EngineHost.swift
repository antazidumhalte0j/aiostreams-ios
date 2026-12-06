import Foundation
#if canImport(AIOStreamsEngine)
import AIOStreamsEngine
#endif

/// AIOStreams' torrent and usenet engine (native/engine), run inside the app as upstream's
/// Android and desktop apps run it: the page's stream messages go to it as JSON, and it answers
/// with loopback addresses for the player, which plays them like any other stream.
@MainActor
final class EngineHost {
    static let shared = EngineHost()

    /// Whether this build has the engine, which the page is told as `torrents` and `usenet`.
    nonisolated static var available: Bool {
        #if canImport(AIOStreamsEngine)
        true
        #else
        false
        #endif
    }

    /// The page messages the engine answers (the engine repo's README, "Inside the AIOStreams apps").
    nonisolated static func handles(_ type: String) -> Bool {
        type.hasPrefix("stream-") || type.hasPrefix("engine-") || type == "torrent-scrape"
    }

    /// Where its answers go: the page, through the bridge, as JSON text.
    var send: (String) -> Void = { _ in }

    private var started = false

    nonisolated static var version: String? {
        #if canImport(AIOStreamsEngine)
        guard let text = aio_engine_version() else { return nil }
        defer { aio_engine_free(text) }
        return String(cString: text)
        #else
        return nil
        #endif
    }

    /// A page message, as the page sent it.
    func receive(_ json: String) {
        #if canImport(AIOStreamsEngine)
        guard start() else { return }
        if !aio_engine_send(json) {
            AppLog.warn("engine", "a message it doesn't take: \(json.prefix(80))")
        }
        #endif
    }

    #if canImport(AIOStreamsEngine)
    /// Starts it on the page's first message for it; its engines start with their first stream.
    private func start() -> Bool {
        if started { return true }
        // Its state (what torrents it has seen, how they played) and its disk cache, which the
        // system may clear when space runs low.
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Engine", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let context = Unmanaged.passUnretained(self).toOpaque()
        started = dir.path.withCString { path in
            aio_engine_start(path, "phone", { context, json in
                guard let context, let json else { return }
                let text = String(cString: json)
                let host = Unmanaged<EngineHost>.fromOpaque(context).takeUnretainedValue()
                DispatchQueue.main.async { MainActor.assumeIsolated { host.send(text) } }
            }, context)
        }
        if started {
            AppLog.info("engine", "started \(Self.version ?? "?") in \(dir.lastPathComponent)")
        } else {
            AppLog.warn("engine", "couldn't start")
        }
        return started
    }
    #endif
}
