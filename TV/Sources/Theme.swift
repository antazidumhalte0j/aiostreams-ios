import SwiftUI
import UIKit

/// The web app's look (packages/ui/theme.css, packages/web/src/styles.css), at a TV's scale:
/// the web app lays a TV out at 1280 × 720, and tvOS lays out at 1920 × 1080 points,
/// so every size here is the web app's CSS pixels × 1.5.
enum Theme {
    static let scale: CGFloat = 1.5

    /// CSS pixels to points.
    static func px(_ value: CGFloat) -> CGFloat { value * scale }

    /// The docked rail's width, which pages start beside and the hero's art runs under; nothing
    /// with the tabs across the top (Navigation: Top bar).
    /// With the top bar, a margin, so pages line up with its logo rather than meeting the screen's edge.
    static var railInset: CGFloat { UserDefaults.standard.string(forKey: "interface.tvNavigation") == "top" ? px(32) : px(80) }
    /// The tabs' height across the top, which pages start below.
    static var topBarInset: CGFloat { UserDefaults.standard.string(forKey: "interface.tvNavigation") == "top" ? px(64) : 0 }

    // The web app's colours come from its theme variables (packages/ui/theme.css): the Theme
    // settings set them first, and Custom CSS on `:root` over those, as on the web.

    /// The page's colour, `--background`.
    static var background: Color { variable("--background") ?? custom.background ?? Color(red: 7 / 255, green: 7 / 255, blue: 7 / 255) }
    /// `--ring`, brand-400: the one focus mark everywhere, a step lighter than the accent.
    static var ring: Color { variable("--ring") ?? shade("brand", 400, nil) ?? custom.ring ?? Color(red: 159 / 255, green: 146 / 255, blue: 255 / 255) }
    static var brand500: Color { shade("brand", 500, nil) ?? custom.accent ?? Color(red: 97 / 255, green: 82 / 255, blue: 223 / 255) }
    /// `--paper`, menus and dialogs.
    static var paper: Color { variable("--paper") ?? custom.paper ?? gray950 }
    /// `--foreground`, `--muted`, `--border` and `--subtle`.
    static var foreground: Color { variable("--foreground") ?? gray200 }
    static var muted: Color { variable("--muted") ?? Color.white.opacity(0.4) }
    static var border: Color { variable("--border") ?? Color.white.opacity(0.1) }
    static var subtle: Color { variable("--subtle") ?? Color.white.opacity(0.06) }
    /// `--brand`, accent-coloured text.
    static var brand: Color { variable("--brand") ?? shade("brand", 300, nil) ?? custom.brandText ?? Color(red: 199 / 255, green: 194 / 255, blue: 255 / 255) }

    /// The web app's theme colours (Settings > Theme), applied as the app starts and when they change.
    struct Custom: Equatable {
        var accent: Color?
        var ring: Color?
        var background: Color?
        var paper: Color?
        var brandText: Color?
        /// The background's shades, as the web app mixes them from it (utils/palette.ts).
        var grays: [Int: Color] = [:]
    }

    private(set) static var custom = Custom()
    /// The custom properties Custom CSS sets on `:root`, `var()` filled in.
    private(set) static var variables: [String: String] = [:]

    static func apply(variables: [String: String]) { Self.variables = variables }

    /// A colour variable from Custom CSS, where it holds one.
    static func variable(_ name: String) -> Color? {
        variables[name].flatMap(CSSValue.color).map(Color.init(style:))
    }

    /// `--color-gray-…` or `--color-brand-…`, from Custom CSS, else nil.
    private static func shade(_ family: String, _ step: Int, _ fallback: Color?) -> Color? {
        variable("--color-\(family)-\(step)") ?? fallback
    }

    /// Sets the theme from the synced `#rrggbb` colours; nil keeps the default.
    static func apply(accent: String?, background: String?) {
        // The web app takes a colour typed without its #.
        let hex = { (text: String) in JSON.color(text.hasPrefix("#") ? text : "#" + text) }
        let accentColor = accent.flatMap(hex)
        let backgroundColor = background.flatMap(hex)
        var grays: [Int: Color] = [:]
        var paper: Color?
        if let bg = backgroundColor {
            let light = UIColor(red: 248 / 255, green: 250 / 255, blue: 252 / 255, alpha: 1).mixed(with: bg, by: 0.15)
            let tint = UIColor(red: 248 / 255, green: 250 / 255, blue: 252 / 255, alpha: 1).mixed(with: bg, by: 0.7)
            paper = Color(bg.mixed(with: tint, by: 0.03))
            let steps: [(Int, CGFloat, UIColor)] = [
                (950, 0.02, tint), (900, 0.05, tint), (800, 0.1, tint), (700, 0.18, light), (600, 0.32, light),
                (500, 0.48, light), (400, 0.64, light), (300, 0.78, light), (200, 0.88, light), (100, 0.94, light), (50, 0.98, light),
            ]
            for (step, amount, towards) in steps { grays[step] = Color(bg.mixed(with: towards, by: amount)) }
        }
        custom = Custom(
            accent: accentColor.map(Color.init),
            // brand-400 to the accent's 500: a third of the way to white.
            ring: accentColor.map { Color($0.mixed(with: .white, by: 0.35)) },
            background: backgroundColor.map(Color.init),
            paper: paper,
            brandText: accentColor.map { Color($0.mixed(with: .white, by: 0.35)) },
            grays: grays
        )
    }

