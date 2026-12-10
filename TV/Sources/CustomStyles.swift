import SwiftUI

/// The web app's Custom CSS on the TV, from where the web app takes it (components/shell/theme-styles.tsx):
/// the server's own CSS (Use the server's CSS), the CSS items turned on in Settings > Theme, then
/// the user's own Custom CSS, in that order so the user's wins ties. Each view the web app gives a
/// `data-ui` name gives it here too, with `.css(…)`, and follows what the rules set for it that a
/// native view can show.
@MainActor
final class CustomStyles: ObservableObject {
    static let shared = CustomStyles()

    @Published private(set) var engine = StyleEngine.empty
    /// Changes as the stylesheet does, so the pages draw again with its colours.
    @Published private(set) var generation = 0

    private var source = ""
    private var rootNode = StyleNode(tag: "html")

    struct Item: Decodable {
        var kind: String
        var ref: String
        var name: String?
        var hash: String
        var on: Bool
    }

    /// Reads the stylesheets again from the synced settings and the server's public info.
    func update(prefs: Preferences, serverCss: String?, community: String?) async {
        var parts: [String] = []
        if let serverCss, !serverCss.isEmpty, prefs.flag("serverCss", true) {
            parts.append(await Self.importing(serverCss, base: nil))
        }
        for item in Self.items(prefs.text("cssItems", "")) where item.on {
            if let text = await Self.css(of: item, community: community) {
                parts.append(await Self.importing(text, base: item.kind == "community" ? nil : URL(string: item.ref)))
            }
        }
        let own = prefs.text("customCss", "")
        if !own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(await Self.importing(own, base: nil)) }
        if let demo = DemoMode.css { parts.append(await Self.importing(demo, base: nil)) }
        let css = parts.joined(separator: "\n")
        guard css != source else { return }
        source = css
        let next = StyleEngine(css: css, root: rootNode)
        engine = next
        // Only new colours draw the pages afresh; the rest follows the engine where views use it.
        if next.variables != Theme.variables {
            Theme.apply(variables: next.variables)
            generation += 1
        }
        if !css.isEmpty { AppLog.info("css", "applied \(parts.count) stylesheet(s), \(css.count) characters") }
    }

    /// The page's root as the web app marks it on a TV.
    func setRoot(navigation: String, blurSpoilers: Bool, glass: String?) {
        var attributes = ["data-tv": "", "data-host": "tvos", "data-nav": navigation == "top" ? "tv-top" : "tv-rail"]
        if blurSpoilers { attributes["data-blur-spoilers"] = "" }
        if let glass { attributes["data-art-glass"] = glass }
        let node = StyleNode(tag: "html", attributes: attributes, classes: ["dark"])
        guard node != rootNode else { return }
        rootNode = node
        engine.setRoot(node)
        let variables = engine.variables
        if variables != Theme.variables {
            Theme.apply(variables: variables)
            generation += 1
        }
    }

    /// The page's root, for what shows over the pages as the web app's dialogs do.
    var pageRoot: StyleNode { rootNode }

    /// The root while the player fills the screen: `html.playing`.
    var playingRoot: StyleNode {
        var node = rootNode
        node.classes.insert("playing")
        return node
    }

    private static func items(_ raw: String) -> [Item] {
        guard let data = raw.data(using: .utf8), let list = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return Array(list.prefix(50))
    }

    // MARK: Items' CSS, kept by hash as the web app keeps it

    private static var folder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("css-items", isDirectory: true)
    }

    private static func css(of item: Item, community: String?) async -> String? {
        let safe = item.hash.filter { $0.isLetter || $0.isNumber }
        guard !safe.isEmpty else { return nil }
        let file = folder.appendingPathComponent(safe + ".css")
        if let kept = try? String(contentsOf: file, encoding: .utf8) { return kept }
        let address: URL?
        if item.kind == "community" {
            guard let community, let base = URL(string: community) else { return nil }
            address = base.appendingPathComponent("v1/payloads/\(safe)")
        } else {
            address = URL(string: item.ref)
        }
        guard let address, ["http", "https"].contains(address.scheme?.lowercased() ?? "") else { return nil }
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("text/css,*/*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              let text = String(data: data, encoding: .utf8) else {
            AppLog.info("css", "couldn't fetch the CSS item \(item.name ?? safe)")
            return nil
        }
        // An address must still serve what was applied; a community payload is fixed by its hash.
        guard item.kind == "community" || textHash(text) == item.hash else {
            AppLog.info("css", "the CSS item \(item.name ?? safe) has changed since it was applied; left off")
            return nil
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? text.write(to: file, atomically: true, encoding: .utf8)
        return text
    }
    private static func textHash(_ text: String) -> String { CSSValue.textHash(text) }

    // MARK: @import, fetched as a browser would and put in its place

    private static let importPattern = try! NSRegularExpression(
        pattern: #"@import\s+(?:url\(\s*)?(?:"([^"]*)"|'([^']*)'|([^\s"')]+))\s*\)?\s*([^;]*);"#,
        options: [.caseInsensitive])

    /// The stylesheet with each `@import` replaced by the sheet it names, those sheets' own imports
    /// too, a few deep. A condition after the address (`screen and (...)`) wraps the sheet in
    /// `@media`; `layer()` and `supports()` are let through, as the engine keeps those blocks.
    /// A sheet that can't be fetched is the one last fetched, or left out.
    static func importing(_ css: String, base: URL?, depth: Int = 0) async -> String {
        guard depth < 4, css.range(of: "@import", options: .caseInsensitive) != nil else { return css }
        let text = StyleEngine.stripComments(css)
        let whole = text as NSString
        var result = ""
        var last = 0
        for match in importPattern.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            result += whole.substring(with: NSRange(location: last, length: match.range.location - last))
            last = match.range.location + match.range.length
            let address = (1...3).lazy.compactMap { index -> String? in
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : whole.substring(with: range)
            }.first ?? ""
            guard let url = URL(string: address, relativeTo: base)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            guard let sheet = await imported(url) else { continue }
            let inner = await importing(sheet, base: url, depth: depth + 1)
            let condition = whole.substring(with: match.range(at: 4))
                .replacingOccurrences(of: #"(layer|supports)\([^)]*\)|\blayer\b"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            result += condition.isEmpty ? "\n\(inner)\n" : "\n@media \(condition) {\n\(inner)\n}\n"
        }
        result += whole.substring(from: last)
        return result
    }

    /// An imported sheet, fetched afresh each time the styles are read, so a theme's changes arrive;
    /// the copy last fetched where the fetch fails.
    private static func imported(_ url: URL) async -> String? {
        let name = CSSValue.textHash(url.absoluteString).filter { $0.isLetter || $0.isNumber }
        let file = folder.appendingPathComponent("import-" + name + ".css")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("text/css,*/*", forHTTPHeaderField: "Accept")
        if let (data, response) = try? await URLSession.shared.data(for: request),
           (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
           let text = String(data: data, encoding: .utf8) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? text.write(to: file, atomically: true, encoding: .utf8)
            AppLog.info("css", "imported \(url.absoluteString), \(text.count) characters")
            return text
        }
        AppLog.info("css", "couldn't fetch the imported \(url.absoluteString)")
        return try? String(contentsOf: file, encoding: .utf8)
    }
}

