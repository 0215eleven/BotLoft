import CryptoKit
import ObjectiveC.runtime
import SwiftUI
import UIKit
import WebKit

/// Web-First native experience shell for AI agents (Hark, Meta Muse, Gemini Web, ChatGPT Dot,
/// Grok, Antigravity, Cue):
/// - Hides iOS WKWebView's keyboard accessory toolbar (`^ v Done`) for native typing feel
/// - Sleek integrated native top bar (with immersive fullscreen toggle) matching page top color
/// - Instant zero-white-flash snapshot placeholder + smart background prewarm (prioritizing Hark)
/// - LRU session pool (up to 4 live WKWebViews) with isolated per-bot cookies & last-URL restore
/// - Conservative per-site CSS polish (`WebSiteProfile`) with instant one-tap toggle fallback
struct StandaloneBotWebView: View {
    @Bindable var store: BotLoftStore
    let botId: String
    let onBack: () -> Void
    var backIcon: String = "chevron.left"
    var onSwitchToNativeDirect: ((PlatformId) -> Void)? = nil

    @State private var confirmDelete = false
    @AppStorage("botloft.webShell.immersive") private var isImmersive = false
    @AppStorage("botloft.webShell.sitePolish") private var sitePolishEnabled = true
    @Environment(\.openURL) private var openURL
    private let theme = ThemeStore.shared

    private var bot: SyncedBot? {
        store.snapshot.bots.first { $0.id == botId }
    }

    private var platform: PlatformId {
        bot?.platformId ?? .hark
    }

    private var profile: WebSiteProfile {
        WebSiteProfile.profile(for: platform)
    }

    private var targetUrl: URL {
        let raw = bot?.standaloneUrl ?? platform.defaultHomeUrl
        return URL(string: raw) ?? profile.homeURL
    }

    /// Kept alive across agent switches and drawer open/close (no reload, no lost state).
    private var session: WebBotSession {
        WebBotSessionPool.shared.session(
            for: botId,
            platform: platform,
            initialUrl: targetUrl,
            sitePolishEnabled: sitePolishEnabled
        )
    }