    private static func gray(_ step: Int, _ white: Double) -> Color {
        shade("gray", step, nil) ?? custom.grays[step] ?? Color(white: white / 255)
    }

    static var gray50: Color { gray(50, 230) }
    static var gray100: Color { gray(100, 225) }
    static var gray200: Color { gray(200, 209) }
    static var gray300: Color { gray(300, 202) }
    static var gray400: Color { gray(400, 143) }
    static var gray500: Color { gray(500, 90) }
    static var gray600: Color { gray(600, 72) }
    static var gray700: Color { gray(700, 54) }
    static var gray800: Color { gray(800, 28) }
    static var gray900: Color { gray(900, 16) }
    static var gray950: Color { gray(950, 11) }
    static let star = Color(red: 250 / 255, green: 204 / 255, blue: 21 / 255)

    /// Focus rings are 3 px on a TV, outside what they ring, 2 px off it.
    static let ringWidth = px(3)
    static let ringOffset = px(2)

    enum Weight { case regular, medium, semibold, bold, extrabold }

    /// Inter, bundled, by PostScript name so each weight resolves exactly; sizes in CSS pixels.
    static func font(_ size: CGFloat, _ weight: Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .regular: name = "Inter-Regular"
        case .medium: name = "Inter-Medium"
        case .semibold: name = "Inter-SemiBold"
        case .bold: name = "Inter-Bold"
        case .extrabold: name = "Inter-ExtraBold"
        }
        return .custom(name, fixedSize: px(size))
    }

    // Tailwind's text sizes, which the web app's components use.
    static let xs: CGFloat = 12
    static let sm: CGFloat = 14
    static let base: CGFloat = 16
    static let lg: CGFloat = 18
    static let xl: CGFloat = 20
    static let xl2: CGFloat = 24
    static let xl3: CGFloat = 30
}

/// Reads focus inside a button style, where only a view can.
struct Focused<Content: View>: View {
    @Environment(\.isFocused) private var focused
    let content: (Bool) -> Content
    var body: some View { content(focused) }
}

/// The web app's ring, round a capsule or any rounded shape, just outside it.
struct FocusRing: ViewModifier {
    let focused: Bool
    var radius: CGFloat? = nil

    func body(content: Content) -> some View {
        content.overlay {
            if focused {
                Group {
                    if let radius {
                        RoundedRectangle(cornerRadius: radius + Theme.ringOffset, style: .continuous)
                            .stroke(Theme.ring, lineWidth: Theme.ringWidth)
                    } else {
                        Capsule().stroke(Theme.ring, lineWidth: Theme.ringWidth)
                    }
                }
                .padding(-(Theme.ringOffset + Theme.ringWidth / 2))
            }
        }
    }
}

extension View {
    func focusRing(_ focused: Bool, radius: CGFloat? = nil) -> some View {
        modifier(FocusRing(focused: focused, radius: radius))
    }
}

