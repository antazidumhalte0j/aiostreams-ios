import Foundation

// The web app's Custom CSS, read the way a browser reads it as far as the TV's native views go
// (packages/docs/content/docs/reference/web-app-css.mdx). Views carry the web app's `data-ui`
// names and attributes; a selector is matched against the chain of them from the page's root, and
// the cascade picks each property's value by `!important`, specificity and order, as CSS does.
// What the views can show of a value is up to them: hiding, colours, opacity, corners and filters.
//
// Foundation only, so tools/css-tests can run it anywhere Swift does.

/// One element as CSS sees it: its `data-ui` name, its other attributes, and its state.
struct StyleNode: Hashable {
    var tag: String?
    var attributes: [String: String] = [:]
    var classes: Set<String> = []
    /// Keyboard focus, which `:hover`, `:focus` and `:focus-visible` follow on a TV.
    var focused = false
    /// Its place among its siblings from 1, and how many there are, for `:nth-child` and the like.
    var index: Int?
    var count: Int?
    /// What's inside it, as each chain of elements from a child down, for `:has()`, `:focus-within`
    /// and its children's `+` and `~`; nil where the views don't say.
    var subtree: StyleSubtree?

    init(ui: String, _ attributes: [String: String?] = [:], focused: Bool = false, index: Int? = nil, count: Int? = nil) {
        var all = attributes.compactMapValues { $0 }
        all["data-ui"] = ui
        self.attributes = all
        self.focused = focused
        self.index = index
        self.count = count
    }

    init(tag: String, attributes: [String: String] = [:], classes: Set<String> = []) {
        self.tag = tag
        self.attributes = attributes
        self.classes = classes
    }

    var ui: String? { attributes["data-ui"] }

    /// Itself without what's inside it, as its parent lists it.
    var bare: StyleNode {
        var node = self
        node.subtree = nil
        return node
    }
}

/// The elements inside one, each chain from a child down, in the order the views draw them.
struct StyleSubtree: Hashable {
    let chains: [[StyleNode]]
    private let digest: Int

    init(_ chains: [[StyleNode]]) {
        self.chains = chains
        digest = chains.hashValue
    }

    /// The direct children, in order.
    var children: [StyleNode] { chains.compactMap { $0.count == 1 ? $0[0] : nil } }

    static func == (a: StyleSubtree, b: StyleSubtree) -> Bool { a.digest == b.digest && a.chains == b.chains }
    func hash(into hasher: inout Hasher) { hasher.combine(digest) }
}

/// An sRGB colour with alpha, each 0...1.
struct StyleColor: Equatable {
    var red: Double, green: Double, blue: Double, alpha: Double = 1
}

/// The values the cascade settled on for one element, `var()` already filled in.
struct ComputedStyle: Equatable {
    var values: [String: String] = [:]

    subscript(_ property: String) -> String? { values[property] }

    var hidden: Bool { values["display"]?.lowercased() == "none" }
    var invisible: Bool { ["hidden", "collapse"].contains(values["visibility"]?.lowercased() ?? "") }
    var opacity: Double? { values["opacity"].flatMap(CSSValue.number) }
    var color: StyleColor? { values["color"].flatMap(CSSValue.color) }
    var background: StyleColor? { backgroundColor }
    /// Corner rounding in CSS pixels: the first radius given.
    var radius: Double? {
        guard let value = values["border-radius"] else { return nil }
        return CSSValue.length(String(value.split(whereSeparator: { $0 == " " || $0 == "/" }).first ?? ""))
    }
    /// `filter`'s functions, by name, each with its amount (blur in CSS pixels).
    var filters: [(name: String, amount: Double)] {
        guard let value = values["filter"], value.lowercased() != "none" else { return [] }
        return CSSValue.functions(value).compactMap { item -> (name: String, amount: Double)? in
            let name = item.0
            let arg = item.1.trimmingCharacters(in: .whitespaces)
            switch name {
            case "blur": return (name, CSSValue.length(arg) ?? 0)
            case "grayscale", "brightness", "saturate", "contrast", "opacity", "invert", "sepia":
                return (name, arg.isEmpty ? 1 : CSSValue.number(arg) ?? 1)
            case "hue-rotate": return (name, CSSValue.angle(arg) ?? 0)
            default: return nil
            }
        }
    }
    /// `transform`'s scale: 1 for `none`, nil where none is set or it isn't a plain scale.
    var scale: Double? {
        guard let value = values["transform"]?.lowercased() else { return nil }
        if value == "none" { return 1 }
        for (name, args) in CSSValue.functions(value) where name == "scale" {
            return CSSValue.number(String(args.split(separator: ",").first ?? ""))
        }
        return nil
    }
    var textTransform: String? { values["text-transform"]?.lowercased() }

    // MARK: Boxes

    /// `box-shadow`'s shadows, the first on top.
    var shadows: [CSSShadow] {
        guard let value = values["box-shadow"], value.lowercased() != "none" else { return [] }
        return StyleEngine.splitTopLevel(value, on: ",").compactMap { CSSShadow($0, current: color) }
    }

    /// The colour under the background's images: `background-color`, else the shorthand's.
    var backgroundColor: StyleColor? {
        if let value = values["background-color"] { return CSSValue.color(value) }
        guard let value = values["background"] else { return nil }
        if let whole = CSSValue.color(value) { return whole }
        let last = StyleEngine.splitTopLevel(value, on: ",").last ?? ""
        return CSSValue.words(last).lazy.compactMap(CSSValue.color).first
    }

    /// The background's gradients, the first on top; an empty list for `none`.
    var gradients: [CSSGradient] {
        let value = values["background-image"] ?? values["background"] ?? ""
        return StyleEngine.splitTopLevel(value, on: ",").compactMap { layer in
            CSSValue.functions(layer).lazy.compactMap { CSSGradient(name: $0.0, arguments: $0.1) }.first
        }
    }

    /// The border's width in CSS pixels, 0 for none; nil where nothing says.
    var borderWidth: Double? {
        if let style = values["border-style"]?.lowercased(), ["none", "hidden"].contains(style) { return 0 }
        if let value = values["border-width"] {
            return CSSValue.length(CSSValue.words(value).first ?? "") ?? Self.borderKeyword(value)
        }
        guard let value = values["border"] else { return nil }
        let words = CSSValue.words(value)
        if words.contains(where: { ["none", "hidden"].contains($0.lowercased()) }) { return 0 }
        if let width = words.lazy.compactMap({ CSSValue.length($0) ?? Self.borderKeyword($0) }).first { return width }
        // A style alone draws a medium border.
        return words.contains { ["solid", "dashed", "dotted", "double", "groove", "ridge", "inset", "outset"].contains($0.lowercased()) } ? 3 : nil
    }

    /// The border's colour: `border-color`, else the shorthand's, else the text's.
    var borderColor: StyleColor? {
        if let value = values["border-color"] { return CSSValue.color(CSSValue.words(value).first ?? value) }
        if let value = values["border"], let found = CSSValue.words(value).lazy.compactMap(CSSValue.color).first { return found }
        return nil
    }

    private static func borderKeyword(_ text: String) -> Double? {
        ["thin": 1, "medium": 3, "thick": 5][text.lowercased().trimmingCharacters(in: .whitespaces)]
    }