    var body: some View {
        let session = self.session
        let headerBg = session.topColor ?? ArkTheme.canvas
        let footerBg = session.bottomColor ?? session.topColor ?? ArkTheme.canvas

        // Web agents NEVER draw under the status bar or the home indicator, whatever the page's
        // viewport says: the web view is laid out inside the safe area (no container
        // ignoresSafeArea), and the top / bottom strips are painted in the page's own colours.
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                headerBg
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                footerBg
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                if !isImmersive {
                    webHeaderBar(session: session, backgroundColor: headerBg)
                }

                ZStack(alignment: .top) {
                    WebBotContainer(session: session)
                        .ignoresSafeArea(.keyboard) // WKWebView handles the keyboard itself: no jump.

                    if !session.hasPaintedFirstFrame, let snap = session.cachedSnapshot {
                        Image(uiImage: snap)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }

                    if session.estimatedProgress < 0.999 && session.isLoading {
                        WebLoadingBar(
                            progress: session.estimatedProgress,
                            color: platform.brandColor
                        )
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                    }

                    if let errText = session.loadError {
                        errorView(errText, session: session)
                    }

                    if isImmersive {
                        ImmersiveCornerButton(
                            onTap: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onBack()
                            },
                            menu: { menuItems(session: session) }
                        )
                    }
                }
                .animation(.easeOut(duration: 0.22), value: session.hasPaintedFirstFrame)
            }
        }
        // Measure container insets only (status bar / home indicator), never the keyboard.
        .ignoresSafeArea(.keyboard)
        .onAppear {
            WebBotSessionPool.shared.markActive(botId: botId)
            session.applyAppearance(theme.mode.uiStyle)
            session.setSitePolish(sitePolishEnabled)
            DrawerGestureGate.shared.contentOwnsLeftEdge = session.canGoBack
        }
        .onChange(of: session.canGoBack) { _, canGoBack in
            DrawerGestureGate.shared.contentOwnsLeftEdge = canGoBack
        }
        .onChange(of: theme.mode) { _, newMode in
            WebBotSessionPool.shared.applyAppearance(newMode.uiStyle)
        }
        .onChange(of: sitePolishEnabled) { _, enabled in
            WebBotSessionPool.shared.applySitePolish(enabled)
        }
        .onDisappear {
            DrawerGestureGate.shared.contentOwnsLeftEdge = false
            session.captureSnapshot()
        }
        .confirmationDialog(String(localized: "Remove Standalone Bot?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(String(localized: "Remove and Clear Local Sign-In"), role: .destructive) {
                let idToDelete = botId
                onBack()
                Task {
                    await WebBotSessionPool.shared.deleteStandaloneBot(botId: idToDelete, from: store)
                }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "Removes this standalone bot and its cookies from this device only. The desktop app is unaffected."))
        }
    }

    // MARK: - Native Top Chrome Bar

    private func webHeaderBar(session: WebBotSession, backgroundColor: Color) -> some View {
        let displayTitle = BotDisplayName.dedupe(bot.map { store.displayName(for: $0) } ?? platform.displayName)
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onBack()
                } label: {
                    Image(systemName: backIcon)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Drawer.Open", defaultValue: "Open List"))

                if session.canGoBack {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        session.webView.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Previous Web Page"))
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    session.scrollToTop()
                } label: {
                    HStack(spacing: 6) {
                        PlatformIconView(platform: platform, size: 17)
                        Text(displayTitle)
                            .font(ArkFont.semibold(14))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if session.isLoading {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.75)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    session.openNewChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "WebShell.NewChat", defaultValue: "New Chat"))

                Menu {
                    menuItems(session: session)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 34)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: "WebShell.MoreActions", defaultValue: "More Actions"))
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .background(backgroundColor)

            Rectangle()
                .fill(ArkTheme.hairline.opacity(0.6))
                .frame(height: 0.5)
        }
        .animation(.easeOut(duration: 0.18), value: session.canGoBack)
    }

    @ViewBuilder
    private func menuItems(session: WebBotSession) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            session.openNewChat()
        } label: {
            Label(String(localized: "WebShell.NewChat", defaultValue: "New Chat"), systemImage: "square.and.pencil")
        }

        Button {
            session.reloadOrStop()
        } label: {
            Label(String(localized: "Reload"), systemImage: session.isLoading ? "xmark" : "arrow.clockwise")
        }

        if session.canGoBack {
            Button {
                session.webView.goBack()
            } label: {
                Label(String(localized: "Previous Web Page"), systemImage: "arrow.uturn.backward")
            }
        }

        Divider()

        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isImmersive.toggle()
            }
        } label: {
            Label(
                isImmersive
                    ? String(localized: "WebShell.ShowTopBar", defaultValue: "Show Top Bar")
                    : String(localized: "WebShell.ImmersiveFullscreen", defaultValue: "Hide Top Bar (Fullscreen)"),
                systemImage: isImmersive
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right"
            )
        }

        Button {
            sitePolishEnabled.toggle()
        } label: {
            Label(
                sitePolishEnabled
                    ? String(localized: "WebShell.PolishOn", defaultValue: "Native Polish: On")
                    : String(localized: "WebShell.PolishOff", defaultValue: "Native Polish: Off (Raw Web)"),
                systemImage: sitePolishEnabled ? "sparkles" : "globe"
            )
        }

        if platform.supportsNativeMobileDirect, let onSwitchToNativeDirect {
            Button {
                onSwitchToNativeDirect(platform)
            } label: {
                Label(
                    String(localized: "BotList.Context.SwitchToNativeDirect", defaultValue: "Switch to Native Direct"),
                    systemImage: "bolt.horizontal.fill"
                )
            }
        }

        Button {
            if let url = session.webView.url ?? Optional(targetUrl) { openURL(url) }
        } label: {
            Label(String(localized: "Open in Safari"), systemImage: "safari")
        }

        Divider()

        Button(role: .destructive) {
            confirmDelete = true
        } label: {
            Label(String(localized: "Remove Standalone Bot"), systemImage: "trash")
        }
    }

    private func errorView(_ errText: String, session: WebBotSession) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(String(localized: "Page Could Not Load"))
                .font(ArkFont.semibold(15))
            Text(errText)
                .font(ArkFont.regular(12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 24)
            Button {
                session.loadError = nil
                session.reloadOrStop(forceReload: true)
            } label: {
                Text(String(localized: "Reload"))
                    .font(ArkFont.semibold(13.5))
                    .foregroundStyle(ArkTheme.onInk)
                    .padding(.horizontal, 20)
                    .frame(height: 38)
                    .background(ArkTheme.ink, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ArkBackdrop() }
    }
}

// MARK: - Minimal Immersive Corner Pill (only when user enables Fullscreen)

