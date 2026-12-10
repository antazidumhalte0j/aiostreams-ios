import AVFoundation
import SwiftUI

@main
struct AIOStreamsTVApp: App {
    @StateObject private var session = Session()
    @StateObject private var prefs = Preferences()
    @StateObject private var wash = ArtWash()
    @ObservedObject private var styles = CustomStyles.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        CrashReport.install()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        AppLog.info("app", "started \(AppInfo.version) on \(AppInfo.deviceModel) tvOS \(UIDevice.current.systemVersion)")
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch session.stage {
                case .needsServer: ServersView()
                case .needsSignIn: SignInView()
                case .signedIn:
                    if session.asking { SignInView() } else { MainView() }
                }
            }
            // The web app's theme colours and language, once they've loaded.
            // Custom CSS's colours too.
            .id("\(prefs.themeKey)|\(styles.generation)")
            .modifier(CrashPrompt())
            .environment(\.styleEngine, styles.engine)
            .environment(\.locale, AppLanguage.locale)
            .environment(\.layoutDirection, AppLanguage.rightToLeft ? .rightToLeft : .leftToRight)
            .environmentObject(session)
            .environmentObject(prefs)
            .environmentObject(wash)
            .preferredColorScheme(.dark)
            // Screenshot mode only: the demo server's sign-in.
            .task { await DemoMode.start(session) }
            // From Top Shelf: a title's page, or playing it.
            .onOpenURL { DeepLink.open($0) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { session.left() } else if phase == .active { session.returned() }
                if phase == .active { ScreenFit.apply() }
            }
            .onAppear { ScreenFit.apply() }
            .tint(Theme.ring)
        }
    }
}

/// A message under a screen, for what went wrong.
struct ErrorText: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(Theme.font(Theme.sm))
                .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.45))
                .multilineTextAlignment(.center)
        }
    }
}

/// The sign-in screens' backdrop: the page's black with a faint glow from the top.
struct WelcomeBackground: View {
    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(
                colors: [Color(red: 30 / 255, green: 32 / 255, blue: 70 / 255).opacity(0.8), .clear],
                center: .top,
                startRadius: 0,
                endRadius: Theme.px(620)
            )
        }
        .ignoresSafeArea()
    }
}

/// "Choose a server", as the web app's standalone build asks (app/servers/page.tsx): a card for
/// each server this Apple TV has connected to, with who's signed in there, and one to add another.
/// Holding Select on a card offers signing out of it or removing it.
struct ServersView: View {
    @EnvironmentObject private var session: Session
    @State private var adding = false
    @State private var statuses: [String: Session.Status] = [:]
    @State private var signingOut: SavedServer?
    @State private var removing: SavedServer?
    @FocusState private var focused: String?