    /// Each corner's rounding, top left, top right, bottom right, bottom left; nil where none is set.
    var corners: [CSSRadius]? {
        var corners: [CSSRadius?] = [nil, nil, nil, nil]
        if let value = values["border-radius"] {
            let horizontal = value.split(separator: "/").first.map(String.init) ?? value
            let given = CSSValue.words(horizontal).map { CSSRadius($0) }
            switch given.count {
            case 1: corners = [given[0], given[0], given[0], given[0]]
            case 2: corners = [given[0], given[1], given[0], given[1]]
            case 3: corners = [given[0], given[1], given[2], given[1]]
            case 4...: corners = given.prefix(4).map { Optional($0) }
            default: break
            }
        }
        for (index, name) in ["top-left", "top-right", "bottom-right", "bottom-left"].enumerated() {
            if let value = values["border-\(name)-radius"] {
                corners[index] = CSSRadius(CSSValue.words(value).first ?? value)
            }
        }
        guard corners.contains(where: { $0 != nil }) else { return nil }
        return corners.map { $0 ?? CSSRadius(value: 0, percent: false) }
    }

    /// Padding in CSS pixels: top, right, bottom, left, 0 where it isn't set.
    var padding: [Double] { sides("padding", negative: false) }

    /// Margins in CSS pixels, top, right, bottom, left, which may be less than 0; `auto` as 0.
    var margin: [Double] { sides("margin", negative: true) }

    private func sides(_ property: String, negative: Bool) -> [Double] {
        var sides: [Double] = [0, 0, 0, 0]
        func one(_ word: String) -> Double {
            let length = CSSValue.length(word) ?? 0
            return negative ? length : max(length, 0)
        }
        func lengths(_ value: String) -> [Double] { CSSValue.words(value).map(one) }
        if let value = values[property] {
            let given = lengths(value)
            switch given.count {
            case 1: sides = [given[0], given[0], given[0], given[0]]
            case 2: sides = [given[0], given[1], given[0], given[1]]
            case 3: sides = [given[0], given[1], given[2], given[1]]
            case 4...: sides = Array(given.prefix(4))
            default: break
            }
        }
        for (name, indices) in [(property + "-block", [0, 2]), (property + "-inline", [3, 1])] {
            if let value = values[name] {
                let given = lengths(value)
                if let first = given.first {
                    sides[indices[0]] = first
                    sides[indices[1]] = given.count > 1 ? given[1] : first
                }
            }
        }
        for (index, name) in ["top", "right", "bottom", "left"].enumerated() {
            if let value = values["\(property)-\(name)"] { sides[index] = one(value) }
        }
        for (index, name) in [(0, "block-start"), (2, "block-end"), (3, "inline-start"), (1, "inline-end")] {
            if let value = values["\(property)-\(name)"] { sides[index] = one(value) }
        }
        return sides
    }

    /// A size in CSS pixels where it's given as a length.
    func size(_ property: String) -> Double? {
        values[property].flatMap(CSSValue.length).map { max($0, 0) }
    }

    // MARK: Text

    var fontSize: Double? { values["font-size"].flatMap(CSSValue.length) }

    /// `font-weight`, 100 to 900.
    var fontWeight: Int? {
        guard let value = values["font-weight"]?.lowercased().trimmingCharacters(in: .whitespaces) else { return nil }
        switch value {
        case "normal": return 400
        case "bold": return 700
        default: return Double(value).map { min(max(Int($0), 1), 1000) }
        }
    }

    var italic: Bool? {
        values["font-style"].map { style in ["italic", "oblique"].contains { style.lowercased().hasPrefix($0) } }
    }

    /// Letter spacing in CSS pixels, an `em` of the font's size.
    var letterSpacing: Double? {
        guard let value = values["letter-spacing"]?.lowercased().trimmingCharacters(in: .whitespaces) else { return nil }
        if value == "normal" { return 0 }
        if value.hasSuffix("em"), !value.hasSuffix("rem") {
            return Double(value.dropLast(2)).map { $0 * (fontSize ?? 16) }
        }
        return CSSValue.length(value)
    }

    /// The line's height: in CSS pixels, or as a multiple of the font's size.
    var lineHeight: (value: Double, multiple: Bool)? {
        guard let value = values["line-height"]?.lowercased().trimmingCharacters(in: .whitespaces) else { return nil }
        if value == "normal" { return (1.2, true) }
        if let multiple = Double(value) { return (multiple, true) }
        if value.hasSuffix("%") { return Double(value.dropLast()).map { (value: $0 / 100, multiple: true) } }
        if value.hasSuffix("em"), !value.hasSuffix("rem") { return Double(value.dropLast(2)).map { (value: $0, multiple: true) } }
        return CSSValue.length(value).map { (value: $0, multiple: false) }
    }

    /// Lines at most: 0 for no limit, nil where nothing says.
    var lineClamp: Int? {
        if let value = (values["-webkit-line-clamp"] ?? values["line-clamp"])?.lowercased().trimmingCharacters(in: .whitespaces) {
            return value == "none" ? 0 : Int(value).map { max($0, 0) }
        }
        if let wrap = (values["white-space"] ?? values["text-wrap"] ?? values["text-wrap-mode"])?.lowercased() {
            if wrap.contains("nowrap") || wrap == "pre" { return 1 }
        }
        return nil
    }

    /// `text-align`: "leading", "center" or "trailing".
    var textAlign: String? {
        switch values["text-align"]?.lowercased().trimmingCharacters(in: .whitespaces) {
        case "left", "start", "justify": return "leading"
        case "center": return "center"
        case "right", "end": return "trailing"
        default: return nil
        }
    }

    var underline: Bool? { decoration("underline") }
    var strikethrough: Bool? { decoration("line-through") }

    private func decoration(_ line: String) -> Bool? {
        guard let value = (values["text-decoration-line"] ?? values["text-decoration"])?.lowercased() else { return nil }
        return value.contains(line)
    }
}

/// One of `box-shadow`'s shadows, lengths in CSS pixels.
struct CSSShadow: Equatable {
    var x: Double, y: Double, blur: Double, spread: Double
    var color: StyleColor
    var inset: Bool

    init(x: Double, y: Double, blur: Double = 0, spread: Double = 0, color: StyleColor, inset: Bool = false) {
        self.x = x; self.y = y; self.blur = blur; self.spread = spread; self.color = color; self.inset = inset
    }

    init?(_ text: String, current: StyleColor?) {
        var lengths: [Double] = []
        var color: StyleColor?
        var inset = false
        for word in CSSValue.words(text) {
            if word.lowercased() == "inset" {
                inset = true
            } else if let length = CSSValue.length(word) {
                lengths.append(length)
            } else if let found = CSSValue.color(word) {
                color = found
            } else if word.lowercased() != "currentcolor" {
                return nil
            }
        }
        guard lengths.count >= 2 else { return nil }
        self.init(x: lengths[0], y: lengths[1], blur: lengths.count > 2 ? max(lengths[2], 0) : 0,
                  spread: lengths.count > 3 ? lengths[3] : 0,
                  color: color ?? current ?? StyleColor(red: 0, green: 0, blue: 0), inset: inset)
    }
}

/// A corner's rounding: CSS pixels, or a share of the box.
struct CSSRadius: Equatable {
    var value: Double
    var percent: Bool

    init(value: Double, percent: Bool) {
        self.value = value
        self.percent = percent
    }

    init(_ text: String) {
        let word = text.trimmingCharacters(in: .whitespaces)
        if word.hasSuffix("%") {
            self.init(value: max(Double(word.dropLast()) ?? 0, 0) / 100, percent: true)
        } else {
            self.init(value: max(CSSValue.length(word) ?? 0, 0), percent: false)
        }
    }
}

/// A `linear-gradient()` or `radial-gradient()`, in the box's unit square.
struct CSSGradient: Equatable {
    struct Stop: Equatable {
        var color: StyleColor
        var location: Double
    }

    enum Kind: Equatable {
        case linear(start: CSSPoint, end: CSSPoint)
        case radial(center: CSSPoint, radius: Double)
    }

    var kind: Kind
    var stops: [Stop]

    init(kind: Kind, stops: [Stop]) {
        self.kind = kind
        self.stops = stops
    }