private struct ImmersiveCornerButton<MenuItems: View>: View {
    let onTap: () -> Void
    @ViewBuilder let menu: () -> MenuItems

    var body: some View {
        HStack {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(ArkTheme.hairline, lineWidth: 0.75))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                .opacity(0.78)
                .contentShape(Circle().inset(by: -6))
                .contextMenu { menu() }
                .onTapGesture(perform: onTap)
                .accessibilityLabel(String(localized: "Drawer.Open", defaultValue: "Open List"))
                .accessibilityAddTraits(.isButton)
            Spacer()
        }
        .padding(.leading, 10)
        .padding(.top, 8)
    }
}

private struct WebLoadingBar: View {
    let progress: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            Capsule()
                .fill(color)
                .frame(width: max(24, geo.size.width * progress), height: 2.5)
                .animation(.easeOut(duration: 0.2), value: progress)
        }
        .frame(height: 2.5)
    }
}

/// Hosts the pooled WKWebView. Re-parenting a live web view does not reload it.
private struct WebBotContainer: UIViewRepresentable {
    let session: WebBotSession

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .clear
        attach(to: host)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        if session.webView.superview !== host { attach(to: host) }
    }

    private func attach(to host: UIView) {
        let wv = session.webView
        wv.removeFromSuperview()
        wv.frame = host.bounds
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(wv)
    }
}