/// The white pill a hero's or title's main action is: `Play`, `Resume from …`.
struct PrimaryPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Focused { focused in
            configuration.label
                .font(Theme.font(15, .medium))
                .foregroundStyle(.black)
                .padding(.horizontal, Theme.px(20))
                .frame(height: Theme.px(40))
                .background(Capsule().fill(.white))
                .focusRing(focused)
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// An outlined pill beside the main one: `More info`, `Trailer`.
struct SecondaryPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Focused { focused in
            configuration.label
                .font(Theme.font(15, .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, Theme.px(18))
                .frame(height: Theme.px(40))
                .background(Capsule().fill(focused ? Color.white.opacity(0.12) : Color.black.opacity(0.25)))
                .overlay(Capsule().stroke(Theme.gray700, lineWidth: Theme.px(1)))
                .focusRing(focused)
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// A gray pill for lesser actions: `Other user`, `Quick Connect`.
struct SoftPillStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Focused { focused in
            configuration.label
                .font(Theme.font(15, .medium))
                .foregroundStyle(selected || focused ? .white : Theme.gray200)
                .padding(.horizontal, Theme.px(13))
                .frame(height: Theme.px(32))
                .background(Capsule().fill(selected ? Color.white.opacity(0.18) : Theme.gray800))
                .focusRing(focused)
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// A round outlined icon button, as a title's actions are.
struct CircleIconStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        Focused { focused in
            configuration.label
                .font(.system(size: Theme.px(18), weight: .medium))
                .foregroundStyle(.white)
                .frame(width: Theme.px(40), height: Theme.px(40))
                .background(Circle().fill(active ? Color.white.opacity(0.18) : (focused ? Color.white.opacity(0.12) : Color.white.opacity(0.06))))
                .overlay(Circle().stroke(Theme.gray700, lineWidth: Theme.px(1)))
                .focusRing(focused)
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// A picture that takes focus: the ring goes round it, outside, so none of it is hidden.
struct CardStyle: ButtonStyle {
    var radius: CGFloat = Theme.px(8)

    func makeBody(configuration: Configuration) -> some View {
        Focused { focused in
            configuration.label
                .focusRing(focused, radius: radius)
                .opacity(configuration.isPressed ? 0.85 : 1)
        }
    }
}

/// A row in a list or sheet: a soft fill when focused, ringed.
struct RowStyle: ButtonStyle {
    var radius: CGFloat = Theme.px(12)

    func makeBody(configuration: Configuration) -> some View {
        Focused { focused in
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(focused ? Color.white.opacity(0.08) : Color.white.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: Theme.px(1))
                )
                .focusRing(focused, radius: radius)
                .opacity(configuration.isPressed ? 0.85 : 1)
        }
    }
}

/// Dots between a title's facts: `2025 • ★ 8.3 • Drama, Crime`.
struct MetaLine: View {
    let parts: [AnyView]

    var body: some View {
        HStack(spacing: Theme.px(10)) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    Circle().fill(Theme.gray500).frame(width: Theme.px(4), height: Theme.px(4)).css("meta-separator")
                }
                part
            }
        }
    }
}

/// The AIOStreams mark, white.
struct BrandLogo: View {
    var height: CGFloat = Theme.px(32)

    var body: some View {
        Image("Logo")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(height: height)
    }
}

extension Color {
    /// A colour Custom CSS gave.
    init(style: StyleColor) {
        self.init(.sRGB, red: style.red, green: style.green, blue: style.blue, opacity: style.alpha)
    }
}

private extension UIColor {
    func mixed(with other: UIColor, by share: CGFloat) -> UIColor {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * share, green: g1 + (g2 - g1) * share,
                       blue: b1 + (b2 - b1) * share, alpha: a1 + (a2 - a1) * share)
    }
}


// MARK: - Glass

/// The web app's Glass settings, kept on this Apple TV: what the navigation sits on, and whether
/// panels and cards sit on it too.
enum GlassSetting {
    static let surfaceKey = "theme.glassSurface"
    static let panelsKey = "theme.glassPanels"
    /// Liquid glass is the system's own (tvOS 26 on); before, glass is frosted.
    static var canRefract: Bool {
        if #available(tvOS 26, *) { return true }
        return false
    }
}

/// A surface in the app's colour, or on glass where the Glass settings ask: frosted (a blur of
/// what's behind, tinted with the colour) or liquid (the system's Liquid Glass). `panel` marks a
/// panel or card, which takes glass only with Glass panels on; the navigation takes it from the
/// surface alone. Read straight from the stored settings, so a panel in a sheet follows them too.
struct GlassBackground<S: Shape>: View {
    @AppStorage(GlassSetting.surfaceKey) private var surface = "solid"
    @AppStorage(GlassSetting.panelsKey) private var panels = false
    let shape: S
    let fill: Color
    var panel = false

    var body: some View {
        if surface == "solid" || (panel && !panels) {
            shape.fill(fill)
        } else if surface == "liquid", GlassSetting.canRefract {
            liquid
        } else {
            frosted
        }
    }

    private var frosted: some View {
        shape.fill(.ultraThinMaterial)
            .overlay(shape.fill(fill.opacity(0.35)))
    }

    @ViewBuilder private var liquid: some View {
        if #available(tvOS 26, *) {
            // Darkened a little, as the system's own glass is over bright art, so text reads.
            shape.fill(Color.black.opacity(0.18)).glassEffect(.regular, in: shape)
        } else {
            frosted
        }
    }
}