    init?(name: String, arguments: String) {
        var parts = StyleEngine.splitTopLevel(arguments, on: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !parts.isEmpty else { return nil }
        switch name {
        case "linear-gradient", "repeating-linear-gradient", "-webkit-linear-gradient":
            var degrees = 180.0
            let first = parts[0].lowercased()
            if first.hasPrefix("to ") {
                let sides = Set(first.dropFirst(3).split(separator: " ").map(String.init))
                let x = sides.contains("left") ? -1.0 : sides.contains("right") ? 1 : 0
                let y = sides.contains("top") ? -1.0 : sides.contains("bottom") ? 1 : 0
                parts.removeFirst()
                kind = .linear(start: CSSPoint(x: (1 - x) / 2, y: (1 - y) / 2), end: CSSPoint(x: (1 + x) / 2, y: (1 + y) / 2))
            } else {
                if CSSValue.color(first) == nil, CSSValue.words(first).count == 1, let angle = CSSValue.angle(first.replacingOccurrences(of: "grad", with: "")).map({ first.hasSuffix("grad") ? $0 * 0.9 : $0 }) {
                    degrees = angle
                    parts.removeFirst()
                }
                let radians = degrees * .pi / 180
                let dx = sin(radians), dy = -cos(radians)
                // CSS stretches the line so its ends meet the far corners.
                let reach = (abs(dx) + abs(dy)) / 2
                kind = .linear(start: CSSPoint(x: 0.5 - dx * reach, y: 0.5 - dy * reach), end: CSSPoint(x: 0.5 + dx * reach, y: 0.5 + dy * reach))
            }
        case "radial-gradient", "repeating-radial-gradient", "-webkit-radial-gradient":
            var center = CSSPoint(x: 0.5, y: 0.5)
            let first = parts[0].lowercased()
            let shapeWords = ["circle", "ellipse", "closest-side", "closest-corner", "farthest-side", "farthest-corner"]
            if CSSValue.color(CSSValue.words(first).first ?? "") == nil,
               first.contains("at ") || shapeWords.contains(where: { first.contains($0) }) {
                if let at = first.range(of: "at ") {
                    let words = first[at.upperBound...].split(separator: " ").map(String.init)
                    center = Self.position(words)
                }
                parts.removeFirst()
            }
            // The farthest corner, as an ellipse of the box's shape reaches it.
            let reach = max(max(center.x, 1 - center.x), max(center.y, 1 - center.y)) * 2.0.squareRoot()
            kind = .radial(center: center, radius: reach)
        default:
            return nil
        }
        stops = Self.stops(parts)
        guard stops.count >= 1 else { return nil }
    }

    private static func position(_ words: [String]) -> CSSPoint {
        var point = CSSPoint(x: 0.5, y: 0.5)
        var numbers: [Double] = []
        for word in words {
            switch word {
            case "left": point.x = 0
            case "right": point.x = 1
            case "top": point.y = 0
            case "bottom": point.y = 1
            case "center": break
            default: if let share = CSSValue.number(word), word.hasSuffix("%") { numbers.append(share) }
            }
        }
        if numbers.count > 0 { point.x = numbers[0] }
        if numbers.count > 1 { point.y = numbers[1] }
        return point
    }

    /// Colour stops with their places, the missing ones spread evenly between those given.
    private static func stops(_ parts: [String]) -> [Stop] {
        var found: [(StyleColor, Double?)] = []
        for part in parts {
            let words = CSSValue.words(part)
            guard let color = words.lazy.compactMap(CSSValue.color).first else { continue }
            let places = words.filter { $0.hasSuffix("%") }.compactMap(CSSValue.number)
            if places.isEmpty {
                found.append((color, nil))
            } else {
                for place in places.prefix(2) { found.append((color, place)) }
            }
        }
        guard !found.isEmpty else { return [] }
        if found[0].1 == nil { found[0].1 = 0 }
        if found[found.count - 1].1 == nil { found[found.count - 1].1 = 1 }
        var result: [Stop] = []
        var index = 0
        while index < found.count {
            if let place = found[index].1 {
                result.append(Stop(color: found[index].0, location: max(place, result.last?.location ?? 0)))
                index += 1
                continue
            }
            // A run of stops without places, between the last placed and the next.
            let start = result.last?.location ?? 0
            var end = index
            while found[end].1 == nil { end += 1 }
            let stop = found[end].1 ?? 1
            let gaps = Double(end - index + 1)
            for (offset, item) in found[index..<end].enumerated() {
                result.append(Stop(color: item.0, location: start + (stop - start) * Double(offset + 1) / gaps))
            }
            index = end
        }
        return result
    }
}

/// A point in a box's unit square, 0...1 from the top left.
struct CSSPoint: Equatable {
    var x: Double, y: Double

    init(x: Double, y: Double) {
        // Rounded, so `90deg` lands where `to right` does.
        self.x = (x * 1e9).rounded() / 1e9
        self.y = (y * 1e9).rounded() / 1e9
    }
}

/// A whole stylesheet: the server's CSS, the CSS items and the user's own, in that order.
final class StyleEngine {
    static let empty = StyleEngine(css: "")

    /// The CSS viewport: the web app lays a TV out at 1280 × 720.
    static let viewport = (width: 1280.0, height: 720.0)

    private struct Declaration {
        var name: String
        var value: String
        var important: Bool
    }

    private struct Rule {
        var selectors: [(selector: CSSSelector, specificity: Int)]
        var declarations: [Declaration]
        var order: Int
    }

    private var rules: [Rule] = []
    /// Rules by the `data-ui` their selectors' subjects name, and those that name none.
    private var byUI: [String: [Int]] = [:]
    private var anyUI: [Int] = []
    private var cache: [[StyleNode]: ComputedStyle] = [:]
    private var root: StyleNode
    /// The custom properties on the root, which `var()` reads.
    private(set) var variables: [String: String] = [:]

    var isEmpty: Bool { rules.isEmpty }
    /// Whether a rule asks about what's inside an element or beside it, which the views then report.
    private(set) var needsTree = false

    init(css: String, root: StyleNode = StyleNode(tag: "html")) {
        self.root = root
        var order = 0
        for (selector, body) in Self.blocks(Self.stripComments(css)) {
            Self.collect(selector: selector, body: body, into: &rules, order: &order)
        }
        for (index, rule) in rules.enumerated() {
            let subjects = Set(rule.selectors.map { $0.selector.subjectUI })
            if subjects.contains(nil) {
                anyUI.append(index)
            } else {
                for case let ui? in subjects { byUI[ui, default: []].append(index) }
            }
        }
        needsTree = rules.contains { $0.selectors.contains { $0.selector.needsTree } }
        variables = resolvedVariables()
    }

    /// The root element the stylesheet sees, with its attributes (`data-tv`, `data-nav` and so on).
    func setRoot(_ node: StyleNode) {
        guard node != root else { return }
        root = node
        cache = [:]
        variables = resolvedVariables()
    }

    /// A custom property's value on the root, `var()` filled in.
    func variable(_ name: String) -> String? { variables[name] }

    /// The style of the last element of `path`, the elements before it its ancestors from the
    /// root's child down, or from a root of its own (`html.playing`).
    func style(_ path: [StyleNode]) -> ComputedStyle {
        guard !rules.isEmpty, let subject = path.last else { return ComputedStyle() }
        let full = path.first?.tag == "html" ? path : [root] + path
        if let cached = cache[full] { return cached }
        if cache.count > 4000 { cache = [:] }
        var candidates = anyUI
        if let ui = subject.ui, let named = byUI[ui] { candidates += named }
        var winners: [String: (key: (Bool, Int, Int, Int), value: String)] = [:]
        for index in candidates {
            let rule = rules[index]
            guard let specificity = rule.selectors.filter({ $0.selector.matches(full[...]) }).map({ $0.specificity }).max() else { continue }
            for (position, declaration) in rule.declarations.enumerated() {
                let key = (declaration.important, specificity, rule.order, position)
                if let current = winners[declaration.name], !Self.beats(key, current.key) { continue }
                winners[declaration.name] = (key, declaration.value)
            }
        }
        var style = ComputedStyle()
        for (name, winner) in winners where !name.hasPrefix("--") {
            style.values[name] = substitute(winner.value, local: winners.mapValues { $0.value })
        }
        cache[full] = style
        return style
    }