private enum StandaloneWebStoreId {
    static func uuid(for botId: String) -> UUID {
        let digest = SHA256.hash(data: Data("botark.standalone.\(botId)".utf8))
        let bytes = Array(digest.prefix(16))
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5],
            (bytes[6] & 0x0F) | 0x40, bytes[7],
            (bytes[8] & 0x3F) | 0x80, bytes[9],
            bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    static func cacheFilename(for botId: String) -> String {
        let digest = SHA256.hash(data: Data("botloft.snap.\(botId)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }
}

// MARK: - Snapshot & Last-URL Cache

@MainActor
final class WebSnapshotStore {
    static let shared = WebSnapshotStore()

    private let memoryCache = NSCache<NSString, UIImage>()
    private static let lastUrlPrefix = "botloft.webShell.lastUrl."

    private var snapshotDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("BotLoftWebSnapshots", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private init() {
        memoryCache.countLimit = 12
    }

    func snapshot(for botId: String) -> UIImage? {
        if let cached = memoryCache.object(forKey: botId as NSString) {
            return cached
        }
        let url = snapshotDirectory.appendingPathComponent(StandaloneWebStoreId.cacheFilename(for: botId))
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            return nil
        }
        memoryCache.setObject(image, forKey: botId as NSString)
        return image
    }

    func storeSnapshot(_ image: UIImage, for botId: String) {
        memoryCache.setObject(image, forKey: botId as NSString)
        let fileURL = snapshotDirectory.appendingPathComponent(StandaloneWebStoreId.cacheFilename(for: botId))
        let jpegData = image.jpegData(compressionQuality: 0.72)
        guard let jpegData else { return }
        Task.detached(priority: .utility) {
            try? jpegData.write(to: fileURL, options: .atomic)
        }
    }

    func removeSnapshot(for botId: String) {
        memoryCache.removeObject(forKey: botId as NSString)
        let fileURL = snapshotDirectory.appendingPathComponent(StandaloneWebStoreId.cacheFilename(for: botId))
        try? FileManager.default.removeItem(at: fileURL)
    }

    func lastVisitedURL(for botId: String) -> URL? {
        guard let raw = UserDefaults.standard.string(forKey: Self.lastUrlPrefix + botId),
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    func saveLastVisitedURL(_ url: URL, for botId: String) {
        UserDefaults.standard.set(url.absoluteString, forKey: Self.lastUrlPrefix + botId)
    }

    func removeLastVisitedURL(for botId: String) {
        UserDefaults.standard.removeObject(forKey: Self.lastUrlPrefix + botId)
    }
}

// MARK: - Session pool (LRU + Smart Prewarm)

/// Live WKWebView pool with LRU memory protection (max 4 simultaneous WebViews),
/// smart post-launch prewarming (prioritizing Hark), isolated per-bot `WKWebsiteDataStore`,
/// and automatic background snapshotting so switching or relaunching never flashes white.
@MainActor
final class WebBotSessionPool {
    static let shared = WebBotSessionPool()

    private var sessions: [String: WebBotSession] = [:]
    private var accessOrder: [String] = []
    private var activeBotId: String?
    private var roomProtectedBotIds: Set<String> = []
    private var resignObserver: NSObjectProtocol?

    private init() {
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.captureActiveSnapshot()
            }
        }
    }

    func session(
        for botId: String,
        platform: PlatformId = .hark,
        initialUrl: URL,
        sitePolishEnabled: Bool = UserDefaults.standard.object(forKey: "botloft.webShell.sitePolish") as? Bool ?? true
    ) -> WebBotSession {
        if let existing = sessions[botId] {
            touch(botId: botId)
            return existing
        }
        let profile = WebSiteProfile.profile(for: platform)
        let restored = WebSnapshotStore.shared.lastVisitedURL(for: botId)
        let startUrl = (restored != nil && profile.shouldPersistVisitedURL(restored!)) ? restored! : initialUrl
        let s = WebBotSession(
            botId: botId,
            profile: profile,
            initialUrl: startUrl,
            sitePolishEnabled: sitePolishEnabled
        )
        s.applyAppearance(ThemeStore.shared.mode.uiStyle)
        sessions[botId] = s
        touch(botId: botId)
        enforceLRUCap()
        return s
    }

    func markActive(botId: String) {
        activeBotId = botId
        touch(botId: botId)
        enforceLRUCap()
    }

    /// Gently prewarms up to 2 high-priority standalone web bots (prioritizing Hark) after app launch.
    func prewarm(bots: [SyncedBot], activeBotId: String?, lastOpenedBotId: String?) {
        let candidates = WebPoolPlanner.prewarmCandidates(
            bots: bots,
            activeBotId: activeBotId,
            lastOpenedBotId: lastOpenedBotId
        )
        for bot in candidates {
            guard sessions.count < WebPoolPlanner.maxActiveWebViews else { break }
            if sessions[bot.id] != nil { continue }
            let raw = bot.standaloneUrl ?? bot.platformId.defaultHomeUrl
            let url = URL(string: raw) ?? WebSiteProfile.profile(for: bot.platformId).homeURL
            _ = session(for: bot.id, platform: bot.platformId, initialUrl: url)
        }
    }

    func applyAppearance(_ style: UIUserInterfaceStyle) {
        for (_, s) in sessions {
            s.applyAppearance(style)
        }
    }

    func applySitePolish(_ enabled: Bool) {
        for (_, s) in sessions {
            s.setSitePolish(enabled)
        }
    }

    func captureActiveSnapshot() {
        if let activeBotId, let active = sessions[activeBotId] {
            active.captureSnapshot()
        }
    }

    func beginRoomUse(botId: String) {
        roomProtectedBotIds.insert(botId)
        touch(botId: botId)
    }

    func endRoomUse(botId: String) {
        roomProtectedBotIds.remove(botId)
        enforceLRUCap()
    }

    func remove(botId: String) {
        roomProtectedBotIds.remove(botId)
        if let s = sessions.removeValue(forKey: botId) {
            s.tearDown()
        }
        accessOrder.removeAll { $0 == botId }
        if activeBotId == botId { activeBotId = nil }
    }

    /// Shared removal path for standalone web bots (used by both StandaloneBotWebView and BotListView swipe-to-delete):
    /// tears down the pooled WKWebView, wipes its isolated WKWebsiteDataStore cookies/DB, clears snapshot & URL,
    /// and removes it from the store.
    func deleteStandaloneBot(botId: String, from store: BotLoftStore) async {
        remove(botId: botId)
        WebSnapshotStore.shared.removeSnapshot(for: botId)
        WebSnapshotStore.shared.removeLastVisitedURL(for: botId)
        if #available(iOS 17.0, *) {
            let uuid = StandaloneWebStoreId.uuid(for: botId)
            try? await WKWebsiteDataStore.remove(forIdentifier: uuid)
        }
        store.removeStandaloneBot(botId: botId)
    }

    /// "Clear All Data": tears down every pooled web view, removes snapshots and last-visited URLs,
    /// then wipes all per-bot website data stores, including ones orphaned by earlier deletions.
    func purgeAllWebData(botIds: [String]) async {
        for botId in Set(botIds).union(sessions.keys) {
            remove(botId: botId)
            WebSnapshotStore.shared.removeSnapshot(for: botId)
            WebSnapshotStore.shared.removeLastVisitedURL(for: botId)
        }
        for identifier in await WKWebsiteDataStore.allDataStoreIdentifiers {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: identifier)
            } catch {
                // A store still held by a web view cannot be removed yet; empty it instead.
                let dataStore = WKWebsiteDataStore(forIdentifier: identifier)
                await dataStore.removeData(
                    ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                    modifiedSince: .distantPast
                )
            }
        }
    }

    private func touch(botId: String) {
        accessOrder.removeAll { $0 == botId }
        accessOrder.append(botId)
    }

    private func enforceLRUCap() {
        let victims = WebPoolPlanner.lruEvictionIds(
            accessOrder: accessOrder,
            activeBotId: activeBotId
        )
        for victimId in victims where !roomProtectedBotIds.contains(victimId) {
            if let session = sessions.removeValue(forKey: victimId) {
                session.captureSnapshot()
                session.tearDown()
            }
            accessOrder.removeAll { $0 == victimId }
        }
    }
}