    var body: some View {
        ZStack {
            WelcomeBackground()
            if adding || session.servers.isEmpty {
                AddServerForm(onBack: session.servers.isEmpty ? nil : { adding = false })
            } else {
                list
            }
        }
        .foregroundStyle(.white)
        .cssPage("sign-in")
        .css("auth-card", ["data-name": "servers"])
        .alert(L("Sign out"), isPresented: Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
               presenting: signingOut) { server in
            Button(L("Sign out"), role: .destructive) {
                session.signOut(of: server)
                statuses[server.base] = .signedOut
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: { server in
            Text(L("Sign out of %@?", server.title))
        }
        .alert(L("Remove server"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { server in
            Button(L("Remove"), role: .destructive) { session.forget(server) }
            Button(L("Cancel"), role: .cancel) {}
        } message: { server in
            Text(L("Remove %@ from this device? You will need to add it and sign in again.", server.title))
        }
    }

    private static var cardWidth: CGFloat { Theme.px(340) }
    private static var cardHeight: CGFloat { Theme.px(320) }

    private var list: some View {
        VStack(spacing: Theme.px(36)) {
            BrandLogo(height: Theme.px(56))
            Text(L("Choose a server"))
                .font(Theme.font(Theme.xl2, .semibold))
                .foregroundStyle(Theme.gray200)
            // Centred while they fit, scrolling once they don't.
            GeometryReader { space in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.px(28)) {
                        ForEach(session.servers) { server in card(server).css("server") }
                        Button { adding = true } label: { addCard }
                            .buttonStyle(CardStyle(radius: Theme.px(20)))
                    }
                    .padding(.horizontal, Theme.px(80))
                    .padding(.vertical, Theme.px(24))
                    .frame(minWidth: space.size.width)
                    .css("servers")
                }
                .scrollClipDisabled()
            }
            .frame(height: Self.cardHeight + Theme.px(48))
            .focusSection()
            Text(L("Hold Select on a server for its options."))
                .font(Theme.font(Theme.sm))
                .foregroundStyle(Theme.gray500)
        }
        .onAppear {
            // The server last used first, as the web app orders them.
            DispatchQueue.main.async { focused = session.servers.first?.base }
        }
    }

    private func card(_ server: SavedServer) -> some View {
        Button { session.choose(server) } label: {
            VStack(alignment: .leading, spacing: 0) {
                ServerBanner(server: server)
                VStack(alignment: .leading, spacing: Theme.px(6)) {
                    Text(server.title)
                        .font(Theme.font(Theme.lg, .semibold))
                        .lineLimit(1)
                    Text(server.address)
                        .font(Theme.font(Theme.xs))
                        .foregroundStyle(Theme.gray400)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(height: Theme.px(36), alignment: .top)
                    statusLine(server)
                        .font(Theme.font(Theme.sm))
                        .frame(height: Theme.px(28))
                        .padding(.top, Theme.px(6))
                }
                .padding(Theme.px(18))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: Self.cardWidth, height: Self.cardHeight, alignment: .top)
            .background(Color(white: 10 / 255).opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: Theme.px(20), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.px(20), style: .continuous).stroke(.white.opacity(0.1), lineWidth: Theme.px(1)))
        }
        .buttonStyle(CardStyle(radius: Theme.px(20)))
        .focused($focused, equals: server.base)
        .contextMenu {
            if case .signedIn = statuses[server.base] {
                Button(L("Sign out")) { signingOut = server }
            }
            Button(L("Remove"), role: .destructive) { removing = server }
        }
        .task(id: server.base) { statuses[server.base] = await session.check(server) }
    }

    @ViewBuilder
    private func statusLine(_ server: SavedServer) -> some View {
        switch statuses[server.base] {
        case .signedIn(let name)?:
            HStack(spacing: Theme.px(8)) {
                Text(String(name.prefix(1)).uppercased())
                    .font(Theme.font(Theme.xs, .bold))
                    .foregroundStyle(.black.opacity(0.75))
                    .frame(width: Theme.px(26), height: Theme.px(26))
                    .background(Circle().fill(Theme.gray200))
                Text(name).lineLimit(1)
            }
        case .signedOut?:
            Text(L("Signed out")).foregroundStyle(Theme.gray400)
        case .unreachable?:
            HStack(spacing: Theme.px(8)) {
                Circle().fill(Color(red: 0.97, green: 0.44, blue: 0.44)).frame(width: Theme.px(7), height: Theme.px(7))
                Text(L("Can’t reach"))
            }
            .foregroundStyle(Color(red: 0.99, green: 0.65, blue: 0.65))
        case nil:
            ProgressView().scaleEffect(0.6)
        }
    }

    private var addCard: some View {
        VStack(spacing: Theme.px(14)) {
            Image(systemName: "plus")
                .font(.system(size: Theme.px(30), weight: .medium))
                .frame(width: Theme.px(72), height: Theme.px(72))
                .background(Circle().fill(.white.opacity(0.06)))
            Text(L("Add a server"))
                .font(Theme.font(Theme.base))
                .foregroundStyle(Theme.gray300)
        }
        .frame(width: Self.cardWidth, height: Self.cardHeight)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.px(20), style: .continuous)
                .strokeBorder(.white.opacity(0.18), style: StrokeStyle(lineWidth: Theme.px(1.5), dash: [Theme.px(8), Theme.px(6)]))
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.px(20), style: .continuous))
    }
}

/// A server's logo over a blurred copy of itself, or its name's initial without one.
private struct ServerBanner: View {
    let server: SavedServer

