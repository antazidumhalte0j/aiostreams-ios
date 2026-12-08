import Foundation

/// The part of the web app's Custom CSS (Settings > Theme) that the TV's own cards can follow:
/// rules that hide a poster card's text, chosen by the card's attributes, such as
///
///     [data-ui="poster-card"][data-type="BoxSet"][data-shape="landscape"] [data-ui="poster-card-text"] {
///       display: none;
///     }
///
/// The TV draws its cards natively, so nothing else in the CSS applies; a rule that names anything
/// else is left alone.
struct CardCSS: Equatable {
    /// What a card is, by the attributes the web app's PosterCard carries (components/media/cards.tsx).
    struct Card {
        var type: String?
        var shape: Item.CardShape
        var watched: Bool
        var favourite: Bool
        var inProgress: Bool

        /// Its value for a `data-` attribute, or nil where the web app leaves the attribute off.
        func value(_ name: String) -> String? {
            switch name {
            case "data-ui": return "poster-card"
            case "data-type": return type
            case "data-shape":
                switch shape {
                case .poster: return "poster"
                case .landscape: return "landscape"
                case .square: return "square"
                }
            case "data-watched": return watched ? "true" : nil
            case "data-favourite": return favourite ? "true" : nil
            case "data-in-progress": return inProgress ? "true" : nil
            default: return nil
            }
        }
    }

    /// What a rule hides: the title and subtitle together, or one of them.
    enum Part: String { case text = "poster-card-text", title = "poster-card-title", subtitle = "poster-card-subtitle" }

    private struct Condition: Equatable {
        var name: String
        /// Nil asks only that the attribute is there.
        var value: String?
    }

    private struct Rule: Equatable {
        var card: [Condition]
        var part: Part
    }

    private var rules: [Rule] = []

    /// Whether a rule hides this part of the card.
    func hides(_ part: Part, of card: Card) -> Bool {
        rules.contains { rule in
            (rule.part == part || rule.part == .text)
                && rule.card.allSatisfy { condition in
                    guard let value = card.value(condition.name) else { return false }
                    return condition.value.map { $0 == value } ?? true
                }
        }
    }

    // MARK: - Reading the CSS

    @MainActor private static var cache: (css: String, parsed: CardCSS)?

    /// The rules in the user's Custom CSS, read once for each text it holds.
    @MainActor static func of(_ css: String) -> CardCSS {
        if let cache, cache.css == css { return cache.parsed }
        let parsed = CardCSS(css: css)
        cache = (css, parsed)
        return parsed
    }

    private init(css: String) {
        guard !css.isEmpty else { return }
        let plain = css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        // Top-level rules only: one inside @media or @supports is about the web page's size or engine.
        var depth = 0
        var selector = ""
        var body = ""
        for character in plain {
            switch character {
            case "{":
                depth += 1
                if depth > 1 { body.append(character) }
            case "}":
                depth -= 1
                if depth == 0 {
                    if !selector.trimmingCharacters(in: .whitespaces).hasPrefix("@") {
                        rules += Self.rules(selector: selector, body: body)
                    }
                    selector = ""
                    body = ""
                } else if depth > 0 {
                    body.append(character)
                } else {
                    depth = 0
                }
            default:
                if depth == 0 { selector.append(character) } else { body.append(character) }
            }
        }
    }

    private static func rules(selector: String, body: String) -> [Rule] {
        // Only a rule that hides; `display:none` with or without `!important`.
        let declarations = body.lowercased().replacingOccurrences(of: " ", with: "")
        guard !body.contains("{"),
              declarations.range(of: #"(^|;|\n)\s*display:none(!important)?\s*(;|$)"#, options: .regularExpression) != nil
        else { return [] }
        return selector.split(separator: ",").compactMap { rule(String($0)) }
    }

    /// One selector: the card, by its attributes, then the part of it hidden.
    private static func rule(_ selector: String) -> Rule? {
        let compounds = selector.replacingOccurrences(of: ">", with: " ")
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard compounds.count == 2,
              let card = conditions(compounds[0]), card.contains(Condition(name: "data-ui", value: "poster-card")),
              let target = conditions(compounds[1]), target.count == 1, target[0].name == "data-ui",
              let part = target[0].value.flatMap(Part.init(rawValue:))
        else { return nil }
        return Rule(card: card, part: part)
    }

    /// A compound made only of attribute selectors, `[name]` or `[name="value"]`; nil for anything else.
    private static func conditions(_ compound: String) -> [Condition]? {
        let pattern = #"\[\s*([a-zA-Z-]+)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\]\s]+)))?\s*\]"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let text = compound as NSString
        var found: [Condition] = []
        var covered = 0
        for match in expression.matches(in: compound, range: NSRange(location: 0, length: text.length)) {
            guard match.range.location == covered else { return nil }
            covered = match.range.location + match.range.length
            let value = [2, 3, 4].lazy.compactMap { index -> String? in
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : text.substring(with: range)
            }.first
            found.append(Condition(name: text.substring(with: match.range(at: 1)).lowercased(), value: value))
        }
        return covered == text.length && !found.isEmpty ? found : nil
    }
}