    private static func beats(_ a: (Bool, Int, Int, Int), _ b: (Bool, Int, Int, Int)) -> Bool {
        if a.0 != b.0 { return a.0 }
        if a.1 != b.1 { return a.1 > b.1 }
        if a.2 != b.2 { return a.2 > b.2 }
        return a.3 >= b.3
    }

    private func resolvedVariables() -> [String: String] {
        guard !rules.isEmpty else { return [:] }
        var raw: [String: (key: (Bool, Int, Int, Int), value: String)] = [:]
        for rule in rules {
            guard let specificity = rule.selectors.filter({ $0.selector.matches([root][...]) }).map({ $0.specificity }).max() else { continue }
            for (position, declaration) in rule.declarations.enumerated() where declaration.name.hasPrefix("--") {
                let key = (declaration.important, specificity, rule.order, position)
                if let current = raw[declaration.name], !Self.beats(key, current.key) { continue }
                raw[declaration.name] = (key, declaration.value)
            }
        }
        let values = raw.mapValues { $0.value }
        var resolved: [String: String] = [:]
        for (name, value) in values { resolved[name] = Self.substitute(value, values, depth: 0) }
        return resolved
    }

    private func substitute(_ value: String, local: [String: String]) -> String {
        guard value.contains("var(") else { return value }
        // An element's own custom properties first, then the root's.
        var scope = variables
        for (name, value) in local where name.hasPrefix("--") { scope[name] = value }
        return Self.substitute(value, scope, depth: 0)
    }

    /// Fills each `var(--name, fallback)` in, its fallback where the name has no value.
    static func substitute(_ value: String, _ scope: [String: String], depth: Int) -> String {
        guard depth < 16, let start = value.range(of: "var(") else { return value }
        let chars = Array(value)
        let open = value.distance(from: value.startIndex, to: start.upperBound) - 1
        guard let close = matchingParen(chars, open) else { return value }
        let inside = String(chars[(open + 1)..<close])
        let parts = splitTopLevel(inside, on: ",", limit: 2)
        let name = parts[0].trimmingCharacters(in: .whitespaces)
        let fallback = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        let found = scope[name].map { substitute($0, scope, depth: depth + 1) } ?? substitute(fallback, scope, depth: depth + 1)
        let before = String(chars[..<(open - 3)])
        let after = String(chars[(close + 1)...])
        return substitute(before + found + after, scope, depth: depth + 1)
    }

    // MARK: - Reading

    static func stripComments(_ css: String) -> String {
        css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
    }

    /// The top-level blocks of `css`: each prelude with its body, braces balanced and strings kept whole.
    static func blocks(_ css: String) -> [(String, String)] {
        var found: [(String, String)] = []
        let chars = Array(css)
        var index = 0
        var prelude = ""
        while index < chars.count {
            let character = chars[index]
            if character == "\"" || character == "'" {
                let end = stringEnd(chars, index)
                prelude += String(chars[index...min(end, chars.count - 1)])
                index = end + 1
                continue
            }
            if character == ";" && prelude.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("@") {
                // A statement such as @import or @charset.
                prelude = ""
                index += 1
                continue
            }
            if character == "{" {
                guard let close = matchingBrace(chars, index) else { break }
                found.append((prelude.trimmingCharacters(in: .whitespacesAndNewlines), String(chars[(index + 1)..<close])))
                prelude = ""
                index = close + 1
                continue
            }
            if character == "}" {
                prelude = ""
                index += 1
                continue
            }
            prelude.append(character)
            index += 1
        }
        return found
    }

    private static func collect(selector prelude: String, body: String, parent: String? = nil, into rules: inout [Rule], order: inout Int) {
        if prelude.hasPrefix("@") {
            let lower = prelude.lowercased()
            if lower.hasPrefix("@media") {
                guard MediaQuery.matches(String(prelude.dropFirst(6))) else { return }
            } else if lower.hasPrefix("@supports") || lower.hasPrefix("@layer") || lower.hasPrefix("@container") || lower.hasPrefix("@scope") {
                // Kept: what a browser supports, its layers in order, and containers as the page.
            } else {
                return // @font-face, @keyframes, @page and the like hold no rules for elements.
            }
            if let parent {
                // A group rule inside a style rule: its bare declarations belong to the parent.
                appendRule(parent, body: body, into: &rules, order: &order)
            }
            for (inner, innerBody) in blocks(body) {
                collect(selector: nestedPrelude(inner), body: innerBody, parent: parent, into: &rules, order: &order)
            }
            return
        }
        let resolved = parent.map { nest(prelude, in: $0) } ?? prelude
        appendRule(resolved, body: body, into: &rules, order: &order)
        // CSS nesting: each nested rule is read with its selector put inside this one's.
        for (inner, innerBody) in blocks(body) {
            collect(selector: nestedPrelude(inner), body: innerBody, parent: resolved, into: &rules, order: &order)
        }
    }

    /// The rule for `selector` with the declarations of `body`, nested rules left out.
    private static func appendRule(_ selector: String, body: String, into rules: inout [Rule], order: inout Int) {
        let selectors = splitTopLevel(selector, on: ",").compactMap { text -> (selector: CSSSelector, specificity: Int)? in
            guard let selector = CSSSelector.parse(text) else { return nil }
            return (selector: selector, specificity: selector.specificity)
        }
        guard !selectors.isEmpty else { return }
        var plain = body
        for (_, nested) in blocks(body).reversed() { plain = plain.replacingOccurrences(of: "{" + nested + "}", with: ";") }
        let declarations = splitTopLevel(plain, on: ";").compactMap(declaration)
        guard !declarations.isEmpty else { return }
        rules.append(Rule(selectors: selectors, declarations: declarations, order: order))
        order += 1
    }

