import SwiftUI
import UniformTypeIdentifiers

struct SyncSettingsView: View {
    @Bindable var store: BotLoftStore
    @Binding var showQRScanner: Bool

    @State private var showBundleImporter = false
    @State private var pendingBundleData: Data?
    @State private var pendingBundleName = ""
    @State private var bundleTransferKey = ""
    @State private var showTransferKeyPrompt = false
    @State private var importNotice: String?
    @State private var importError: String?
    @State private var showWipeConfirm = false
    @State private var relayDraft = ""
    @State private var relaySaving = false
    @State private var relayNotice: String?
    @State private var relayError: String?
    @State private var showHarkDirectLogin = false
    @State private var showGeminiWebDirectLogin = false
    @State private var showGeminiOAuthLogin = false
    @State private var showDotDirectLogin = false
    @State private var showMuseDirectLogin = false
    @State private var showDesktopBridgeSection = false
    @State private var headerBottomY: CGFloat = 0
    private let theme = ThemeStore.shared

    init(store: BotLoftStore, showQRScanner: Binding<Bool>) {
        self._store = Bindable(store)
        self._showQRScanner = showQRScanner
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sectionLabel(String(localized: "Appearance"))
                appearanceCard
                if !store.hiddenBots.isEmpty {
                    hiddenBotsCard
                }
                sectionLabel(String(localized: "Settings.DirectAgents.Section", defaultValue: "Direct Agents (On-Device)"))
                    .padding(.top, 2)
                geminiWebDirectCard
                dotDirectCard
                museDirectCard
                harkDirectCard
                roomsExperimentCard
                desktopBridgeDisclosureCard
                footerActions
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .liquidGlassScrollEdge()
        .overlay { ChatEdgeScrims(headerBottomY: headerBottomY, composerTopY: 0) }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text(String(localized: "Settings"))
                    .font(ArkFont.bold(19))
                    .tracking(-0.4)
                Spacer()
                Text(store.pairedDesktop == nil ? "ON-DEVICE" : "SELF-HOSTED")
                    .font(ArkFont.mono(10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .liquidGlassCapsule(interactive: false)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { headerBottomY = $0 }
        }
        .background { ArkBackdrop() }
        .onAppear {
            relayDraft = store.pairedDesktop?.relayUrl ?? ""
            if store.pairedDesktop != nil {
                showDesktopBridgeSection = true
            }
        }
        .onChange(of: store.pairedDesktop?.relayUrl) { _, newValue in
            relayDraft = newValue ?? ""
        }
        .fileImporter(
            isPresented: $showBundleImporter,
            allowedContentTypes: [.data, .json],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .alert(String(localized: "Enter Transfer Key"), isPresented: $showTransferKeyPrompt) {
            TextField(String(localized: "Paste the Key from Desktop"), text: $bundleTransferKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingBundleData = nil
                bundleTransferKey = ""
            }
            Button(String(localized: "Decrypt and Import")) { decryptPendingBundle() }
        } message: {
            Text(pendingBundleName)
        }
        .confirmationDialog(String(localized: "Clear Local Sync Cache and Keys?"), isPresented: $showWipeConfirm, titleVisibility: .visible) {
            Button(String(localized: "Clear All Data"), role: .destructive) { store.wipeAllLocalData() }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .sheet(isPresented: $showHarkDirectLogin) {
            HarkDirectLoginSheet(store: store) {
                showHarkDirectLogin = false
            }
        }
        .sheet(isPresented: $showGeminiWebDirectLogin) {
            GeminiWebDirectLoginSheet(store: store) {
                showGeminiWebDirectLogin = false
            }
        }
        .sheet(isPresented: $showGeminiOAuthLogin) {
            GeminiOAuthLoginSheet(store: store) {
                showGeminiOAuthLogin = false
            }
        }
        .sheet(isPresented: $showDotDirectLogin) {
            DotDirectLoginSheet(store: store) {
                showDotDirectLogin = false
            }
        }
        .sheet(isPresented: $showMuseDirectLogin) {
            MuseDirectLoginSheet(store: store) {
                showMuseDirectLogin = false
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(ArkFont.semibold(11.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)
    }

    // MARK: - Appearance (light / dark / system + color themes)

    private let paletteColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                ForEach(ArkAppearanceMode.allCases) { mode in
                    let active = theme.mode == mode
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.25)) {
                            theme.mode = mode
                        }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 15, weight: .semibold))
                            Text(mode.label)
                                .font(ArkFont.semibold(11.5))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(active ? ArkTheme.accent : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 58)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(active ? ArkTheme.accent.opacity(0.14) : ArkTheme.subtleFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(active ? ArkTheme.accent.opacity(0.45) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }

            Text(String(localized: "Color Theme"))
                .font(ArkFont.semibold(11.5))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: paletteColumns, spacing: 10) {
                ForEach(ArkPalette.all) { palette in
                    paletteSwatch(palette)
                }
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 22)
    }

    private func paletteSwatch(_ palette: ArkPalette) -> some View {
        let active = theme.paletteId == palette.id
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.3)) {
                theme.paletteId = palette.id
            }
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    PaletteSwatchView(palette: palette)
                        .frame(height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    if active {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Color(uiColor: palette.accentUI), in: Circle())
                            .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            active ? Color(uiColor: palette.accentUI) : ArkTheme.hairline,
                            lineWidth: active ? 2 : 0.8
                        )
                )
                Text(palette.name)
                    .font(ArkFont.medium(11.5))
                    .foregroundStyle(active ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(palette.name)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Luminous Liquid Glass Desktop Bridge Hero Card
    private var obsidianBridgeHeroCard: some View {
        ZStack(alignment: .topTrailing) {
            RadialGradient(
                colors: [
                    (store.connectionState.isBridgeConnected ? ArkTheme.emerald : ArkTheme.prismBlue).opacity(0.16),
                    ArkTheme.prismViolet.opacity(0.08),
                    .clear
                ],
                center: .topTrailing,
                startRadius: 4,
                endRadius: 190
            )

            VStack(alignment: .leading, spacing: 14) {
                if let desktop = store.pairedDesktop {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                LivingPulseDot(
                                    color: store.connectionState.isBridgeConnected ? ArkTheme.emerald : .gray,
                                    size: 6.5,
                                    animated: store.connectionState.isBridgeConnected
                                )
                                Text(
                                    store.connectionState.isBridgeConnected
                                        ? (desktop.isRelayActive ? "LIVE · HTTPS RELAY" : "LIVE · LAN")
                                        : "OFFLINE"
                                )
                                    .font(ArkFont.mono(10))
                                    .foregroundStyle(store.connectionState.isBridgeConnected ? ArkTheme.emerald : .secondary)
                            }

                            Text(desktop.hostName)
                                .font(ArkFont.bold(17))
                                .foregroundStyle(.primary)
                                .padding(.top, 2)

                            Text("\(desktop.activeEndpointLabel) · \(desktop.fingerprint)")
                                .font(ArkFont.mono(11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text("\(store.snapshot.bots.count) BOTS")
                            .font(ArkFont.mono(10))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(ArkTheme.subtleFill, in: Capsule())
                    }

                    LiquidGlassContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                Task { await store.reconnectDesktop() }
                            } label: {
                                Label(String(localized: "Reconnect"), systemImage: "arrow.clockwise")
                                    .font(ArkFont.semibold(12.5))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .liquidGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)

                            Button {
                                showQRScanner = true
                            } label: {
                                Label(String(localized: "Scan Again"), systemImage: "qrcode.viewfinder")
                                    .font(ArkFont.semibold(12.5))
                                    .foregroundStyle(ArkTheme.onInk)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(ArkTheme.ink, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                store.unpairDesktop()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(ArkTheme.rose)
                                    .frame(width: 36, height: 36)
                                    .liquidGlassCircle(interactive: true, tint: ArkTheme.rose.opacity(0.18))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Unpair"))
                        }
                    }
                } else {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(localized: "No Desktop Paired"))
                                .font(ArkFont.bold(16))
                                .foregroundStyle(.primary)
                            Text("LAN · Tailscale · HTTPS Relay")
                                .font(ArkFont.mono(11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            showQRScanner = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "qrcode.viewfinder")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text(String(localized: "Scan"))
                                    .font(ArkFont.semibold(12.5))
                            }
                            .foregroundStyle(ArkTheme.onInk)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(ArkTheme.ink, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .liquidGlassCard(cornerRadius: 22)
    }

    private var roomsExperimentCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Settings.Rooms.Section", defaultValue: "Rooms"))
            Toggle(isOn: $store.webRoomMembersEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Settings.Rooms.WebMembers.Title", defaultValue: "Web Sessions in Rooms (Experimental)"))
                        .font(ArkFont.medium(13))
                        .foregroundStyle(.primary)
                    Text(String(localized: "Settings.Rooms.WebMembers.Subtitle", defaultValue: "Off by default, so rooms use direct agents only. Turn on to also add web sessions, which are driven through the page and are less reliable."))
                        .font(ArkFont.regular(11))
                        .foregroundStyle(.secondary)
                }
            }
            .tint(ArkTheme.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var hiddenBotsCard: some View {
        let hidden = store.hiddenBots
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                sectionLabel(String(localized: "Settings.HiddenAgents.Section", defaultValue: "Hidden Agents"))
                Spacer()
                if hidden.count > 1 {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            store.unhideAllBots()
                        }
                    } label: {
                        Text(String(localized: "Settings.HiddenAgents.RestoreAll", defaultValue: "Restore All"))
                            .font(ArkFont.semibold(11.5))
                            .foregroundStyle(ArkTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(hidden.enumerated()), id: \.element.id) { idx, bot in
                    if idx > 0 {
                        Divider().padding(.leading, 54)
                    }
                    let title = BotDisplayName.dedupe(store.displayName(for: bot))
                    HStack(spacing: 10) {
                        BotAvatarView(bot: bot, status: store.status(for: bot), size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(ArkFont.semibold(13.5))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(bot.platformId.displayName)
                                .font(ArkFont.regular(11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                store.unhideBot(botId: bot.id)
                            }
                        } label: {
                            Text(String(localized: "Settings.HiddenAgents.Restore", defaultValue: "Restore"))
                                .font(ArkFont.semibold(12))
                                .foregroundStyle(ArkTheme.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(ArkTheme.accent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                Divider()
                Text(String(localized: "Settings.HiddenAgents.Hint", defaultValue: "Hidden on this iPhone only. Desktop and server data are untouched."))
                    .font(ArkFont.regular(11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
            }
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var harkDirectCard: some View {
        let signedIn = store.isHarkDirectSignedIn
        let expired = store.harkDirectAuthExpired
        let accountLabel = store.harkDirectCredentials?.handle
            ?? store.harkDirectCredentials?.displayName
            ?? "app.hark.com"

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Hark.Direct.SettingsSection", defaultValue: "Hark Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .hark, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "Hark.Direct.CardTitle", defaultValue: "Hark Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(String(localized: "Hark.Direct.Badge", defaultValue: "Direct"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "Hark.Direct.SessionExpired", defaultValue: "Your Hark sign-in expired. Please sign in again.")
                                    : String(localized: "Hark.Direct.NotSignedIn", defaultValue: "Sign in to Hark to chat directly from this iPhone."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                if store.pairedDesktop != nil {
                    Toggle(isOn: $store.preferDirectHark) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Hark.Direct.PreferToggle", defaultValue: "Always Use Mobile Direct"))
                                .font(ArkFont.medium(13))
                                .foregroundStyle(.primary)
                            Text(String(localized: "Hark.Direct.PreferSubtitle", defaultValue: "Automatically used when your computer is offline. Enable to bypass the desktop bridge even when online."))
                                .font(ArkFont.regular(11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(PlatformId.hark.brandColor)
                }

                HStack(spacing: 8) {
                    Button {
                        showHarkDirectLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "Hark.Direct.SignIn", defaultValue: "Sign In to Hark"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.harkDirectCredentials != nil {
                        Button {
                            store.signOutHarkDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var geminiOAuthCard: some View {
        let signedIn = store.isGeminiOAuthSignedIn
        let expired = store.geminiOAuthAuthExpired
        let accountLabel: String = {
            let base = store.geminiOAuthCredentials?.email ?? "accounts.google.com"
            if let proj = store.geminiOAuthCredentials?.gcpProjectId, !proj.isEmpty {
                return "\(base) · \(proj)"
            }
            return base
        }()

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "GeminiOAuth.SettingsSection", defaultValue: "Gemini OAuth Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .geminiOAuth, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "GeminiOAuth.CardTitle", defaultValue: "Gemini OAuth Direct"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text("OAuth")
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "GeminiOAuth.Error.SessionExpired", defaultValue: "Google OAuth authorization expired. Please sign in again.")
                                    : String(localized: "GeminiOAuth.NotSignedIn", defaultValue: "Authorize Google on this iPhone to chat directly via Cloud Code Assist without cookies or a computer."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ArkTheme.amber)
                        .padding(.top, 2)
                    Text(String(
                        localized: "GeminiOAuth.RiskNotice",
                        defaultValue: "Third-party use of this OAuth authorization may cause Gemini CLI / Code Assist access to be suspended. A secondary Google account is recommended."
                    ))
                    .font(ArkFont.regular(11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .background(ArkTheme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(spacing: 8) {
                    Button {
                        showGeminiOAuthLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "GeminiOAuth.SignIn", defaultValue: "Authorize Google"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.geminiOAuthCredentials != nil {
                        Button {
                            store.signOutGeminiOAuth()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var geminiWebDirectCard: some View {
        let signedIn = store.isGeminiWebDirectSignedIn
        let expired = store.geminiWebDirectAuthExpired
        let accountLabel: String = {
            let base = store.geminiWebDirectCredentials?.email
                ?? store.geminiWebDirectCredentials?.displayName
                ?? "gemini.google.com"
            if let plan = store.geminiWebDirectCredentials?.planDisplayName, !plan.isEmpty {
                return "\(base) · \(plan)"
            }
            return base
        }()

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "GeminiWeb.Direct.SettingsSection", defaultValue: "Gemini Web Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .geminiWeb, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "GeminiWeb.Direct.CardTitle", defaultValue: "Gemini Web Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(String(localized: "Hark.Direct.Badge", defaultValue: "Direct"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "GeminiWeb.Direct.SessionExpired", defaultValue: "Your Gemini Web sign-in expired. Please sign in again.")
                                    : String(localized: "GeminiWeb.Direct.NotSignedIn", defaultValue: "Sign in to Gemini Web to chat directly from this iPhone."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                if store.pairedDesktop != nil {
                    Toggle(isOn: $store.preferDirectGeminiWeb) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Hark.Direct.PreferToggle", defaultValue: "Always Use Mobile Direct"))
                                .font(ArkFont.medium(13))
                                .foregroundStyle(.primary)
                            Text(String(localized: "Hark.Direct.PreferSubtitle", defaultValue: "Automatically used when your computer is offline. Enable to bypass the desktop bridge even when online."))
                                .font(ArkFont.regular(11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(PlatformId.geminiWeb.brandColor)
                }

                HStack(spacing: 8) {
                    Button {
                        showGeminiWebDirectLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "GeminiWeb.Direct.SignIn", defaultValue: "Sign In to Gemini Web"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.geminiWebDirectCredentials != nil {
                        Button {
                            store.signOutGeminiWebDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var dotDirectCard: some View {
        let signedIn = store.isDotDirectSignedIn
        let expired = store.dotDirectAuthExpired
        let accountLabel: String = {
            let base = store.dotDirectCredentials?.email
                ?? store.dotDirectCredentials?.displayName
                ?? "chatgpt.com/dots"
            if let plan = store.dotDirectCredentials?.planType, !plan.isEmpty {
                return "\(base) · \(plan.uppercased())"
            }
            return base
        }()

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Dot.Direct.SettingsSection", defaultValue: "ChatGPT Dot Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .dot, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "Dot.Direct.CardTitle", defaultValue: "ChatGPT Dot Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(
                                    (store.dotDirectCredentials?.isOAuthSession == true)
                                        ? "OAuth"
                                        : String(localized: "Hark.Direct.Badge", defaultValue: "Direct")
                                )
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "Dot.Direct.SessionExpired", defaultValue: "Your ChatGPT Dot sign-in expired. Please sign in again.")
                                    : String(localized: "Dot.Direct.NotSignedIn", defaultValue: "Sign in to ChatGPT Dot to chat directly from this iPhone."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                if signedIn {
                    dotQuotaBlock
                }

                if store.pairedDesktop != nil {
                    Toggle(isOn: $store.preferDirectDot) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Hark.Direct.PreferToggle", defaultValue: "Always Use Mobile Direct"))
                                .font(ArkFont.medium(13))
                                .foregroundStyle(.primary)
                            Text(String(localized: "Hark.Direct.PreferSubtitle", defaultValue: "Automatically used when your computer is offline. Enable to bypass the desktop bridge even when online."))
                                .font(ArkFont.regular(11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(PlatformId.dot.brandColor)
                }

                HStack(spacing: 8) {
                    Button {
                        showDotDirectLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "Dot.Direct.SignIn", defaultValue: "Sign In to ChatGPT Dot"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.dotDirectCredentials != nil {
                        Button {
                            store.signOutDotDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
            .task(id: signedIn) {
                if signedIn {
                    await store.refreshDotQuota()
                }
            }
        }
    }

    private var dotQuotaBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(String(localized: "Dot.Quota.SectionTitle", defaultValue: "Usage & Quota"))
                    .font(ArkFont.semibold(11.5))
                    .foregroundStyle(.secondary)
                if let summary = store.dotQuota?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(ArkFont.mono(10.5))
                        .foregroundStyle(store.dotQuota?.isRateLimited == true ? ArkTheme.rose : .primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    Task { await store.refreshDotQuota(force: true) }
                } label: {
                    if store.dotQuotaLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(store.dotQuotaLoading)
            }

            if let quota = store.dotQuota {
                if let primary = quota.primaryWindow {
                    dotQuotaWindowRow(window: primary)
                }
                if let secondary = quota.secondaryWindow {
                    dotQuotaWindowRow(window: secondary)
                }
                if quota.creditsUnlimited {
                    Text(String(localized: "Dot.Quota.CreditsUnlimited", defaultValue: "Credits: Unlimited"))
                        .font(ArkFont.regular(11))
                        .foregroundStyle(ArkTheme.emerald)
                } else if let balance = quota.creditsBalance,
                          quota.hasCredits || (balance != "0" && balance != "0.00") {
                    Text("\(String(localized: "Dot.Quota.CreditsBalance", defaultValue: "Credits")): \(balance)")
                        .font(ArkFont.regular(11))
                        .foregroundStyle(.secondary)
                }
            } else if let err = store.dotQuotaError, !err.isEmpty {
                Text(err)
                    .font(ArkFont.regular(11))
                    .foregroundStyle(ArkTheme.amber)
                    .lineLimit(2)
            } else if store.dotQuotaLoading {
                Text(String(localized: "Dot.Quota.Loading", defaultValue: "Syncing Dot quota…"))
                    .font(ArkFont.regular(11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func dotQuotaWindowRow(window: DotQuotaWindow) -> some View {
        let clamped = min(100, max(0, window.usedPercent))
        let barColor: Color = clamped >= 95 ? ArkTheme.rose : (clamped >= 75 ? ArkTheme.amber : PlatformId.dot.brandColor)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(window.label)
                    .font(ArkFont.medium(11))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if let reset = window.resetText, !reset.isEmpty {
                    Text("\(String(localized: "Dot.Quota.ResetsIn", defaultValue: "Resets")) \(reset)")
                        .font(ArkFont.regular(10.5))
                        .foregroundStyle(.secondary)
                }
                Text("\(clamped)%")
                    .font(ArkFont.mono(10.5))
                    .foregroundStyle(barColor)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * CGFloat(clamped) / 100.0))
                }
            }
            .frame(height: 5)
        }
    }

    private var museDirectCard: some View {
        let signedIn = store.isMuseDirectSignedIn
        let expired = store.museDirectAuthExpired
        let accountLabel: String = {
            if let name = store.museDirectCredentials?.displayName, !name.isEmpty {
                return "\(name) · muse.ai"
            }
            if let vid = store.museDirectCredentials?.viewerId, !vid.isEmpty {
                return "muse.ai · \(vid.prefix(10))"
            }
            return "muse.ai"
        }()

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Muse.Direct.SettingsSection", defaultValue: "Meta Muse Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .metaMuse, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "Muse.Direct.CardTitle", defaultValue: "Meta Muse Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(String(localized: "Hark.Direct.Badge", defaultValue: "Direct"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "Muse.Direct.SessionExpired", defaultValue: "Your Meta Muse sign-in expired. Please sign in again.")
                                    : String(localized: "Muse.Direct.NotSignedIn", defaultValue: "Sign in to Meta Muse to chat directly from this iPhone."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                if store.pairedDesktop != nil {
                    Toggle(isOn: $store.preferDirectMuse) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Hark.Direct.PreferToggle", defaultValue: "Always Use Mobile Direct"))
                                .font(ArkFont.medium(13))
                                .foregroundStyle(.primary)
                            Text(String(localized: "Hark.Direct.PreferSubtitle", defaultValue: "Automatically used when your computer is offline. Enable to bypass the desktop bridge even when online."))
                                .font(ArkFont.regular(11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(PlatformId.metaMuse.brandColor)
                }

                HStack(spacing: 8) {
                    Button {
                        showMuseDirectLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "Muse.Direct.SignIn", defaultValue: "Sign In to Meta Muse"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.museDirectCredentials != nil {
                        Button {
                            store.signOutMuseDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var desktopBridgeDisclosureCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    showDesktopBridgeSection.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(String(localized: "Settings.DesktopBridge.Title", defaultValue: "Desktop Bridge (Optional)"))
                            .font(ArkFont.semibold(13.5))
                            .foregroundStyle(.primary)
                        Text(
                            store.pairedDesktop != nil
                                ? (store.pairedDesktop?.hostName ?? "")
                                : String(localized: "Settings.DesktopBridge.Subtitle", defaultValue: "Not required. Expand only if you want to pair with BotLoft Desktop.")
                        )
                        .font(ArkFont.regular(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: showDesktopBridgeSection ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .liquidGlassCard(cornerRadius: 18)
            }
            .buttonStyle(.plain)

            if showDesktopBridgeSection {
                obsidianBridgeHeroCard
                if store.pairedDesktop != nil {
                    relaySettingsCard
                }
                offlineBundleCard
            }
        }
    }

    private var offlineBundleCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Offline Sync Bundle"))

            VStack(spacing: 0) {
                Button {
                    showBundleImporter = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 30, height: 30)
                            .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text(String(localized: "Import Encrypted .botloft-sync Bundle"))
                            .font(ArkFont.medium(13.5))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("AirDrop")
                            .font(ArkFont.mono(10.5))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                }
                .buttonStyle(.plain)

                if let importNotice {
                    Divider().padding(.leading, 14)
                    Label(importNotice, systemImage: "checkmark.circle.fill")
                        .font(ArkFont.medium(12))
                        .foregroundStyle(ArkTheme.emerald)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                if let importError {
                    Divider().padding(.leading, 14)
                    Label(importError, systemImage: "exclamationmark.triangle.fill")
                        .font(ArkFont.medium(12))
                        .foregroundStyle(ArkTheme.rose)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
            }
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var relaySettingsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Public HTTPS Relay"))

            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "Used automatically on 4G/5G when your phone leaves the desktop Wi-Fi. LAN is always tried first."))
                    .font(ArkFont.regular(12))
                    .foregroundStyle(.secondary)

                TextField("https://botloft.example.com", text: $relayDraft)
                    .font(ArkFont.mono(12.5))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                HStack(spacing: 8) {
                    Button {
                        Task { await saveRelayUrl(relayDraft) }
                    } label: {
                        HStack(spacing: 6) {
                            if relaySaving {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(String(localized: "Save Relay"))
                                .font(ArkFont.semibold(12.5))
                        }
                        .foregroundStyle(ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(ArkTheme.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(relaySaving)

                    if store.pairedDesktop?.relayUrl != nil || !relayDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            relayDraft = ""
                            Task { await saveRelayUrl("") }
                        } label: {
                            Text(String(localized: "Clear"))
                                .font(ArkFont.medium(12.5))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.subtleFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(relaySaving)
                    }
                }

                if let relayNotice {
                    Label(relayNotice, systemImage: "checkmark.circle.fill")
                        .font(ArkFont.medium(12))
                        .foregroundStyle(ArkTheme.emerald)
                }
                if let relayError {
                    Label(relayError, systemImage: "exclamationmark.triangle.fill")
                        .font(ArkFont.medium(12))
                        .foregroundStyle(ArkTheme.rose)
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var footerActions: some View {
        VStack(spacing: 12) {
            Button {
                showWipeConfirm = true
            } label: {
                Text(String(localized: "Clear Local Cache and Keys"))
                    .font(ArkFont.medium(12.5))
                    .foregroundStyle(ArkTheme.rose)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .liquidGlassCard(cornerRadius: 16)
            }
            .buttonStyle(.plain)

            Text("AES-256-GCM · Keychain · Direct or Self-Hosted Relay")
                .font(ArkFont.mono(10))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
        .padding(.top, 2)
    }

    private func saveRelayUrl(_ value: String) async {
        relaySaving = true
        relayNotice = nil
        relayError = nil
        defer { relaySaving = false }
        do {
            try await store.updateRelayUrl(value)
            relayDraft = store.pairedDesktop?.relayUrl ?? ""
            relayNotice = relayDraft.isEmpty
                ? String(localized: "Relay cleared")
                : String(localized: "Relay saved")
        } catch {
            relayError = error.localizedDescription
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        importNotice = nil
        importError = nil
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                pendingBundleData = try Data(contentsOf: url)
                pendingBundleName = url.lastPathComponent
                bundleTransferKey = ""
                showTransferKeyPrompt = true
            } catch {
                importError = error.localizedDescription
            }
        case .failure(let error):
            importError = error.localizedDescription
        }
    }

    private func decryptPendingBundle() {
        guard let data = pendingBundleData else { return }
        do {
            try store.importOfflineBundle(fileData: data, transferKey: bundleTransferKey)
            importNotice = String.localizedStringWithFormat(String(localized: "Agents Imported: %lld"), store.snapshot.bots.count)
            importError = nil
        } catch {
            importError = String(localized: "Incorrect Key or Damaged File")
        }
        pendingBundleData = nil
        bundleTransferKey = ""
    }
}


/// Miniature of a color theme: its ambient glows over the canvas, with an accent gradient chip.
private struct PaletteSwatchView: View {
    let palette: ArkPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        ZStack(alignment: .bottomTrailing) {
            ArkTheme.canvas
            RadialGradient(colors: [palette.glow(0, dark: dark), palette.glow(0, dark: dark).opacity(0)], center: .topLeading, startRadius: 0, endRadius: 70)
            RadialGradient(colors: [palette.glow(1, dark: dark), palette.glow(1, dark: dark).opacity(0)], center: .topTrailing, startRadius: 0, endRadius: 60)
            RadialGradient(colors: [palette.glow(2, dark: dark), palette.glow(2, dark: dark).opacity(0)], center: .bottomLeading, startRadius: 0, endRadius: 60)
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [Color(uiColor: palette.accentUI), Color(uiColor: palette.accent2UI)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 30, height: 10)
                .padding(8)
        }
    }
}