@MainActor
@Observable
final class WebBotSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    let botId: String
    let profile: WebSiteProfile
    let webView: WKWebView
    var estimatedProgress: Double = 0
    var isLoading = true
    var hasPaintedFirstFrame = false
    var canGoBack = false
    var loadError: String?
    var cachedSnapshot: UIImage?
    /// The page's theme-color / top background, painted behind the status bar & native header.
    var topColor: Color?
    var bottomColor: Color?

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    private let refresh = UIRefreshControl()
    @ObservationIgnored private var messageProxy: WebMessageProxy?

    init(botId: String, profile: WebSiteProfile, initialUrl: URL, sitePolishEnabled: Bool) {
        self.botId = botId
        self.profile = profile
        self.cachedSnapshot = WebSnapshotStore.shared.snapshot(for: botId)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        if #available(iOS 17.0, *) {
            config.websiteDataStore = WKWebsiteDataStore(forIdentifier: StandaloneWebStoreId.uuid(for: botId))
        } else {
            config.websiteDataStore = .default()
        }
        let controller = WKUserContentController()
        let scriptSource = profile.buildNativeShellScript(sitePolishEnabled: sitePolishEnabled)
        controller.addUserScript(WKUserScript(source: scriptSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController = controller
        webView = NativeShellWebView(frame: .zero, configuration: config)
        super.init()

        let proxy = WebMessageProxy { [weak self] body in self?.handlePageInfo(body) }
        controller.add(proxy, name: "botloftPage")
        messageProxy = proxy

        // Clean Safari iOS User-Agent so Google / Meta / OpenAI / Hark OAuth never blocks sign-in
        webView.customUserAgent =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false               // no white flash: snapshot/backdrop shows until first paint
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .interactive
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.bouncesZoom = false
        webView.navigationDelegate = self
        webView.uiDelegate = self

        WebViewAccessoryRemover.hideInputAccessoryView(on: webView)

        refresh.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.estimatedProgress = wv.estimatedProgress }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isLoading = wv.isLoading
                    if !wv.isLoading { self.refresh.endRefreshing() }
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.themeColor, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.updateColors() }
            }
        ]
        webView.load(URLRequest(url: initialUrl))
    }

    func tearDown() {
        observations.removeAll()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "botloftPage")
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }

    func reloadOrStop(forceReload: Bool = false) {
        if webView.isLoading && !forceReload { webView.stopLoading() } else { webView.reload() }
    }

    func openNewChat() {
        loadError = nil
        webView.load(URLRequest(url: profile.newChatURL))
    }

    func scrollToTop() {
        webView.evaluateJavaScript("window.scrollTo({ top: 0, behavior: 'smooth' });", completionHandler: nil)
    }

    func applyAppearance(_ style: UIUserInterfaceStyle) {
        webView.overrideUserInterfaceStyle = style
        webView.evaluateJavaScript("if (window.__botloftReport) { window.__botloftReport(); }", completionHandler: nil)
    }

    func setSitePolish(_ enabled: Bool) {
        let flag = enabled ? "true" : "false"
        webView.evaluateJavaScript("if (window.__botloftSetPolish) { window.__botloftSetPolish(\(flag)); }", completionHandler: nil)
    }

    func captureSnapshot() {
        guard hasPaintedFirstFrame,
              !webView.isLoading,
              webView.window != nil,
              webView.bounds.width > 40,
              webView.bounds.height > 40 else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(min(webView.bounds.width, 390)))
        let targetId = botId
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let image else { return }
            Task { @MainActor in
                self?.cachedSnapshot = image
                WebSnapshotStore.shared.storeSnapshot(image, for: targetId)
            }
        }
    }

    @objc private func pulledToRefresh() {
        webView.reload()
    }

    private func updateColors() {
        // theme-color wins; otherwise keep the colour the page script sampled at the top edge.
        if let theme = webView.themeColor { topColor = Color(uiColor: theme) }
    }

    private func handlePageInfo(_ body: Any) {
        guard let info = body as? [String: Any] else { return }
        if webView.themeColor == nil, let top = info["top"] as? String, let c = UIColor(cssRGB: top) {
            topColor = Color(uiColor: c)
        }
        if let bottom = info["bottom"] as? String, let c = UIColor(cssRGB: bottom) {
            bottomColor = Color(uiColor: c)
        }
    }

    // MARK: WKNavigationDelegate / WKUIDelegate

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        loadError = nil
        WebViewAccessoryRemover.hideInputAccessoryView(on: webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        WebViewAccessoryRemover.hideInputAccessoryView(on: webView)
        hasPaintedFirstFrame = true
        if let url = webView.url, profile.shouldPersistVisitedURL(url) {
            WebSnapshotStore.shared.saveLastVisitedURL(url, for: botId)
        }
        // Refresh cached snapshot shortly after hydration settles so relaunches stay crisp.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.captureSnapshot()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        loadError = error.localizedDescription
        refresh.endRefreshing()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        loadError = error.localizedDescription
        refresh.endRefreshing()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        hasPaintedFirstFrame = false
        webView.reload()
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

/// The web view is always placed inside the safe area, so it must never report insets of its own
/// to the page (env(safe-area-inset-*) == 0) even if a parent momentarily overlaps the bars.
/// Also strips the iOS browser keyboard accessory toolbar (`^ v Done`).
private final class NativeShellWebView: WKWebView {
    override var safeAreaInsets: UIEdgeInsets { .zero }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            WebViewAccessoryRemover.hideInputAccessoryView(on: self)
        }
    }
}