    var body: some View {
        ZStack {
            Color.white.opacity(0.03)
            initial
            if let url = server.logoURL {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        ZStack {
                            Color(white: 10 / 255)
                            image.resizable().aspectRatio(contentMode: .fill)
                                .scaleEffect(1.5).blur(radius: Theme.px(40)).opacity(0.5)
                            image.resizable().aspectRatio(contentMode: .fit)
                                .frame(width: Theme.px(84), height: Theme.px(84))
                                .shadow(radius: Theme.px(10))
                        }
                    }
                }
            }
        }
        .frame(height: Theme.px(150))
        .frame(maxWidth: .infinity)
        .clipped()
    }

    private var initial: some View {
        Text(String(server.title.prefix(1)).uppercased())
            .font(Theme.font(40, .bold))
            .foregroundStyle(.black.opacity(0.75))
            .frame(width: Theme.px(84), height: Theme.px(84))
            .background(RoundedRectangle(cornerRadius: Theme.px(18), style: .continuous).fill(Theme.gray200))
            .shadow(radius: Theme.px(10))
    }
}

/// A server's address, checked before it's kept.
struct AddServerForm: View {
    @EnvironmentObject private var session: Session
    /// Back to the servers, where there are some.
    var onBack: (() -> Void)?
    @State private var address = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: Theme.px(24)) {
            BrandLogo(height: Theme.px(64))
            Text(onBack == nil ? L("Connect to your server") : L("Add a server"))
                .font(Theme.font(Theme.xl2, .semibold))
                .foregroundStyle(Theme.gray200)
            Text(L("Use the address from your configure page: Save & Install → Jellyfin apps → Connect. With a share alias it's short, like your-instance/jellyfin/u/alias."))
                .font(Theme.font(Theme.sm))
                .foregroundStyle(Theme.gray400)
                .multilineTextAlignment(.center)
                .frame(maxWidth: Theme.px(560))
            TextField(L("Server address"), text: $address)
                .textContentType(.URL)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(Theme.font(Theme.base))
                .frame(maxWidth: Theme.px(560))
                .onSubmit(connect)
            HStack(spacing: Theme.px(12)) {
                Button(working ? L("Connecting…") : L("Connect"), action: connect)
                    .buttonStyle(PrimaryPillStyle())
                    .disabled(working || address.trimmingCharacters(in: .whitespaces).isEmpty)
                if let onBack {
                    Button(L("Back"), action: onBack).buttonStyle(SecondaryPillStyle())
                }
            }
            ErrorText(text: error)
        }
        .onExitCommand(perform: onBack)
    }

    private func connect() {
        guard !working else { return }
        working = true
        error = nil
        Task {
            do {
                try await session.connect(to: address)
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

/// "Who's watching?", as the web app asks on a TV: the configuration's users, then a password
/// where one is set; or Quick Connect, or a name typed in.
struct SignInView: View {
    private enum Mode: Equatable {
        case pick
        case password(PublicUser)
        case manual
        case quickConnect
    }

    @EnvironmentObject private var session: Session
    @EnvironmentObject private var prefs: Preferences
    @State private var mode: Mode = .pick
    @State private var users: [PublicUser] = []
    /// The profile with focus, which starts on the first (or whoever's watching) once they load.
    @FocusState private var focusedUser: String?
    /// Back pressed once on the picker, which a second press within two seconds follows out.
    @State private var exitArmed = false
    @State private var exitHint: Task<Void, Never>?
    @State private var loaded = false
    @State private var quickConnectEnabled = false
    @State private var code: String?
    @State private var name = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @State private var poll: Task<Void, Never>?

    var body: some View {
        ZStack {
            WelcomeBackground()
            VStack(spacing: Theme.px(28)) {
                BrandLogo(height: Theme.px(64)).css("brand-logo")
                switch mode {
                case .pick: picker
                case .password(let user): passwordForm(user)
                case .manual: manualForm
                case .quickConnect: quickConnectPanel
                }
                ErrorText(text: error)
            }
            .foregroundStyle(.white)
            if exitArmed {
                Text(L("Press Back again to leave"))
                    .font(Theme.font(Theme.base, .medium))
                    .padding(.horizontal, Theme.px(20))
                    .padding(.vertical, Theme.px(12))
                    .background(Capsule().fill(Color(white: 17 / 255).opacity(0.95)))
                    .overlay(Capsule().stroke(.white.opacity(0.1), lineWidth: Theme.px(1)))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, Theme.px(40))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: exitArmed)
        .cssPage("sign-in")
        .task { await load() }
        .onDisappear { poll?.cancel() }
        .onChange(of: mode) { _, mode in
            error = nil
            if mode == .quickConnect { startQuickConnect() } else { poll?.cancel() }
        }
        .onExitCommand(perform: exitAction)
    }

    /// Back: from a form, the list; asked from inside the app, back to it as whoever was watching;
    /// otherwise, with "Prevent accidental exit" on, a first press asks for a second, as the Android
    /// app's picker does. Left to the system, Back leaves the app.
    private var exitAction: (() -> Void)? {
        if mode != .pick { return { mode = .pick } }
        if session.asking { return { session.carryOn() } }
        guard prefs.preventAccidentalExit, !exitArmed else { return nil }
        return {
            exitArmed = true
            exitHint?.cancel()
            exitHint = Task {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { exitArmed = false }
            }
        }
    }

    private var picker: some View {
        VStack(spacing: Theme.px(28)) {
            Text(users.isEmpty && loaded ? L("Sign in") : L("Who's watching?"))
                .font(Theme.font(Theme.xl2, .semibold))
                .foregroundStyle(Theme.gray200)
            if !users.isEmpty {
                // Five to a row, as the web app lays out a long list; past two rows they scroll.
                let rows = stride(from: 0, to: users.count, by: Self.perRow).map {
                    Array(users[$0..<min($0 + Self.perRow, users.count)])
                }
                let grid = VStack(spacing: Theme.px(28)) {
                    ForEach(rows.indices, id: \.self) { row in
                        HStack(spacing: Theme.px(40)) {
                            ForEach(rows[row]) { user in avatarButton(user).css("user-picker-user") }
                        }
                    }
                }
                .padding(.vertical, Theme.px(12))
                .css("user-picker")
                Group {
                    if rows.count > 2 {
                        ScrollView { grid.frame(maxWidth: .infinity) }
                            .scrollClipDisabled()
                            .frame(maxHeight: Theme.px(310))
                    } else {
                        grid
                    }
                }
                .focusSection()
            } else if !loaded {
                ProgressView()
            }
            HStack(spacing: Theme.px(8)) {
                Button(L("Other user")) { name = ""; password = ""; mode = .manual }
                if quickConnectEnabled { Button(L("Quick Connect")) { mode = .quickConnect } }
                Button(L("Change server")) { session.leaveServer() }
            }
            .buttonStyle(SoftPillStyle())
            .css("sign-in-links")
            .padding(.top, Theme.px(8))
            .focusSection()
        }
    }

    private static let perRow = 5

    private func avatarButton(_ user: PublicUser) -> some View {
        Button {
            // Asked who's watching, whoever was carries on as they were.
            if session.asking && user.id == session.userId { session.carryOn(); return }
            name = user.name ?? ""
            password = ""
            // Signed in already: another profile is entered through this session, which needs
            // no password, only a PIN where the profile has one.
            if session.asking { switchProfile(user); return }
            if user.hasPassword == false { signIn() } else { mode = .password(user) }
        } label: {
            UserAvatar(user: user, url: avatarURL(user))
        }
        .buttonStyle(AvatarStyle())
        .focused($focusedUser, equals: user.id)
    }

    private func passwordForm(_ user: PublicUser) -> some View {
        VStack(spacing: Theme.px(20)) {
            UserAvatar(user: user, url: avatarURL(user))
            Text(L("Password for %@", user.name ?? L("this user")))
                .font(Theme.font(Theme.xl, .semibold))
                .foregroundStyle(Theme.gray200)
            Text(L("If the user has a PIN, add it after the password with a /, like password/1234."))
                .font(Theme.font(Theme.sm))
                .foregroundStyle(Theme.gray400)
            SecureField(L("Password"), text: $password)
                .font(Theme.font(Theme.base))
                .frame(maxWidth: Theme.px(440))
                .onSubmit(signIn)
            HStack(spacing: Theme.px(12)) {
                Button(working ? L("Signing in…") : L("Sign in"), action: signIn)
                    .buttonStyle(PrimaryPillStyle())
                    .disabled(working)
                Button(L("Back")) { mode = .pick }.buttonStyle(SecondaryPillStyle())
            }
        }
    }

    private var manualForm: some View {
        VStack(spacing: Theme.px(20)) {
            Text(L("Sign in"))
                .font(Theme.font(Theme.xl2, .semibold))
                .foregroundStyle(Theme.gray200)
            TextField(L("Name"), text: $name)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(Theme.font(Theme.base))
                .frame(maxWidth: Theme.px(440))
            SecureField(L("Password, and /PIN if the user has one"), text: $password)
                .font(Theme.font(Theme.base))
                .frame(maxWidth: Theme.px(440))
                .onSubmit(signIn)
            HStack(spacing: Theme.px(12)) {
                Button(working ? L("Signing in…") : L("Sign in"), action: signIn)
                    .buttonStyle(PrimaryPillStyle())
                    .disabled(working || name.isEmpty)
                Button(L("Back")) { mode = .pick }.buttonStyle(SecondaryPillStyle())
            }
        }
    }

    private var quickConnectPanel: some View {
        VStack(spacing: Theme.px(20)) {
            Text(L("Quick Connect"))
                .font(Theme.font(Theme.xl2, .semibold))
                .foregroundStyle(Theme.gray200)
            if let code {
                Text(code)
                    .css("quick-connect-code")
                    .font(Theme.font(64, .bold))
                    .monospacedDigit()
                    .kerning(Theme.px(8))
            } else {
                ProgressView().frame(height: Theme.px(80))
            }
            Text(L("On your configure page, open Save & Install → Jellyfin apps → Connect, type this code into the Quick Connect box and approve it."))
                .font(Theme.font(Theme.sm))
                .foregroundStyle(Theme.gray400)
                .multilineTextAlignment(.center)
                .frame(maxWidth: Theme.px(560))
            Button(L("Back")) { mode = .pick }.buttonStyle(SoftPillStyle())
        }
    }

    private func avatarURL(_ user: PublicUser) -> URL? {
        guard let client = session.client, let tag = user.primaryImageTag else { return nil }
        return client.url("/Users/\(user.id)/Images/Primary", ["tag": tag, "fillHeight": "240", "quality": "90"])
    }

    private func load() async {
        guard let client = session.client else { return }
        // A picker address lists its users, as a Jellyfin server does.
        users = (try? await client.get("/Users/Public") as [PublicUser]) ?? []
        quickConnectEnabled = (try? await client.get("/QuickConnect/Enabled") as Bool) ?? false
        loaded = true
        if users.isEmpty { mode = quickConnectEnabled ? .quickConnect : .manual; return }
        // The profiles arrive after the buttons beneath them, which focus starts on: move it up.
        let first = users.first(where: { session.asking && $0.id == session.userId }) ?? users.first
        DispatchQueue.main.async { focusedUser = first?.id }
    }

    private func startQuickConnect() {
        guard let client = session.client else { return }
        poll?.cancel()
        code = nil
        poll = Task {
            do {
                let started: QuickConnectState = try await client.post("/QuickConnect/Initiate")
                code = started.code
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(4))
                    let state: QuickConnectState = try await client.get("/QuickConnect/Connect", ["Secret": started.secret])
                    if state.authenticated == true {
                        let result: AuthResult = try await client.post(
                            "/Users/AuthenticateWithQuickConnect",
                            body: ["Secret": started.secret]
                        )
                        session.signIn(result)
                        return
                    }
                }
            } catch is CancellationError {
            } catch {
                // A code lasts a few minutes; a new one replaces it.
                if !Task.isCancelled {
                    AppLog.info("signin", "quick connect: \(error.localizedDescription)")
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled, mode == .quickConnect { startQuickConnect() }
                }
            }
        }
    }

    /// The web app's profile switch: a token for `user` from the session this Apple TV has. A
    /// profile with a PIN refuses it without one, so its form asks, and the form's answer is
    /// tried this way first (`signIn`). A server that can't switch this way leaves the password.
    private func switchProfile(_ user: PublicUser) {
        guard let client = session.client, client.token != nil, !working else {
            mode = .password(user)
            return
        }
        working = true
        error = nil
        Task {
            if let result = await profileToken(client, user.id, pin: nil) {
                session.signIn(result)
            } else {
                mode = .password(user)
            }
            working = false
        }
    }

    private func profileToken(_ client: JellyfinClient, _ userId: String, pin: String?) async -> AuthResult? {
        guard client.token != nil else { return nil }
        var body: [String: Any] = ["UserId": userId]
        if let pin, !pin.isEmpty { body["Pw"] = pin }
        return try? await client.post("/AIOStreams/Token", body: body) as AuthResult
    }

    private func signIn() {
        guard let client = session.client, !working, !name.isEmpty else { return }
        // Asked who's watching while signed in: the PIN through this session first.
        var asked: String?
        if session.asking, case .password(let user) = mode { asked = user.id }
        let switching = asked
        working = true
        error = nil
        Task {
            if let switching, let result = await profileToken(client, switching, pin: password) {
                poll?.cancel()
                session.signIn(result)
                working = false
                return
            }
            do {
                let result: AuthResult = try await client.post(
                    "/Users/AuthenticateByName",
                    body: ["Username": name, "Pw": password]
                )
                poll?.cancel()
                session.signIn(result)
            } catch let failure as JellyfinError where failure.status == 401 {
                error = L("That password doesn't match.")
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

/// A user's picture, or their initial on a colour of their own, with their name under it.
struct UserAvatar: View {
    let user: PublicUser
    let url: URL?

    private static let colours: [Color] = [
        Color(red: 0.76, green: 0.71, blue: 0.89), Color(red: 0.72, green: 0.87, blue: 0.95),
        Color(red: 1.0, green: 0.85, blue: 0.88), Color(red: 0.82, green: 0.95, blue: 0.84),
        Color(red: 0.99, green: 0.89, blue: 0.72),
    ]

    var body: some View {
        VStack(spacing: Theme.px(12)) {
            ZStack {
                Circle().fill(Self.colours[user.id.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.colours.count])
                Text(String((user.name ?? "?").prefix(1)).uppercased())
                    .font(Theme.font(44, .bold))
                    .foregroundStyle(.black.opacity(0.75))
                if let url {
                    AsyncImage(url: url) { phase in
                        if case .success(let image) = phase { image.resizable().aspectRatio(contentMode: .fill) }
                    }
                }
            }
            .frame(width: Theme.px(112), height: Theme.px(112))
            .clipShape(Circle())
            Text(user.name ?? L("User"))
                .font(Theme.font(15))
                .foregroundStyle(Theme.gray200)
        }
    }
}

/// The ring goes round the picture alone, not its name.
private struct AvatarStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AvatarFocus(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct AvatarFocus<Label: View>: View {
        @Environment(\.isFocused) private var focused
        let label: Label
        let pressed: Bool

        var body: some View {
            label
                .overlay(alignment: .top) {
                    if focused {
                        Circle()
                            .stroke(Theme.ring, lineWidth: Theme.ringWidth)
                            .frame(width: Theme.px(112) + 2 * Theme.ringOffset + Theme.ringWidth,
                                   height: Theme.px(112) + 2 * Theme.ringOffset + Theme.ringWidth)
                            .offset(y: -(Theme.ringOffset + Theme.ringWidth / 2))
                    }
                }
                .scaleEffect(focused ? 1.05 : 1)
                .opacity(pressed ? 0.85 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// A link into the app (`aiostreams://item/<id>`, `aiostreams://play/<id>`), from Top Shelf. Kept until
/// the signed-in pages take it, as one can arrive before they're shown.
enum DeepLink {
    static let opened = Notification.Name("aiostreams.deepLink")
    private(set) static var pending: URL?

    static func open(_ url: URL) {
        pending = url
        NotificationCenter.default.post(name: opened, object: nil)
    }

    /// The link waiting, once: whether to play, and the title's id.
    static func take() -> (play: Bool, id: String)? {
        guard let url = pending, url.scheme == "aiostreams", let host = url.host(),
              ["item", "play"].contains(host), let id = url.pathComponents.dropFirst().first else { return nil }
        pending = nil
        return (host == "play", id)
    }
}