// MARK: - Views

private struct StyleEngineKey: EnvironmentKey {
    static let defaultValue = StyleEngine.empty
}

private struct StylePathKey: EnvironmentKey {
    static let defaultValue: [StyleNode] = []
}

private struct ComputedStyleKey: EnvironmentKey {
    static let defaultValue = ComputedStyle()
}

extension EnvironmentValues {
    var styleEngine: StyleEngine {
        get { self[StyleEngineKey.self] }
        set { self[StyleEngineKey.self] = newValue }
    }
    /// The elements around a view, as CSS sees them, from the page's root down.
    var stylePath: [StyleNode] {
        get { self[StylePathKey.self] }
        set { self[StylePathKey.self] = newValue }
    }
    /// What the rules set for the nearest element around a view.
    var cssStyle: ComputedStyle {
        get { self[ComputedStyleKey.self] }
        set { self[ComputedStyleKey.self] = newValue }
    }
}

/// An element the web app names, styled by Custom CSS.
struct CSSElement: ViewModifier {
    @Environment(\.styleEngine) private var engine
    @Environment(\.stylePath) private var path
    let node: StyleNode
    /// For a picture: its corners' rounding where the CSS gives none, which a `border-radius` replaces.
    var clip: CGFloat?

    // Focus changes only values here, never which views are drawn: a branch that changed with
    // focus would make the focused view a new one, which loses focus and changes back, over and
    // over, as a `:focus` rule on a Settings tab can. So what's drawn follows both states.
    @ViewBuilder
    func body(content: Content) -> some View {
        if engine.isEmpty {
            clipped(content, clipping: clip != nil, radius: clip ?? 0)
        } else {
            let full = path + [node]
            let style = engine.style(full)
            let other = engine.style(path + [{ var n = node; n.focused.toggle(); return n }()])
            if !(style.hidden && other.hidden) {
                let radius = style.radius.map { CGFloat($0) * Theme.scale } ?? clip ?? 0
                styled(clipped(content, clipping: clip != nil || style.radius != nil || other.radius != nil, radius: radius),
                       style: style, colours: style.color != nil || other.color != nil)
                    .environment(\.stylePath, full)
                    .environment(\.cssStyle, style)
            }
        }
    }

