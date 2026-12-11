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

/// What the elements inside a view report of themselves, for `:has()`, `:focus-within` and siblings:
/// each chain from a child down.
private struct CSSTreeKey: PreferenceKey {
    static let defaultValue: [[StyleNode]] = []
    static func reduce(value: inout [[StyleNode]], nextValue: () -> [[StyleNode]]) {
        value += nextValue()
    }
}

/// An element the web app names, styled by Custom CSS.
struct CSSElement: ViewModifier {
    @Environment(\.styleEngine) private var engine
    @Environment(\.stylePath) private var path
    let node: StyleNode
    /// For a picture: its corners' rounding where the CSS gives none, which a `border-radius` replaces.
    var clip: CGFloat?
    /// Its native shape's rounding, which a background, border or shadow from the CSS follows where
    /// it gives no `border-radius`, without clipping what's drawn past it, such as a focus ring.
    var shape: CGFloat?
    /// What's inside, as the views inside report it, where the CSS asks.
    @State private var subtree: StyleSubtree?

    /// Chains reported up at most, so a long list stays cheap.
    private static let reach = 300

    // Focus changes only values here, never which views are drawn: a branch that changed with
    // focus would make the focused view a new one, which loses focus and changes back, over and
    // over, as a `:focus` rule on a Settings tab can. So what's drawn follows both states, and
    // each modifier below is there whatever the CSS says, doing nothing where it says nothing.
    @ViewBuilder
    func body(content: Content) -> some View {
        if engine.isEmpty {
            clipped(content, clipping: clip != nil, radius: clip ?? 0)
        } else {
            let tree = engine.needsTree
            let me: StyleNode = { var n = node; if tree { n.subtree = subtree }; return n }()
            let full = path + [me]
            let style = engine.style(full)
            let other = engine.style(path + [{ var n = me; n.focused.toggle(); return n }()])
            if !(style.hidden && other.hidden) {
                styled(content, style: style, other: other)
                    .environment(\.stylePath, full)
                    .environment(\.cssStyle, style)
                    .onPreferenceChange(CSSTreeKey.self) { chains in
                        let next = tree ? StyleSubtree(chains) : nil
                        if next != subtree { subtree = next }
                    }
                    .transformPreference(CSSTreeKey.self) { chains in
                        guard tree else { chains = []; return }
                        let bare = node
                        chains = [[bare]] + chains.prefix(Self.reach).map { [bare] + $0 }
                    }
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

    private func styled<V: View>(_ view: V, style: ComputedStyle, other: ComputedStyle) -> some View {
        let filters = style.filters
        let amount = { (name: String) -> Double? in filters.last { $0.name == name }?.amount }
        let fallback = CSSRadius(value: Double((clip ?? shape ?? 0) / Theme.scale), percent: false)
        let box = CSSBox(corners: style.corners ?? Array(repeating: fallback, count: 4))
        let clipping = clip != nil || style.corners != nil || other.corners != nil
        let pad = style.padding.map { CGFloat($0) * Theme.scale }
        let margin = style.margin.map { CGFloat($0) * Theme.scale }
        let size = { (name: String) -> CGFloat? in style.size(name).map { CGFloat($0) * Theme.scale } }
        let shadows = style.shadows
        let border = style.borderWidth.map { CGFloat($0) * Theme.scale } ?? 0
        return view
            .modifier(CSSText(style: style))
            .padding(EdgeInsets(top: pad[0], leading: pad[3], bottom: pad[2], trailing: pad[1]))
            .frame(width: size("width"), height: size("height"))
            .frame(minWidth: size("min-width"), maxWidth: size("max-width"), minHeight: size("min-height"), maxHeight: size("max-height"))
            .modifier(Clip(on: clipping, box: box))
            .modifier(Foreground(colours: style.color != nil || other.color != nil, color: style.color))
            .background { CSSFill(box: box, color: style.backgroundColor, gradients: style.gradients) }
            .overlay { CSSInsetShadows(box: box, shadows: shadows.filter(\.inset)) }
            .overlay {
                // `currentColor` where the border names none.
                if border > 0 {
                    box.strokeBorder(style.borderColor.map { AnyShapeStyle(Color(style: $0)) } ?? AnyShapeStyle(HierarchicalShapeStyle.primary),
                                     lineWidth: border)
                }
            }
            .background { CSSOuterShadows(box: box, shadows: shadows.filter { !$0.inset }) }
            .padding(EdgeInsets(top: margin[0], leading: margin[3], bottom: margin[2], trailing: margin[1]))
            .grayscale(amount("grayscale") ?? 0)
            .brightness((amount("brightness") ?? 1) - 1)
            .saturation(amount("saturate") ?? 1)
            .contrast(amount("contrast") ?? 1)
            .hueRotation(.degrees(amount("hue-rotate") ?? 0))
            .blur(radius: CGFloat(amount("blur") ?? 0) * Theme.scale)
            .opacity(style.invisible || style.hidden ? 0 : min(max(style.opacity ?? 1, 0), 1) * (amount("opacity") ?? 1))
    }

    private struct Clip: ViewModifier {
        let on: Bool
        let box: CSSBox
        @ViewBuilder
        func body(content: Content) -> some View {
            if on { content.clipShape(box) } else { content }
        }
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

/// The text's font, spacing, lines, alignment and lines through, as the CSS sets them; each the
/// same as around it where the CSS says nothing.
private struct CSSText: ViewModifier {
    @Environment(\.font) private var font
    @Environment(\.lineLimit) private var lineLimit
    @Environment(\.lineSpacing) private var lineSpacing
    @Environment(\.multilineTextAlignment) private var alignment
    let style: ComputedStyle

    func body(content: Content) -> some View {
        let size = style.fontSize
        let weight = style.fontWeight
        let face = size != nil || weight != nil || style.lineHeight != nil ? FontFace.of(font) : FontFace()
        let points = size.map { CGFloat($0) } ?? face.size ?? 16
        var chosen = font
        if size != nil || weight != nil {
            chosen = Theme.font(points, weight.map(Self.weight) ?? face.weight ?? .regular)
        }
        if style.italic == true { chosen = (chosen ?? Theme.font(points)).italic() }
        var spacing = lineSpacing
        if let height = style.lineHeight {
            let line = height.multiple ? CGFloat(height.value) * points : CGFloat(height.value)
            spacing = max(line - points * 1.2, 0) * Theme.scale
        }
        let lines = style.lineClamp.map { $0 == 0 ? nil : Optional($0) } ?? lineLimit
        let align: TextAlignment
        switch style.textAlign {
        case "leading": align = .leading
        case "center": align = .center
        case "trailing": align = .trailing
        default: align = alignment
        }
        return content
            .font(chosen)
            .lineLimit(lines)
            .lineSpacing(spacing)
            .multilineTextAlignment(align)
            .tracking(CGFloat(style.letterSpacing ?? 0) * Theme.scale)
            .underline(style.underline == true)
            .strikethrough(style.strikethrough == true)
    }

    private static func weight(_ value: Int) -> Theme.Weight {
        switch value {
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        default: return .extrabold
        }
    }
}

/// A font's Inter weight and size in CSS pixels, read from the font, which keeps them private.
private struct FontFace {
    var size: CGFloat?
    var weight: Theme.Weight?

    private static var known: [Font: FontFace] = [:]

    static func of(_ font: Font?) -> FontFace {
        guard let font else { return FontFace() }
        if let face = known[font] { return face }
        var text = ""
        dump(font, to: &text, maxDepth: 12)
        var face = FontFace()
        if let match = text.range(of: #"size: [0-9.]+"#, options: .regularExpression) {
            face.size = Double(text[match].dropFirst(6)).map { CGFloat($0) / Theme.scale }
        }
        if let match = text.range(of: #"Inter-[A-Za-z]+"#, options: .regularExpression) {
            switch text[match] {
            case "Inter-Medium": face.weight = .medium
            case "Inter-SemiBold": face.weight = .semibold
            case "Inter-Bold": face.weight = .bold
            case "Inter-ExtraBold", "Inter-Black": face.weight = .extrabold
            default: face.weight = .regular
            }
        }
        if known.count > 200 { known = [:] }
        known[font] = face
        return face
    }
}

/// A box with each corner rounded as CSS says, a share of the box or CSS pixels.
struct CSSBox: InsettableShape {
    var corners: [CSSRadius]
    var amount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: amount, dy: amount)
        guard box.width > 0, box.height > 0 else { return Path() }
        let side = min(rect.width, rect.height)
        let r = corners.map { corner -> CGFloat in
            let value = corner.percent ? CGFloat(corner.value) * side : CGFloat(corner.value) * Theme.scale
            return min(max(value - amount, 0), min(box.width, box.height) / 2)
        }
        return UnevenRoundedRectangle(cornerRadii: RectangleCornerRadii(topLeading: r[0], bottomLeading: r[3], bottomTrailing: r[2], topTrailing: r[1]),
                                      style: .continuous).path(in: box)
    }

    func inset(by amount: CGFloat) -> CSSBox {
        var box = self
        box.amount += amount
        return box
    }
}

/// The background: its colour, then its gradients over it, the first on top.
private struct CSSFill: View {
    let box: CSSBox
    let color: StyleColor?
    let gradients: [CSSGradient]

    var body: some View {
        ZStack {
            if let color { box.fill(Color(style: color)) }
            ForEach(Array(gradients.reversed().enumerated()), id: \.offset) { _, gradient in
                box.fill(Self.style(gradient))
            }
        }
    }

    private static func style(_ gradient: CSSGradient) -> AnyShapeStyle {
        let stops = gradient.stops.map { Gradient.Stop(color: Color(style: $0.color), location: CGFloat($0.location)) }
        switch gradient.kind {
        case let .linear(start, end):
            return AnyShapeStyle(LinearGradient(stops: stops, startPoint: UnitPoint(x: start.x, y: start.y), endPoint: UnitPoint(x: end.x, y: end.y)))
        case let .radial(center, radius):
            return AnyShapeStyle(EllipticalGradient(stops: stops, center: UnitPoint(x: center.x, y: center.y), startRadiusFraction: 0,
                                                    endRadiusFraction: CGFloat(radius)))
        }
    }
}

/// A large box with a hole in it: what's around a shape, for shadows.
private struct CSSHole: Shape {
    var box: CSSBox
    var offset: CGSize = .zero

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -2000, dy: -2000))
        path.addPath(box.path(in: rect.offsetBy(dx: offset.width, dy: offset.height)))
        return path
    }
}

