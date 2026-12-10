import Foundation

// Checks the TV's Custom CSS engine (TV/Sources/StyleEngine.swift) against what a browser does.
// Build IPA runs it: swiftc TV/Sources/StyleEngine.swift tools/css-tests/main.swift

var failures = 0

func check(_ condition: Bool, _ name: String, line: Int = #line) {
    if condition {
        print("ok   \(name)")
    } else {
        failures += 1
        print("FAIL \(name) (line \(line))")
    }
}

let tvRoot = StyleNode(tag: "html", attributes: ["data-tv": "", "data-nav": "tv-rail", "data-host": "tvos"], classes: ["dark"])

func card(_ attributes: [String: String?] = [:], focused: Bool = false) -> StyleNode {
    StyleNode(ui: "poster-card", attributes, focused: focused)
}

// The docs' examples (packages/docs/content/docs/reference/web-app-css.mdx).
do {
    let engine = StyleEngine(css: """
    /* True black */
    :root {
      --background: #000;
      --paper: #000;
      --color-gray-950: 0 0 0;
      --color-gray-900: 10 10 10;
    }
    [data-ui='poster-card-image'],
    [data-ui='wide-card-image'],
    [data-ui='episode-image'] {
      border-radius: 0.25rem;
    }
    :is([data-ui='poster-card'], [data-ui='wide-card'])[data-watched]
      [data-ui='artwork'] {
      opacity: 0.4;
    }
    [data-ui='poster-card']:is(:hover, :focus-visible) [data-ui='artwork'] {
      transform: none;
    }
    [data-row='upcoming'] {
      display: none;
    }
    [data-ui='poster-card'][data-type="BoxSet"][data-shape="landscape"] [data-ui="poster-card-text"] {
      display: none;
    }
    """, root: tvRoot)
    check(engine.variable("--background") == "#000", "root variable")
    check(CSSValue.color(engine.variable("--color-gray-900") ?? "") == StyleColor(red: 10 / 255, green: 10 / 255, blue: 10 / 255), "R G B variable")
    check(engine.style([card(), StyleNode(ui: "poster-card-image")]).radius == 4, "rem radius in CSS px")
    check(engine.style([card(["data-watched": ""]), StyleNode(ui: "poster-card-image"), StyleNode(ui: "artwork")]).opacity == 0.4, ":is() with a state")
    check(engine.style([card(), StyleNode(ui: "artwork")]).opacity == nil, "unwatched isn't dimmed")
    check(engine.style([card(focused: true), StyleNode(ui: "artwork")]).scale == 1, ":focus-visible follows focus")
    check(engine.style([card(), StyleNode(ui: "artwork")]).scale == nil, "unfocused keeps its zoom")
    check(engine.style([StyleNode(ui: "media-row", ["data-row": "upcoming"])]).hidden, "a row hidden by name")
    check(!engine.style([StyleNode(ui: "media-row", ["data-row": "resume"])]).hidden, "another row stays")
    let boxSet = card(["data-type": "BoxSet", "data-shape": "landscape"])
    check(engine.style([boxSet, StyleNode(ui: "poster-card-text")]).hidden, "collection text hidden")
    check(!engine.style([card(["data-type": "Movie", "data-shape": "poster"]), StyleNode(ui: "poster-card-text")]).hidden, "movie text stays")
}

// The cascade: !important, specificity, then order.
do {
    let engine = StyleEngine(css: """
    [data-ui=hero-title] { color: red; }
    [data-ui=hero-title] { color: blue; }
    [data-ui=hero] [data-ui=hero-title] { opacity: 0.5; }
    [data-ui=hero-title] { opacity: 0.9; }
    [data-ui=hero-title] { display: none !important; }
    [data-ui=hero] [data-ui=hero-title] { display: block; }
    """, root: tvRoot)
    let style = engine.style([StyleNode(ui: "hero"), StyleNode(ui: "hero-title")])
    check(style.color == StyleColor(red: 0, green: 0, blue: 1), "later rule wins a tie")
    check(style.opacity == 0.5, "more specific wins over later")
    check(style.hidden, "!important wins over more specific")
}