    @ViewBuilder
    private func clipped<V: View>(_ view: V, clipping: Bool, radius: CGFloat) -> some View {
        if clipping {
            view.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            view
        }
    }

    private func styled<V: View>(_ view: V, style: ComputedStyle, colours: Bool) -> some View {
        let filters = style.filters
        let amount = { (name: String) -> Double? in filters.last { $0.name == name }?.amount }
        return view
            .modifier(Foreground(colours: colours, color: style.color))
            .background { if let background = style.background { Color(style: background) } }
            .grayscale(amount("grayscale") ?? 0)
            .brightness((amount("brightness") ?? 1) - 1)
            .saturation(amount("saturate") ?? 1)
            .contrast(amount("contrast") ?? 1)
            .hueRotation(.degrees(amount("hue-rotate") ?? 0))
            .blur(radius: CGFloat(amount("blur") ?? 0) * Theme.scale)
            .opacity(style.invisible || style.hidden ? 0 : min(max(style.opacity ?? 1, 0), 1) * (amount("opacity") ?? 1))
    }

    /// The CSS's colour where it sets one; where it sets one only with focus, the colour around
    /// otherwise, so the view stays the same view as focus comes and goes.
    private struct Foreground: ViewModifier {
        let colours: Bool
        let color: StyleColor?
        @ViewBuilder
        func body(content: Content) -> some View {
            if colours {
                content.foregroundStyle(color.map { AnyShapeStyle(Color(style: $0)) } ?? AnyShapeStyle(HierarchicalShapeStyle.primary))
            } else {
                content
            }
        }
    }
}

extension View {
    /// Names this view as the web app names its element, `data-ui` and the attributes beside it,
    /// so Custom CSS can hide or restyle it. Put it on a text before its own colour, so a `color`
    /// the CSS sets wins.
    func css(_ ui: String, _ attributes: [String: String?] = [:], focused: Bool = false,
             index: Int? = nil, count: Int? = nil, clip: CGFloat? = nil) -> some View {
        modifier(CSSElement(node: StyleNode(ui: ui, attributes, focused: focused, index: index, count: count), clip: clip))
    }

    /// A part the web app marks only by `data-name`, such as each fact in a line of them.
    func cssNamed(_ name: String) -> some View {
        modifier(CSSElement(node: StyleNode(tag: "span", attributes: ["data-name": name])))
    }

    /// A page's container, `[data-page]`, as the web app's page stack marks each page.
    func cssPage(_ name: String) -> some View {
        modifier(CSSElement(node: StyleNode(tag: "div", attributes: ["data-page": name])))
    }

    /// The root element: `html.playing` under the player.
    func cssRoot(_ node: StyleNode) -> some View {
        environment(\.stylePath, [node])
    }
}

/// `data-` states the web app sets only while true: "" when true, left off otherwise.
func cssFlag(_ on: Bool) -> String? { on ? "" : nil }