    /// A nested block's prelude: what follows the declarations before it.
    private static func nestedPrelude(_ text: String) -> String {
        (splitTopLevel(text, on: ";").last ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A nested selector list resolved against its parent's, as CSS nesting does: `&` stands for
    /// the parent (`:is()` of it), and a selector without one is a descendant of it.
    static func nest(_ selector: String, in parent: String) -> String {
        let wrapped = ":is(\(parent))"
        return splitTopLevel(selector, on: ",").map { part in
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.contains("&") ? text.replacingOccurrences(of: "&", with: wrapped) : wrapped + " " + text
        }.joined(separator: ",")
    }

    private static func declaration(_ text: String) -> Declaration? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let name = text[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
        var value = text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.range(of: #"^(--[\w-]+|-?[a-zA-Z][\w-]*)$"#, options: .regularExpression) != nil else { return nil }
        var important = false
        if let bang = value.range(of: #"!\s*important\s*$"#, options: [.regularExpression, .caseInsensitive]) {
            important = true
            value = value[..<bang.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        return Declaration(name: name.hasPrefix("--") ? name : name.lowercased(), value: value, important: important)
    }

    // MARK: - Text helpers

    static func stringEnd(_ chars: [Character], _ start: Int) -> Int {
        let quote = chars[start]
        var index = start + 1
        while index < chars.count {
            if chars[index] == "\\" { index += 2; continue }
            if chars[index] == quote { return index }
            index += 1
        }
        return chars.count - 1
    }

    static func matchingBrace(_ chars: [Character], _ open: Int) -> Int? { matching(chars, open, "{", "}") }
    static func matchingParen(_ chars: [Character], _ open: Int) -> Int? { matching(chars, open, "(", ")") }

    private static func matching(_ chars: [Character], _ open: Int, _ left: Character, _ right: Character) -> Int? {
        var depth = 0
        var index = open
        while index < chars.count {
            let character = chars[index]
            if character == "\"" || character == "'" { index = stringEnd(chars, index) + 1; continue }
            if character == left { depth += 1 }
            if character == right {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        return nil
    }

    /// Splits on `separator` outside brackets and strings.
    static func splitTopLevel(_ text: String, on separator: Character, limit: Int = .max) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let character = chars[index]
            if character == "\"" || character == "'" {
                let end = stringEnd(chars, index)
                current += String(chars[index...min(end, chars.count - 1)])
                index = end + 1
                continue
            }
            if "([{".contains(character) { depth += 1 }
            if ")]}".contains(character) { depth = max(depth - 1, 0) }
            if character == separator, depth == 0, parts.count < limit - 1 {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
            index += 1
        }
        parts.append(current)
        return parts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parts.count == 1 }
    }
}

// MARK: - Selectors

/// A complex selector: compounds joined by combinators, matched from its subject leftwards.
struct CSSSelector {
    enum Simple {
        case universal
        case type(String)
        case cls(String)
        case attribute(name: String, op: String?, value: String, insensitive: Bool)
        case focus
        case root
        case nth(a: Int, b: Int, fromEnd: Bool)
        case isAny([CSSSelector], counts: Bool)
        case not([CSSSelector])
        /// `:has()`: relative selectors, each starting from `:scope`.
        case has([CSSSelector])
        /// The element `:has()` starts from, the first of the path it's given; `:root` elsewhere.
        case scope
        case focusWithin
        /// What the TV can't know, such as `:has()` or a link's state.
        case never
    }

    struct Compound {
        var simples: [Simple] = []
    }

    /// Compounds from left to right, each joined to the next by `combinators[i]`: " ", ">", "+" or "~".
    var compounds: [Compound]
    var combinators: [Character]

    /// The `data-ui` the subject must have, where it names one.
    var subjectUI: String? {
        for simple in compounds.last?.simples ?? [] {
            if case let .attribute(name, op, value, insensitive) = simple, name == "data-ui", op == "=", !insensitive {
                return value
            }
        }
        return nil
    }

    var specificity: Int {
        compounds.reduce(0) { $0 + $1.simples.reduce(0) { $0 + Self.weight($1) } }
    }

    private static func weight(_ simple: Simple) -> Int {
        switch simple {
        case .universal: return 0
        case .type: return 1
        case .cls, .attribute, .focus, .focusWithin, .root, .scope, .nth, .never: return 1000
        case let .isAny(list, counts): return counts ? list.map(\.specificity).max() ?? 0 : 0
        case let .not(list): return list.map(\.specificity).max() ?? 0
        // Less the `:scope` each relative selector starts from.
        case let .has(list): return (list.map(\.specificity).max() ?? 1000) - 1000
        }
    }

    /// Whether it needs to know what's inside an element or beside it.
    var needsTree: Bool {
        combinators.contains { $0 == "+" || $0 == "~" } || compounds.contains { compound in
            compound.simples.contains { simple in
                switch simple {
                case .has, .focusWithin: return true
                case let .isAny(list, _), let .not(list): return list.contains { $0.needsTree }
                default: return false
                }
            }
        }
    }

    /// Whether the selector matches the last element of `path`, whose ancestors come before it.
    func matches(_ path: ArraySlice<StyleNode>) -> Bool {
        match(compoundIndex: compounds.count - 1, path: path)
    }

    private func match(compoundIndex: Int, path: ArraySlice<StyleNode>) -> Bool {
        guard let node = path.last, Self.matches(compounds[compoundIndex], node, path) else { return false }
        if compoundIndex == 0 { return true }
        var ancestors = path.dropLast()
        switch combinators[compoundIndex - 1] {
        case ">":
            return !ancestors.isEmpty && match(compoundIndex: compoundIndex - 1, path: ancestors)
        case "+", "~":
            // Its siblings are its parent's children before it, as the parent's views report them.
            guard let parent = ancestors.last, let siblings = parent.subtree?.children else { return false }
            var me = node.bare
            me.focused = false
            guard let place = siblings.firstIndex(where: { var s = $0; s.focused = false; return s == me }) else { return false }
            let before = siblings[..<place]
            let candidates = combinators[compoundIndex - 1] == "+" ? Array(before.suffix(1)) : Array(before.reversed())
            return candidates.contains { match(compoundIndex: compoundIndex - 1, path: ancestors + [$0]) }
        default:
            while !ancestors.isEmpty {
                if match(compoundIndex: compoundIndex - 1, path: ancestors) { return true }
                ancestors = ancestors.dropLast()
            }
            return false
        }
    }

    private static func matches(_ compound: Compound, _ node: StyleNode, _ path: ArraySlice<StyleNode>) -> Bool {
        compound.simples.allSatisfy { simple in
            switch simple {
            case .universal: return true
            case let .type(name): return node.tag == name
            case let .cls(name): return node.classes.contains(name)
            case let .attribute(name, op, value, insensitive):
                guard let actual = node.attributes[name] else { return false }
                guard let op else { return true }
                let have = insensitive ? actual.lowercased() : actual
                let want = insensitive ? value.lowercased() : value
                switch op {
                case "=": return have == want
                case "~=": return have.split(separator: " ").contains { $0 == want }
                case "|=": return have == want || have.hasPrefix(want + "-")
                case "^=": return !want.isEmpty && have.hasPrefix(want)
                case "$=": return !want.isEmpty && have.hasSuffix(want)
                case "*=": return !want.isEmpty && have.contains(want)
                default: return false
                }
            case .focus: return node.focused
            case .focusWithin:
                return node.focused || (node.subtree?.chains.contains { $0.last?.focused == true } ?? false)
            case .root: return path.count == 1 && node.tag == "html"
            case .scope: return path.count == 1
            case let .has(list):
                guard let chains = node.subtree?.chains else { return false }
                let scope = node.bare
                return chains.contains { chain in
                    let inner = [scope] + chain
                    return list.contains { $0.matches(inner[...]) }
                }
            case let .nth(a, b, fromEnd):
                guard var position = node.index else { return false }
                if fromEnd {
                    guard let count = node.count else { return false }
                    position = count - position + 1
                }
                if a == 0 { return position == b }
                let steps = (position - b) / a
                return steps >= 0 && steps * a == position - b
            case let .isAny(list, _): return list.contains { $0.matches(path) }
            case let .not(list): return !list.contains { $0.matches(path) }
            case .never: return false
            }
        }
    }

    // MARK: Parsing

    static func parse(_ text: String) -> CSSSelector? {
        var parser = Parser(Array(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        guard let selector = parser.complex(), parser.atEnd else { return nil }
        return selector
    }

    /// One of `:has()`'s relative selectors, `> x` or `x`, as `:scope > x` or `:scope x`; nil for
    /// `+ x` and `~ x`, which ask about the element's own siblings.
    static func relative(_ text: String) -> CSSSelector? {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var combinator: Character = " "
        if let first = body.first, "+~".contains(first) { return nil }
        if body.first == ">" {
            combinator = ">"
            body = String(body.dropFirst())
        }
        guard let inner = parse(body) else { return nil }
        return CSSSelector(compounds: [Compound(simples: [.scope])] + inner.compounds, combinators: [combinator] + inner.combinators)
    }

    static func parseList(_ text: String) -> [CSSSelector]? {
        let list = EngineSplit.list(text).map(parse)
        guard !list.isEmpty, list.allSatisfy({ $0 != nil }) else { return nil }
        return list.compactMap { $0 }
    }

    private struct Parser {
        let chars: [Character]
        var index = 0
        init(_ chars: [Character]) { self.chars = chars }

        var atEnd: Bool { index >= chars.count }
        var peek: Character? { index < chars.count ? chars[index] : nil }

        mutating func skipSpace() -> Bool {
            let start = index
            while let c = peek, c.isWhitespace { index += 1 }
            return index > start
        }

        mutating func complex() -> CSSSelector? {
            _ = skipSpace()
            var compounds: [Compound] = []
            var combinators: [Character] = []
            while true {
                guard let part = compound() else { return nil }
                compounds.append(part)
                let spaced = skipSpace()
                guard let next = peek else { break }
                if next == ">" || next == "+" || next == "~" {
                    index += 1
                    _ = skipSpace()
                    combinators.append(next)
                } else if spaced {
                    combinators.append(" ")
                } else {
                    return nil
                }
            }
            return CSSSelector(compounds: compounds, combinators: combinators)
        }

        mutating func identifier() -> String {
            var name = ""
            while let c = peek, c.isLetter || c.isNumber || c == "-" || c == "_" || c == "\\" {
                if c == "\\", index + 1 < chars.count { name.append(chars[index + 1]); index += 2; continue }
                name.append(c)
                index += 1
            }
            return name
        }

        mutating func compound() -> Compound? {
            var compound = Compound()
            while let c = peek {
                switch c {
                case "*":
                    index += 1
                    compound.simples.append(.universal)
                case ".":
                    index += 1
                    let name = identifier()
                    guard !name.isEmpty else { return nil }
                    compound.simples.append(.cls(name))
                case "#":
                    index += 1
                    guard !identifier().isEmpty else { return nil }
                    compound.simples.append(.never)
                case "[":
                    guard let simple = attribute() else { return nil }
                    compound.simples.append(simple)
                case ":":
                    guard let simple = pseudo() else { return nil }
                    compound.simples.append(simple)
                default:
                    if c.isLetter || c == "-" || c == "_" {
                        guard compound.simples.isEmpty else { return nil }
                        compound.simples.append(.type(identifier().lowercased()))
                    } else {
                        return compound.simples.isEmpty ? nil : compound
                    }
                }
            }
            return compound.simples.isEmpty ? nil : compound
        }

        mutating func attribute() -> Simple? {
            index += 1
            _ = skipSpace()
            let name = identifier().lowercased()
            guard !name.isEmpty else { return nil }
            _ = skipSpace()
            if peek == "]" {
                index += 1
                return .attribute(name: name, op: nil, value: "", insensitive: false)
            }
            var op = ""
            while let c = peek, "~|^$*=".contains(c) { op.append(c); index += 1 }
            guard ["=", "~=", "|=", "^=", "$=", "*="].contains(op) else { return nil }
            _ = skipSpace()
            var value = ""
            if let quote = peek, quote == "\"" || quote == "'" {
                let end = EngineSplit.stringEnd(chars, index)
                value = String(chars[(index + 1)..<end]).replacingOccurrences(of: "\\", with: "")
                index = end + 1
            } else {
                value = identifier()
            }
            _ = skipSpace()
            var insensitive = false
            if let flag = peek, flag == "i" || flag == "I" || flag == "s" || flag == "S" {
                insensitive = flag == "i" || flag == "I"
                index += 1
                _ = skipSpace()
            }
            guard peek == "]" else { return nil }
            index += 1
            return .attribute(name: name, op: op, value: value, insensitive: insensitive)
        }

        mutating func pseudo() -> Simple? {
            index += 1
            var element = false
            if peek == ":" { element = true; index += 1 }
            let name = identifier().lowercased()
            guard !name.isEmpty else { return nil }
            var argument: String?
            if peek == "(" {
                guard let close = EngineSplit.matchingParen(chars, index) else { return nil }
                argument = String(chars[(index + 1)..<close])
                index = close + 1
            }
            // ::before, ::after and the like are boxes the TV doesn't draw.
            if element || ["before", "after", "first-line", "first-letter", "placeholder", "selection", "marker"].contains(name) {
                return .never
            }
            switch name {
            case "is", "matches", "any", "-webkit-any", "where":
                guard let argument, let list = CSSSelector.parseList(argument) else { return .never }
                return .isAny(list, counts: name != "where")
            case "not":
                guard let argument, let list = CSSSelector.parseList(argument) else { return .never }
                return .not(list)
            case "hover", "focus", "focus-visible": return .focus
            case "focus-within": return .focusWithin
            case "root": return .root
            case "scope": return .scope
            case "has":
                guard let argument else { return .never }
                let list = EngineSplit.list(argument).compactMap(CSSSelector.relative)
                return list.isEmpty ? .never : .has(list)
            case "first-child", "first-of-type": return .nth(a: 0, b: 1, fromEnd: false)
            case "last-child", "last-of-type": return .nth(a: 0, b: 1, fromEnd: true)
            case "only-child", "only-of-type":
                return .isAny([CSSSelector(compounds: [Compound(simples: [.nth(a: 0, b: 1, fromEnd: false), .nth(a: 0, b: 1, fromEnd: true)])], combinators: [])], counts: true)
            case "nth-child", "nth-of-type", "nth-last-child", "nth-last-of-type":
                guard let argument, let step = Self.nth(argument) else { return .never }
                return .nth(a: step.0, b: step.1, fromEnd: name.contains("last"))
            default:
                return .never
            }
        }

        /// `an+b`, `odd`, `even` or a number; nil for what follows "of".
        static func nth(_ text: String) -> (Int, Int)? {
            let value = text.lowercased().replacingOccurrences(of: " ", with: "")
            if value.contains("of") { return nil }
            if value == "odd" { return (2, 1) }
            if value == "even" { return (2, 0) }
            if let b = Int(value) { return (0, b) }
            guard let n = value.firstIndex(of: "n") else { return nil }
            let head = String(value[..<n])
            let a = head.isEmpty || head == "+" ? 1 : head == "-" ? -1 : Int(head)
            let tail = String(value[value.index(after: n)...])
            let b = tail.isEmpty ? 0 : Int(tail.hasPrefix("+") ? String(tail.dropFirst()) : tail)
            guard let a, let b else { return nil }
            return (a, b)
        }
    }
}

/// Text splitting shared by the selector parser.
enum EngineSplit {
    static func list(_ text: String) -> [String] { StyleEngine.splitTopLevel(text, on: ",") }
    static func stringEnd(_ chars: [Character], _ start: Int) -> Int { StyleEngine.stringEnd(chars, start) }
    static func matchingParen(_ chars: [Character], _ open: Int) -> Int? { StyleEngine.matchingParen(chars, open) }
}

// MARK: - Media queries

/// `@media` as a TV running the web app answers it: a 1280 × 720 dark screen with no pointer.
enum MediaQuery {
    static func matches(_ text: String) -> Bool {
        let queries = StyleEngine.splitTopLevel(text, on: ",")
        return queries.contains { query($0) }
    }

    private static func query(_ raw: String) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var negate = false
        if text.hasPrefix("not ") { negate = true; text.removeFirst(4) }
        if text.hasPrefix("only ") { text.removeFirst(5) }
        var result = true
        // Media types and features, joined by "and".
        for part in text.components(separatedBy: " and ") {
            let item = part.trimmingCharacters(in: .whitespaces)
            if item.isEmpty { continue }
            if item.hasPrefix("(") {
                result = result && condition(item)
            } else {
                result = result && ["all", "screen", "tv"].contains(item)
            }
        }
        return negate ? !result : result
    }

    /// One parenthesised condition, `not (...)` and `or` within it included.
    private static func condition(_ raw: String) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("not ") { return !condition(String(text.dropFirst(4))) }
        if text.hasPrefix("("), text.hasSuffix(")") { text = String(text.dropFirst().dropLast()) }
        if text.contains(" or ") { return text.components(separatedBy: " or ").contains { condition($0) } }
        if text.hasPrefix("(") { return condition(text) }
        let viewport = StyleEngine.viewport
        // Range syntax: (width >= 640px), (400px < width < 900px).
        for name in ["width", "height", "aspect-ratio"] where text.contains(name) && text.range(of: #"[<>=]"#, options: .regularExpression) != nil {
            let actual = name == "width" ? viewport.width : name == "height" ? viewport.height : viewport.width / viewport.height
            return range(text, name: name, actual: actual)
        }
        let parts = text.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let feature = parts[0]
        let value = parts.count > 1 ? parts[1] : nil
        switch feature {
        case "min-width": return (value.flatMap(CSSValue.length) ?? .infinity) <= viewport.width
        case "max-width": return (value.flatMap(CSSValue.length) ?? -1) >= viewport.width
        case "min-height": return (value.flatMap(CSSValue.length) ?? .infinity) <= viewport.height
        case "max-height": return (value.flatMap(CSSValue.length) ?? -1) >= viewport.height
        case "width": return value.flatMap(CSSValue.length) == viewport.width
        case "height": return value.flatMap(CSSValue.length) == viewport.height
        case "orientation": return value == nil || value == "landscape"
        case "hover", "any-hover": return value == "none"
        case "pointer", "any-pointer": return value == "none"
        case "prefers-color-scheme": return value == nil || value == "dark"
        case "prefers-reduced-motion": return value == nil ? false : value == "no-preference"
        case "prefers-contrast": return value == "no-preference"
        case "color": return true
        case "display-mode": return value == "fullscreen"
        default: return false
        }
    }

    private static func range(_ text: String, name: String, actual: Double) -> Bool {
        // Tokens: numbers with units, the feature's name, and comparison signs.
        let tokens = text.replacingOccurrences(of: #"(<=|>=|<|>|=)"#, with: " $1 ", options: .regularExpression)
            .split(separator: " ").map(String.init)
        guard tokens.count >= 3 else { return false }
        func value(_ token: String) -> Double? { token == name ? actual : CSSValue.length(token) ?? CSSValue.number(token) }
        var index = 0
        while index + 2 < tokens.count {
            guard let left = value(tokens[index]), let right = value(tokens[index + 2]) else { return false }
            let holds: Bool
            switch tokens[index + 1] {
            case "<": holds = left < right
            case "<=": holds = left <= right
            case ">": holds = left > right
            case ">=": holds = left >= right
            case "=": holds = left == right
            default: return false
            }
            if !holds { return false }
            index += 2
        }
        return true
    }
}

// MARK: - Values

enum CSSValue {
    /// The web app's `textHash` (lib/css-items), over UTF-16 code units as JavaScript reads text:
    /// what tells an address's CSS apart from what was applied.
    static func textHash(_ text: String) -> String {
        var h1: UInt32 = 0xdeadbeef
        var h2: UInt32 = 0x41c6ce57
        for unit in text.utf16 {
            let c = UInt32(unit)
            h1 = (h1 ^ c) &* 2_654_435_761
            h2 = (h2 ^ c) &* 1_597_334_677
        }
        h1 = ((h1 ^ (h1 >> 16)) &* 2_246_822_507) ^ ((h2 ^ (h2 >> 13)) &* 3_266_489_909)
        h2 = ((h2 ^ (h2 >> 16)) &* 2_246_822_507) ^ ((h1 ^ (h1 >> 13)) &* 3_266_489_909)
        return "t" + String(format: "%08x%08x", h2, h1)
    }

    /// A plain number, or a percentage as a share.
    static func number(_ text: String) -> Double? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value.hasSuffix("%") { return Double(value.dropLast()).map { $0 / 100 } }
        return Double(value)
    }

    /// A length in CSS pixels: px, rem and em (16 px), vw and vh of the 1280 × 720 viewport, or 0.
    static func length(_ text: String) -> Double? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if value == "0" { return 0 }
        let units: [(String, Double)] = [("px", 1), ("rem", 16), ("em", 16), ("vw", StyleEngine.viewport.width / 100),
                                         ("vh", StyleEngine.viewport.height / 100), ("pt", 4.0 / 3)]
        for (unit, factor) in units where value.hasSuffix(unit) {
            return Double(value.dropLast(unit.count)).map { $0 * factor }
        }
        if value.hasPrefix("calc(") { return nil }
        return Double(value)
    }

    static func angle(_ text: String) -> Double? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if value.hasSuffix("deg") { return Double(value.dropLast(3)) }
        if value.hasSuffix("turn") { return Double(value.dropLast(4)).map { $0 * 360 } }
        if value.hasSuffix("rad") { return Double(value.dropLast(3)).map { $0 * 180 / .pi } }
        return Double(value)
    }

    /// A value's words, split on spaces outside brackets: `1px solid rgb(0 0 0)` as three.
    static func words(_ text: String) -> [String] {
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
        return StyleEngine.splitTopLevel(flat, on: " ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The functions in a value, `name(args)`, in order.
    static func functions(_ text: String) -> [(String, String)] {
        var found: [(String, String)] = []
        let chars = Array(text)
        var index = 0
        var name = ""
        while index < chars.count {
            let c = chars[index]
            if c == "(" {
                guard let close = StyleEngine.matchingParen(chars, index) else { break }
                found.append((name.trimmingCharacters(in: .whitespaces).lowercased(), String(chars[(index + 1)..<close])))
                name = ""
                index = close + 1
                continue
            }
            if c.isWhitespace { name = "" } else { name.append(c) }
            index += 1
        }
        return found
    }

    /// A colour: `#rgb[a]`, `#rrggbb[aa]`, `rgb()`, `rgba()`, `hsl()`, `hsla()`, a name, or a bare
    /// `R G B` triple as the theme's shades hold.
    static func color(_ raw: String) -> StyleColor? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("#") { return hex(String(text.dropFirst())) }
        if let named = named[text] { return named }
        if let first = functions(text).first, text.hasSuffix(")") {
            let pieces = components(first.1)
            switch first.0 {
            case "rgb", "rgba":
                guard pieces.count >= 3 else { return nil }
                func channel(_ s: String) -> Double? {
                    s.hasSuffix("%") ? Double(s.dropLast()).map { $0 / 100 } : Double(s).map { $0 / 255 }
                }
                guard let r = channel(pieces[0]), let g = channel(pieces[1]), let b = channel(pieces[2]) else { return nil }
                return StyleColor(red: clamp(r), green: clamp(g), blue: clamp(b), alpha: clamp(pieces.count > 3 ? number(pieces[3]) ?? 1 : 1))
            case "hsl", "hsla":
                guard pieces.count >= 3, let h = angle(pieces[0]),
                      let s = number(pieces[1].hasSuffix("%") ? pieces[1] : pieces[1] + "%"),
                      let l = number(pieces[2].hasSuffix("%") ? pieces[2] : pieces[2] + "%") else { return nil }
                var color = hsl(h, s, l)
                color.alpha = clamp(pieces.count > 3 ? number(pieces[3]) ?? 1 : 1)
                return color
            default:
                return nil
            }
        }
        // `97 82 223`, the theme's shades.
        let triple = text.split(separator: " ").compactMap { Double($0) }
        if triple.count == 3, text.split(separator: " ").count == 3 {
            return StyleColor(red: clamp(triple[0] / 255), green: clamp(triple[1] / 255), blue: clamp(triple[2] / 255))
        }
        return nil
    }

    /// A colour function's arguments: by commas, or by spaces with alpha after a slash.
    private static func components(_ args: String) -> [String] {
        let text = args.replacingOccurrences(of: "/", with: " / ")
        if text.contains(",") {
            return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "/" }
        }
        return text.split(separator: " ").map(String.init).filter { $0 != "/" }
    }

    private static func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }

    private static func hex(_ digits: String) -> StyleColor? {
        let expanded: String
        switch digits.count {
        case 3, 4: expanded = digits.map { "\($0)\($0)" }.joined()
        case 6, 8: expanded = digits
        default: return nil
        }
        guard let value = UInt64(expanded, radix: 16) else { return nil }
        let hasAlpha = expanded.count == 8
        let shift: UInt64 = hasAlpha ? 8 : 0
        return StyleColor(
            red: Double((value >> (16 + shift)) & 0xff) / 255,
            green: Double((value >> (8 + shift)) & 0xff) / 255,
            blue: Double((value >> shift) & 0xff) / 255,
            alpha: hasAlpha ? Double(value & 0xff) / 255 : 1
        )
    }

    private static func hsl(_ hue: Double, _ saturation: Double, _ lightness: Double) -> StyleColor {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        let s = clamp(saturation), l = clamp(lightness)
        if s == 0 { return StyleColor(red: l, green: l, blue: l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func channel(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 1 / 2 { return q }
            if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
            return p
        }
        return StyleColor(red: channel(h + 1 / 3), green: channel(h), blue: channel(h - 1 / 3))
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> StyleColor {
        StyleColor(red: r / 255, green: g / 255, blue: b / 255)
    }

    /// CSS's named colours.
    static let named: [String: StyleColor] = {
        var table: [String: StyleColor] = ["transparent": StyleColor(red: 0, green: 0, blue: 0, alpha: 0)]
        let list: [(String, UInt32)] = [
            ("aliceblue", 0xf0f8ff), ("antiquewhite", 0xfaebd7), ("aqua", 0x00ffff), ("aquamarine", 0x7fffd4),
            ("azure", 0xf0ffff), ("beige", 0xf5f5dc), ("bisque", 0xffe4c4), ("black", 0x000000),
            ("blanchedalmond", 0xffebcd), ("blue", 0x0000ff), ("blueviolet", 0x8a2be2), ("brown", 0xa52a2a),
            ("burlywood", 0xdeb887), ("cadetblue", 0x5f9ea0), ("chartreuse", 0x7fff00), ("chocolate", 0xd2691e),
            ("coral", 0xff7f50), ("cornflowerblue", 0x6495ed), ("cornsilk", 0xfff8dc), ("crimson", 0xdc143c),
            ("cyan", 0x00ffff), ("darkblue", 0x00008b), ("darkcyan", 0x008b8b), ("darkgoldenrod", 0xb8860b),
            ("darkgray", 0xa9a9a9), ("darkgreen", 0x006400), ("darkgrey", 0xa9a9a9), ("darkkhaki", 0xbdb76b),
            ("darkmagenta", 0x8b008b), ("darkolivegreen", 0x556b2f), ("darkorange", 0xff8c00), ("darkorchid", 0x9932cc),
            ("darkred", 0x8b0000), ("darksalmon", 0xe9967a), ("darkseagreen", 0x8fbc8f), ("darkslateblue", 0x483d8b),
            ("darkslategray", 0x2f4f4f), ("darkslategrey", 0x2f4f4f), ("darkturquoise", 0x00ced1), ("darkviolet", 0x9400d3),
            ("deeppink", 0xff1493), ("deepskyblue", 0x00bfff), ("dimgray", 0x696969), ("dimgrey", 0x696969),
            ("dodgerblue", 0x1e90ff), ("firebrick", 0xb22222), ("floralwhite", 0xfffaf0), ("forestgreen", 0x228b22),
            ("fuchsia", 0xff00ff), ("gainsboro", 0xdcdcdc), ("ghostwhite", 0xf8f8ff), ("gold", 0xffd700),
            ("goldenrod", 0xdaa520), ("gray", 0x808080), ("green", 0x008000), ("greenyellow", 0xadff2f),
            ("grey", 0x808080), ("honeydew", 0xf0fff0), ("hotpink", 0xff69b4), ("indianred", 0xcd5c5c),
            ("indigo", 0x4b0082), ("ivory", 0xfffff0), ("khaki", 0xf0e68c), ("lavender", 0xe6e6fa),
            ("lavenderblush", 0xfff0f5), ("lawngreen", 0x7cfc00), ("lemonchiffon", 0xfffacd), ("lightblue", 0xadd8e6),
            ("lightcoral", 0xf08080), ("lightcyan", 0xe0ffff), ("lightgoldenrodyellow", 0xfafad2), ("lightgray", 0xd3d3d3),
            ("lightgreen", 0x90ee90), ("lightgrey", 0xd3d3d3), ("lightpink", 0xffb6c1), ("lightsalmon", 0xffa07a),
            ("lightseagreen", 0x20b2aa), ("lightskyblue", 0x87cefa), ("lightslategray", 0x778899), ("lightslategrey", 0x778899),
            ("lightsteelblue", 0xb0c4de), ("lightyellow", 0xffffe0), ("lime", 0x00ff00), ("limegreen", 0x32cd32),
            ("linen", 0xfaf0e6), ("magenta", 0xff00ff), ("maroon", 0x800000), ("mediumaquamarine", 0x66cdaa),
            ("mediumblue", 0x0000cd), ("mediumorchid", 0xba55d3), ("mediumpurple", 0x9370db), ("mediumseagreen", 0x3cb371),
            ("mediumslateblue", 0x7b68ee), ("mediumspringgreen", 0x00fa9a), ("mediumturquoise", 0x48d1cc), ("mediumvioletred", 0xc71585),
            ("midnightblue", 0x191970), ("mintcream", 0xf5fffa), ("mistyrose", 0xffe4e1), ("moccasin", 0xffe4b5),
            ("navajowhite", 0xffdead), ("navy", 0x000080), ("oldlace", 0xfdf5e6), ("olive", 0x808000),
            ("olivedrab", 0x6b8e23), ("orange", 0xffa500), ("orangered", 0xff4500), ("orchid", 0xda70d6),
            ("palegoldenrod", 0xeee8aa), ("palegreen", 0x98fb98), ("paleturquoise", 0xafeeee), ("palevioletred", 0xdb7093),
            ("papayawhip", 0xffefd5), ("peachpuff", 0xffdab9), ("peru", 0xcd853f), ("pink", 0xffc0cb),
            ("plum", 0xdda0dd), ("powderblue", 0xb0e0e6), ("purple", 0x800080), ("rebeccapurple", 0x663399),
            ("red", 0xff0000), ("rosybrown", 0xbc8f8f), ("royalblue", 0x4169e1), ("saddlebrown", 0x8b4513),
            ("salmon", 0xfa8072), ("sandybrown", 0xf4a460), ("seagreen", 0x2e8b57), ("seashell", 0xfff5ee),
            ("sienna", 0xa0522d), ("silver", 0xc0c0c0), ("skyblue", 0x87ceeb), ("slateblue", 0x6a5acd),
            ("slategray", 0x708090), ("slategrey", 0x708090), ("snow", 0xfffafa), ("springgreen", 0x00ff7f),
            ("steelblue", 0x4682b4), ("tan", 0xd2b48c), ("teal", 0x008080), ("thistle", 0xd8bfd8),
            ("tomato", 0xff6347), ("turquoise", 0x40e0d0), ("violet", 0xee82ee), ("wheat", 0xf5deb3),
            ("white", 0xffffff), ("whitesmoke", 0xf5f5f5), ("yellow", 0xffff00), ("yellowgreen", 0x9acd32),
        ]
        for (name, value) in list {
            table[name] = rgb(Double(value >> 16 & 0xff), Double(value >> 8 & 0xff), Double(value & 0xff))
        }
        return table
    }()
}