// The root's attributes, combinators and pseudo-classes.
do {
    let engine = StyleEngine(css: """
    html[data-tv] [data-ui=a] { display: none; }
    html[data-host='webos'] [data-ui=b] { display: none; }
    html[data-nav='tv-top'] [data-ui=c] { display: none; }
    html.playing [data-ui=d] { display: none; }
    [data-ui=e] > [data-ui=f] { display: none; }
    [data-ui=e] + [data-ui=g] { display: none; }
    [data-ui=h]:not([data-watched]) { display: none; }
    [data-ui=i]:nth-child(2n+1) { display: none; }
    [data-ui=j]:has(img) { display: none; }
    [data-ui=k]::after { display: none; }
    [data-ui^=item-] { opacity: 0.7; }
    [data-name~="two"] { opacity: 0.3; }
    [data-name="ABC" i] { opacity: 0.2; }
    @media (min-width: 1000px) { [data-ui=m] { display: none; } }
    @media (max-width: 640px) { [data-ui=n] { display: none; } }
    @media (width >= 1280px) and (hover: none) { [data-ui=o] { display: none; } }
    @media (prefers-color-scheme: light) { [data-ui=p] { display: none; } }
    @supports (display: grid) { [data-ui=q] { display: none; } }
    @font-face { font-family: X; src: url(x.woff2); }
    @keyframes spin { from { opacity: 0; } to { opacity: 1; } }
    """, root: tvRoot)
    check(engine.style([StyleNode(ui: "a")]).hidden, "html[data-tv]")
    check(!engine.style([StyleNode(ui: "b")]).hidden, "another host")
    check(!engine.style([StyleNode(ui: "c")]).hidden, "the rail, not the top bar")
    check(!engine.style([StyleNode(ui: "d")]).hidden, "not playing")
    var playing = tvRoot
    playing.classes.insert("playing")
    check(engine.style([playing, StyleNode(ui: "d")]).hidden, "html.playing under the player")
    check(engine.style([StyleNode(ui: "e"), StyleNode(ui: "f")]).hidden, "child combinator")
    check(!engine.style([StyleNode(ui: "e"), StyleNode(ui: "x"), StyleNode(ui: "f")]).hidden, "child isn't descendant")
    check(!engine.style([StyleNode(ui: "g")]).hidden, "siblings never match")
    check(engine.style([StyleNode(ui: "h")]).hidden && !engine.style([StyleNode(ui: "h", ["data-watched": ""])]).hidden, ":not()")
    check(engine.style([StyleNode(ui: "i", index: 3, count: 4)]).hidden && !engine.style([StyleNode(ui: "i", index: 2, count: 4)]).hidden, ":nth-child(2n+1)")
    check(!engine.style([StyleNode(ui: "j")]).hidden, ":has() never matches")
    check(!engine.style([StyleNode(ui: "k")]).hidden, "pseudo-elements never match")
    check(engine.style([StyleNode(ui: "item-title")]).opacity == 0.7, "^= prefix")
    check(engine.style([StyleNode(ui: "z", ["data-name": "one two"])]).opacity == 0.3, "~= word")
    check(engine.style([StyleNode(ui: "z", ["data-name": "abc"])]).opacity == 0.2, "i flag")
    check(engine.style([StyleNode(ui: "m")]).hidden, "min-width at 1280")
    check(!engine.style([StyleNode(ui: "n")]).hidden, "max-width at 1280")
    check(engine.style([StyleNode(ui: "o")]).hidden, "range syntax and hover: none")
    check(!engine.style([StyleNode(ui: "p")]).hidden, "dark, not light")
    check(engine.style([StyleNode(ui: "q")]).hidden, "@supports")
}

// var() and values.
do {
    let engine = StyleEngine(css: """
    :root { --accent: 255 0 0; --a: var(--b, 3px); --wash: rgb(var(--accent) / 0.5); }
    [data-ui=a] { color: rgb(var(--accent)); border-radius: var(--a); }
    [data-ui=b] { --local: #00ff00; background-color: var(--local); }
    [data-ui=c] { color: var(--missing, hsl(240 100% 50%)); filter: grayscale(1) brightness(0.5) blur(2px); }
    [data-ui=d] { background: var(--wash); opacity: 40%; transform: scale(1.2); }
    """, root: tvRoot)
    check(engine.style([StyleNode(ui: "a")]).color == StyleColor(red: 1, green: 0, blue: 0), "var() in rgb()")
    check(engine.style([StyleNode(ui: "a")]).radius == 3, "nested var() fallback")
    check(engine.style([StyleNode(ui: "b")]).background == StyleColor(red: 0, green: 1, blue: 0), "an element's own variable")
    let c = engine.style([StyleNode(ui: "c")])
    check(c.color == StyleColor(red: 0, green: 0, blue: 1), "hsl() fallback")
    check(c.filters.map { $0.name } == ["grayscale", "brightness", "blur"] && c.filters[2].amount == 2, "filters")
    let d = engine.style([StyleNode(ui: "d")])
    check(d.background == StyleColor(red: 1, green: 0, blue: 0, alpha: 0.5), "rgb with slash alpha")
    check(d.opacity == 0.4 && d.scale == 1.2, "percent opacity and scale")
}