/// Safely removes WKContentView's default iOS browser keyboard accessory bar (`^ v Done`)
/// by subclassing the content view's class once and returning `nil` for `inputAccessoryView`.
/// Gracefully no-ops if WebKit changes internal view class names.
private enum WebViewAccessoryRemover {
    @MainActor private static var patchedClasses: [ObjectIdentifier: AnyClass] = [:]

    @MainActor
    static func hideInputAccessoryView(on webView: WKWebView) {
        guard let contentView = webView.scrollView.subviews.first(where: {
            String(describing: type(of: $0)).hasPrefix("WKContent")
        }) else { return }

        guard let originalClass: AnyClass = object_getClass(contentView) else { return }
        let className = NSStringFromClass(originalClass)
        if className.hasSuffix("_BotLoftNoAccessory") { return }

        let key = ObjectIdentifier(originalClass)
        let targetClass: AnyClass
        if let existing = patchedClasses[key] {
            targetClass = existing
        } else {
            let subclassName = "\(className)_BotLoftNoAccessory"
            if let existingByName = objc_getClass(subclassName) as? AnyClass {
                patchedClasses[key] = existingByName
                targetClass = existingByName
            } else if let allocated = objc_allocateClassPair(originalClass, subclassName, 0) {
                let nilAccessoryBlock: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
                let imp = imp_implementationWithBlock(nilAccessoryBlock)
                let selector = #selector(getter: UIResponder.inputAccessoryView)
                if let method = class_getInstanceMethod(originalClass, selector),
                   let encoding = method_getTypeEncoding(method) {
                    class_addMethod(allocated, selector, imp, encoding)
                } else {
                    class_addMethod(allocated, selector, imp, "@@:")
                }
                objc_registerClassPair(allocated)
                patchedClasses[key] = allocated
                targetClass = allocated
            } else {
                return
            }
        }
        object_setClass(contentView, targetClass)
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
private final class WebMessageProxy: NSObject, WKScriptMessageHandler {
    let onMessage: (Any) -> Void
    init(onMessage: @escaping (Any) -> Void) { self.onMessage = onMessage }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        onMessage(message.body)
    }
}

private extension UIColor {
    /// Parses `rgb(r, g, b)` / `rgba(r, g, b, a)` from getComputedStyle.
    convenience init?(cssRGB: String) {
        let nums = cssRGB.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard nums.count >= 3 else { return nil }
        let a = nums.count >= 4 ? nums[3] : 1
        guard a > 0.05 else { return nil }
        self.init(red: nums[0] / 255, green: nums[1] / 255, blue: nums[2] / 255, alpha: 1)
    }
}
