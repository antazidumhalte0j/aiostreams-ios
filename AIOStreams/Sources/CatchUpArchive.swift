import Foundation

/// An Xtream catch-up archive's address, which names where it starts and how long it runs, in
/// either of the two shapes Xtream panels serve:
///
/// - `…/timeshift/{user}/{pass}/{minutes}/{YYYY-MM-DD:HH-MM}/{id}.ts`
/// - `…/timeshift.php?username=…&password=…&stream={id}&start={YYYY-MM-DD:HH-MM}&duration={minutes}`
///
/// Such an origin can only be read straight through (AE#958), so a place past what the session
/// holds is reached by asking for the archive again from a later minute, the way IPTV players
/// seek in catch-up.
struct CatchUpArchive {
    private enum Shape {
        /// Up to and including `/timeshift/{user}/{pass}/`, and from the `/` after the start.
        case path(head: String, tail: String)
        /// The address, its start and duration queried by name.
        case query(URLComponents, start: String, duration: String)
    }

    private let shape: Shape
    /// The start the address names, in the provider's own clock (kept as UTC, only ever shifted).
    private let start: Date
    /// The programme's whole length, in seconds.
    let length: Double

    private static let pattern = try! NSRegularExpression(
        pattern: #"^(.*/timeshift/[^/]+/[^/]+/)(\d+)/(\d{4}-\d{2}-\d{2}:\d{2}-\d{2})(/.+)$"#
    )

    private static let format: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd:HH-mm"
        return format
    }()

    init?(_ address: String, length: Double?) {
        guard let length, length > 60 else { return nil }
        self.length = length
        let whole = NSRange(address.startIndex..., in: address)
        if let match = Self.pattern.firstMatch(in: address, range: whole), match.numberOfRanges == 5,
           let head = Range(match.range(at: 1), in: address),
           let start = Range(match.range(at: 3), in: address),
           let tail = Range(match.range(at: 4), in: address),
           let date = Self.format.date(from: String(address[start])) {
            shape = .path(head: String(address[head]), tail: String(address[tail]))
            self.start = date
            return
        }
        // The query shape: a start and a duration named in the query, whatever the script is called.
        guard let components = URLComponents(string: address), let items = components.percentEncodedQueryItems,
              components.path.lowercased().contains("timeshift") else { return nil }
        let startKey = ["start", "utc_start", "starttime"].first { key in items.contains { $0.name.lowercased() == key } }
        let durationKey = ["duration", "minutes"].first { key in items.contains { $0.name.lowercased() == key } }
        guard let startKey, let durationKey,
              let value = items.first(where: { $0.name.lowercased() == startKey })?.value?.removingPercentEncoding,
              let date = Self.format.date(from: value) else { return nil }
        shape = .query(components, start: startKey, duration: durationKey)
        self.start = date
    }

    /// The whole minute at or before `seconds` into the programme that a reopen can start from,
    /// leaving at least a minute to play.
    func offset(for seconds: Double) -> Double {
        let minute = (max(seconds, 0) / 60).rounded(.down) * 60
        return min(minute, max(((length - 60) / 60).rounded(.down) * 60, 0))
    }

    /// The archive from `offset` seconds into the programme to its end.
    func address(from offset: Double) -> String {
        let begin = Self.format.string(from: start.addingTimeInterval(offset))
        let minutes = String(max(Int(((length - offset) / 60).rounded(.up)), 1))
        switch shape {
        case .path(let head, let tail):
            return head + minutes + "/" + begin + tail
        case .query(var components, let startKey, let durationKey):
            // Only the start and the duration change: the rest stays as the provider wrote it,
            // encoded as it was, since decoding and encoding a password can change it (a `+`).
            components.percentEncodedQueryItems = components.percentEncodedQueryItems?.map { item in
                switch item.name.lowercased() {
                case startKey: return URLQueryItem(name: item.name, value: begin)
                case durationKey: return URLQueryItem(name: item.name, value: minutes)
                default: return item
                }
            }
            return components.string ?? ""
        }
    }

    /// What a catch-up address looks like, for the log: its shape, never its credentials.
    static func describe(_ address: String) -> String {
        guard let components = URLComponents(string: address) else { return "unreadable" }
        // Only words that say what kind of address it is; anything else (an account, a token, an
        // id) is starred out.
        let known: Set<String> = ["timeshift", "timeshift.php", "streaming", "live", "movie", "series", "api", "v1",
                                  "proxy", "stream", "hls", "play", "catchup", "archive", "videos"]
        let path = components.path.split(separator: "/").map { part in
            known.contains(part.lowercased()) ? String(part) : "*"
        }
        let names = (components.queryItems ?? []).map(\.name).joined(separator: ",")
        return "\(components.host ?? "?") /\(path.joined(separator: "/")) query[\(names)]"
    }
}