// Colours.
check(CSSValue.color("#f43f5e") == StyleColor(red: 244 / 255, green: 63 / 255, blue: 94 / 255), "hex")
check(CSSValue.color("#fff8")?.alpha == Double(0x88) / 255, "short hex with alpha")
check(CSSValue.color("rgba(255, 255, 255, 0.1)") == StyleColor(red: 1, green: 1, blue: 1, alpha: 0.1), "rgba commas")
check(CSSValue.color("rebeccapurple") == StyleColor(red: 0x66 / 255, green: 0x33 / 255, blue: 0x99 / 255), "named")
check(CSSValue.color("transparent")?.alpha == 0, "transparent")
check(CSSValue.color("nonsense") == nil, "not a colour")

// What the web app hashes an address's CSS to.
check(CSSValue.textHash("") == "t488bdcb81aee8d83", "textHash empty")
check(CSSValue.textHash(":root { --background: #000; }") == "te6b96cee3d892261", "textHash text")
check(CSSValue.textHash("é😀") == "t82016db748ff104e", "textHash UTF-16")

// CSS nesting, as themes written for the web app use it.
do {
    let css = """
    html[data-tv]{
    [data-ui=poster-card-animated]{display:none!important}
    &[data-nav=tv-top] [data-ui=top-tabs]{opacity:.5}
    }
    :is(html[data-tv],html[data-host=desktop]) [data-ui=item-page]{
    [data-ui=item-poster]{display:none!important}
    >[data-ui=item-body]{opacity:.3}
    }
    [data-ui=a]{color:#f00;[data-ui=b]{opacity:.2}&:focus{color:#0f0}}
    [data-ui=c]{@media (min-width:1000px){[data-ui=d]{display:none}}}
    @media (pointer: fine) and (min-width: 1024px){ html[data-tv]{ [data-ui=e]{display:none} } }
    """
    let engine = StyleEngine(css: css, root: tvRoot)
    check(engine.style([StyleNode(ui: "poster-card-animated")]).hidden, "nested under html[data-tv]")
    check(engine.style([StyleNode(ui: "top-tabs")]).opacity == nil, "& with the root's other nav")
    let top = StyleEngine(css: css, root: StyleNode(tag: "html", attributes: ["data-tv": "", "data-nav": "tv-top"]))
    check(top.style([StyleNode(ui: "top-tabs")]).opacity == 0.5, "& on the root")
    check(engine.style([StyleNode(ui: "item-page"), StyleNode(ui: "x"), StyleNode(ui: "item-poster")]).hidden, "nested descendant")
    check(!engine.style([StyleNode(ui: "item-poster")]).hidden, "nested descendant needs its parent")
    check(engine.style([StyleNode(ui: "item-page"), StyleNode(ui: "item-body")]).opacity == 0.3, "nested child combinator")
    check(engine.style([StyleNode(ui: "item-page"), StyleNode(ui: "x"), StyleNode(ui: "item-body")]).opacity == nil, "nested child is a child")
    check(engine.style([StyleNode(ui: "a")]).color == StyleColor(red: 1, green: 0, blue: 0), "declarations beside nested rules")
    check(engine.style([StyleNode(ui: "a", focused: true)]).color == StyleColor(red: 0, green: 1, blue: 0), "&:focus")
    check(engine.style([StyleNode(ui: "a"), StyleNode(ui: "b")]).opacity == 0.2, "nested rule after a declaration")
    check(engine.style([StyleNode(ui: "c"), StyleNode(ui: "d")]).hidden, "@media inside a rule")
    check(!engine.style([StyleNode(ui: "e")]).hidden, "pointer: fine is not the TV")
}

// Broken CSS doesn't take the rest with it.
do {
    let engine = StyleEngine(css: """
    [data-ui=a { display: none; }
    [data-ui=b] { display: none; }
    """, root: tvRoot)
    check(!engine.style([StyleNode(ui: "a")]).hidden, "bad selector dropped")
    _ = engine.style([StyleNode(ui: "b")])
    check(StyleEngine(css: "{{{ ;;; }").isEmpty, "garbage is empty")
}

print(failures == 0 ? "All CSS checks passed" : "\(failures) CSS check(s) failed")
exit(failures == 0 ? 0 : 1)