/// `box-shadow`'s outer shadows: the box, grown by the spread and moved, blurred, and only outside it.
private struct CSSOuterShadows: View {
    let box: CSSBox
    let shadows: [CSSShadow]

    // Shadows are drawn only where there are any: a mask costs a layer of its own.
    var body: some View {
        if !shadows.isEmpty {
            ZStack {
                ForEach(Array(shadows.reversed().enumerated()), id: \.offset) { _, shadow in
                    box.inset(by: -CGFloat(shadow.spread) * Theme.scale)
                        .fill(Color(style: shadow.color))
                        .offset(x: CGFloat(shadow.x) * Theme.scale, y: CGFloat(shadow.y) * Theme.scale)
                        .blur(radius: CGFloat(shadow.blur) / 2 * Theme.scale)
                }
            }
            .mask { CSSHole(box: box).fill(style: FillStyle(eoFill: true)) }
            .allowsHitTesting(false)
        }
    }
}

/// `box-shadow`'s inset shadows: what's around the box, shrunk by the spread and moved, blurred,
/// inside it.
private struct CSSInsetShadows: View {
    let box: CSSBox
    let shadows: [CSSShadow]

    var body: some View {
        if !shadows.isEmpty {
            ZStack {
                ForEach(Array(shadows.reversed().enumerated()), id: \.offset) { _, shadow in
                    CSSHole(box: box.inset(by: CGFloat(shadow.spread) * Theme.scale),
                            offset: CGSize(width: CGFloat(shadow.x) * Theme.scale, height: CGFloat(shadow.y) * Theme.scale))
                        .fill(Color(style: shadow.color), style: FillStyle(eoFill: true))
                        .blur(radius: CGFloat(shadow.blur) / 2 * Theme.scale)
                }
            }
            .clipShape(box)
            .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Names this view as the web app names its element, `data-ui` and the attributes beside it,
    /// so Custom CSS can hide or restyle it. Put it on a text before its own colour, so a `color`
    /// the CSS sets wins.
    func css(_ ui: String, _ attributes: [String: String?] = [:], focused: Bool = false,
             index: Int? = nil, count: Int? = nil, clip: CGFloat? = nil, shape: CGFloat? = nil) -> some View {
        modifier(CSSElement(node: StyleNode(ui: ui, attributes, focused: focused, index: index, count: count), clip: clip, shape: shape))
    }

    /// Names this view where the web app names its element in this place, and leaves it be where
    /// it doesn't. The name mustn't change with focus.
    @ViewBuilder
    func css(ifNamed ui: String?) -> some View {
        if let ui { css(ui) } else { self }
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

/// A control's own text colour, or the `color` Custom CSS gives the element around it, which
/// CSS passes down as a browser does.
private struct CSSTint: ViewModifier {
    @Environment(\.cssStyle) private var css
    let fallback: Color

    func body(content: Content) -> some View {
        content.foregroundStyle(css.color.map { Color(style: $0) } ?? fallback)
    }
}

extension View {
    func cssTint(_ fallback: Color) -> some View {
        modifier(CSSTint(fallback: fallback))
    }
}

/// `data-` states the web app sets only while true: "" when true, left off otherwise.
func cssFlag(_ on: Bool) -> String? { on ? "" : nil }
