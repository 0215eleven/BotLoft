import CryptoKit
import SwiftUI
import WebKit

/// Full-featured standalone in-app session for web-native AI agents (Antigravity, Meta Muse,
/// ChatGPT Dot, Hark, Grok) with per-bot isolated cookie storage (`WKWebsiteDataStore(forIdentifier:)`
/// on iOS 17+), clean Safari iOS UA for Google/Meta OAuth, and BotLoft's signature chrome.
struct StandaloneBotWebView: View {
    @Bindable var store: BotLoftStore
    let botId: String
    let onBack: () -> Void
    var backIcon: String = "chevron.left"

    @State private var confirmDelete = false
    @State private var safeInsets = EdgeInsets()
    @Environment(\.openURL) private var openURL

    private var bot: SyncedBot? {
        store.snapshot.bots.first { $0.id == botId }
    }

    private var targetUrl: URL {
        let raw = bot?.standaloneUrl ?? bot?.platformId.defaultHomeUrl ?? "https://antigravity.google.com"
        return URL(string: raw) ?? URL(string: "https://antigravity.google.com")!
    }

    /// Kept alive across agent switches and drawer open/close (no reload, no lost state).
    private var session: WebBotSession {
        WebBotSessionPool.shared.session(for: botId, initialUrl: targetUrl)
    }

    var body: some View {
        let session = self.session
        // Pages that declare `viewport-fit=cover` lay themselves out around the notch / home
        // indicator with env(safe-area-inset-*): give them the whole screen. Others get the
        // safe-area strips painted in the page's own top / bottom colour instead of a band.
        let cover = session.pageHandlesSafeArea
        ZStack(alignment: .top) {
            (session.topColor ?? ArkTheme.canvas)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                Color.clear.frame(height: cover ? 0 : safeInsets.top)
                WebBotContainer(session: session)
                Color.clear.frame(height: cover ? 0 : safeInsets.bottom)
                    .background((session.bottomColor ?? session.topColor ?? ArkTheme.canvas))
            }
            .ignoresSafeArea(.container)
            .ignoresSafeArea(.keyboard) // WKWebView handles the keyboard itself: no jump.

            if session.estimatedProgress < 0.999 && session.isLoading {
                WebLoadingBar(progress: session.estimatedProgress, color: bot?.platformId.brandColor ?? ArkTheme.accent)
                    .padding(.top, cover ? safeInsets.top : 0)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
            }

            if let errText = session.loadError {
                errorView(errText, session: session)
            }

            FloatingDrawerButton(
                safeInsets: safeInsets,
                onTap: onBack,
                menu: { menuItems(session: session) }
            )
        }
        // Measure container insets only (status bar / home indicator), never the keyboard.
        .ignoresSafeArea(.keyboard)
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeInsets = $0 }
        .onAppear { DrawerGestureGate.shared.contentOwnsLeftEdge = session.canGoBack }
        .onChange(of: session.canGoBack) { _, canGoBack in
            DrawerGestureGate.shared.contentOwnsLeftEdge = canGoBack
        }
        .onDisappear { DrawerGestureGate.shared.contentOwnsLeftEdge = false }
        .confirmationDialog(String(localized: "Remove Standalone Bot?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(String(localized: "Remove and Clear Local Sign-In"), role: .destructive) {
                let idToDelete = botId
                onBack()
                Task {
                    WebBotSessionPool.shared.remove(botId: idToDelete)
                    if #available(iOS 17.0, *) {
                        let uuid = StandaloneWebStoreId.uuid(for: idToDelete)
                        try? await WKWebsiteDataStore.remove(forIdentifier: uuid)
                    }
                    store.removeStandaloneBot(botId: idToDelete)
                }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "Removes this standalone bot and its cookies from this device only. The desktop app is unaffected."))
        }
    }

    @ViewBuilder
    private func menuItems(session: WebBotSession) -> some View {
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

// MARK: - Floating drawer button

/// The only BotLoft chrome over a web agent: a small glass ☰ that opens the drawer. Long-press for
/// Reload / Back / Safari / Remove. Drag it anywhere; it snaps to the nearer side edge so it never
/// sits on the page's own top-left control. Position is remembered.
private struct FloatingDrawerButton<MenuItems: View>: View {
    let safeInsets: EdgeInsets
    let onTap: () -> Void
    @ViewBuilder let menu: () -> MenuItems

    @AppStorage("botloft.webFab.side") private var onRight = false
    @AppStorage("botloft.webFab.y") private var storedY: Double = 0.24
    @State private var drag: CGSize = .zero
    @State private var dragging = false
    private let size: CGFloat = 36

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let minY = safeInsets.top + 52           // below the page's own top bar
            let maxY = h - safeInsets.bottom - 90    // above composer / home indicator
            let baseX = onRight ? w - size / 2 - 4 : size / 2 + 4
            let baseY = min(max(h * storedY, minY), max(minY, maxY))
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(ArkTheme.hairline, lineWidth: 0.8))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
                .opacity(dragging ? 1 : 0.82)
                .contentShape(Circle().inset(by: -6))
                .contextMenu { menu() }
                .onTapGesture(perform: onTap)
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { v in dragging = true; drag = v.translation }
                        .onEnded { v in
                            let endX = baseX + v.translation.width + (v.predictedEndTranslation.width - v.translation.width) * 0.3
                            let endY = min(max(baseY + v.translation.height, minY), max(minY, maxY))
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                onRight = endX > w / 2
                                storedY = Double(endY / max(h, 1))
                                drag = .zero
                                dragging = false
                            }
                        }
                )
                .position(x: baseX + drag.width, y: baseY + drag.height)
                .accessibilityLabel(String(localized: "Drawer.Open", defaultValue: "Open List"))
                .accessibilityAddTraits(.isButton)
        }
        .ignoresSafeArea()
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
}

// MARK: - Session pool

/// One live WKWebView per web agent for the app's lifetime. Each keeps its own persistent,
/// per-bot `WKWebsiteDataStore` (sign-ins survive relaunch and stay isolated between agents).
/// `WKProcessPool` sharing is a no-op since iOS 15, so it isn't configured.
@MainActor
final class WebBotSessionPool {
    static let shared = WebBotSessionPool()
    private var sessions: [String: WebBotSession] = [:]

    func session(for botId: String, initialUrl: URL) -> WebBotSession {
        if let s = sessions[botId] { return s }
        let s = WebBotSession(botId: botId, initialUrl: initialUrl)
        sessions[botId] = s
        return s
    }

    func remove(botId: String) {
        sessions.removeValue(forKey: botId)?.tearDown()
    }
}

@MainActor
@Observable
final class WebBotSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    let botId: String
    let webView: WKWebView
    var estimatedProgress: Double = 0
    var isLoading = true
    var canGoBack = false
    var loadError: String?
    /// The page's theme-color / top background, painted behind the status bar.
    var topColor: Color?
    var bottomColor: Color?
    /// Full-screen (under the status bar) only when the page really lays itself out around the
    /// notch: it declared `viewport-fit=cover` AND its CSS uses env(safe-area-inset-top) AND, once
    /// full-screen, WebKit actually reports a non-zero top inset to it. Anything else (e.g. a page
    /// that declares cover but never pads its header) starts below the status bar. Default: below.
    var pageHandlesSafeArea = false
    /// Sticky per session: full-screen was tried and env(safe-area-inset-top) came back 0.
    @ObservationIgnored private var envInsetBroken = false

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    private let refresh = UIRefreshControl()
    @ObservationIgnored private var messageProxy: WebMessageProxy?

    init(botId: String, initialUrl: URL) {
        self.botId = botId
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        if #available(iOS 17.0, *) {
            config.websiteDataStore = WKWebsiteDataStore(forIdentifier: StandaloneWebStoreId.uuid(for: botId))
        } else {
            config.websiteDataStore = .default()
        }
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: WebBotSession.nativeFeelScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController = controller
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        let proxy = WebMessageProxy { [weak self] body in self?.handlePageInfo(body) }
        controller.add(proxy, name: "botloftPage")
        messageProxy = proxy

        // Clean Safari iOS User-Agent so Google / Meta / OpenAI OAuth never blocks sign-in
        webView.customUserAgent =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false               // no white flash: the backdrop shows until first paint
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .interactive
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.bouncesZoom = false
        webView.navigationDelegate = self
        webView.uiDelegate = self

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
            webView.observe(\.themeColor, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.updateColors() }
            },
            webView.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.updateColors() }
            }
        ]
        webView.load(URLRequest(url: initialUrl))
    }

    func tearDown() {
        observations.removeAll()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "botloftPage")
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    func reloadOrStop(forceReload: Bool = false) {
        if webView.isLoading && !forceReload { webView.stopLoading() } else { webView.reload() }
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
        let declared = (info["cover"] as? Bool) ?? false
        let usesEnvTop = (info["usesSafeTop"] as? Bool) ?? false
        let envTop = (info["envTop"] as? Double) ?? 0
        if pageHandlesSafeArea && envTop < 1 { envInsetBroken = true }
        let wantsCover = declared && usesEnvTop && !envInsetBroken
        if wantsCover != pageHandlesSafeArea {
            pageHandlesSafeArea = wantsCover
            if wantsCover {
                // Re-check once the web view spans the status bar: if WebKit still reports a 0
                // top inset the page would draw under the clock, so fall back for good.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.webView.evaluateJavaScript("window.__botloftReport && window.__botloftReport()")
                }
            }
        }
        if webView.themeColor == nil, let top = info["top"] as? String, let c = UIColor(cssRGB: top) {
            topColor = Color(uiColor: c)
        }
        if let bottom = info["bottom"] as? String, let c = UIColor(cssRGB: bottom) {
            bottomColor = Color(uiColor: c)
        }
    }

    /// Native-feel tweaks: no zoom (pinch or double-tap), no tap highlight, no long-press callout
    /// outside editable fields; reports whether the page handles safe areas and its edge colours.
    static let nativeFeelScript = #"""
    (function () {
      var vp = document.querySelector('meta[name=viewport]');
      var original = vp ? (vp.getAttribute('content') || '') : '';
      var cover = /viewport-fit\s*=\s*cover/i.test(original);
      if (!vp) { vp = document.createElement('meta'); vp.name = 'viewport'; document.head.appendChild(vp); }
      var parts = original.split(',').map(function (s) { return s.trim(); })
        .filter(function (s) { return s && !/^(maximum-scale|minimum-scale|user-scalable)\b/i.test(s); });
      if (!parts.some(function (s) { return /^width/i.test(s); })) parts.unshift('width=device-width');
      if (!parts.some(function (s) { return /^initial-scale/i.test(s); })) parts.push('initial-scale=1');
      parts.push('maximum-scale=1', 'minimum-scale=1', 'user-scalable=no');
      vp.setAttribute('content', parts.join(', '));
      var st = document.createElement('style');
      st.textContent = 'html{-webkit-text-size-adjust:100%;touch-action:manipulation}' +
        '*{-webkit-tap-highlight-color:rgba(0,0,0,0)}' +
        'a,img,button,[role=button]{-webkit-touch-callout:none}' +
        'input,textarea,[contenteditable],[contenteditable] *{-webkit-touch-callout:default;-webkit-user-select:text;user-select:text}';
      document.head.appendChild(st);
      function bg(el) {
        while (el) {
          var c = getComputedStyle(el).backgroundColor;
          if (c && c !== 'transparent' && !/rgba\(.*,\s*0\)$/.test(c)) return c;
          el = el.parentElement;
        }
        return getComputedStyle(document.body).backgroundColor || '';
      }
      var usesSafeTop = false;
      function scanSafeTop() {
        if (usesSafeTop) return true;
        var re = /safe-area-inset-top/i;
        try { if (re.test(document.documentElement.innerHTML)) return (usesSafeTop = true); } catch (e) {}
        try {
          for (var i = 0; i < document.styleSheets.length; i++) {
            var rules; try { rules = document.styleSheets[i].cssRules; } catch (e) { continue; }
            for (var j = 0; rules && j < rules.length; j++) {
              if (re.test(rules[j].cssText)) return (usesSafeTop = true);
            }
          }
        } catch (e) {}
        return false;
      }
      function envTop() {
        try {
          var p = document.createElement('div');
          p.style.cssText = 'position:fixed;top:0;left:0;width:1px;visibility:hidden;pointer-events:none;height:env(safe-area-inset-top,0px)';
          document.documentElement.appendChild(p);
          var v = p.getBoundingClientRect().height;
          p.remove();
          return v;
        } catch (e) { return 0; }
      }
      function report() {
        try {
          var w = window.innerWidth, h = window.innerHeight;
          window.webkit.messageHandlers.botloftPage.postMessage({
            cover: cover,
            usesSafeTop: cover && scanSafeTop(),
            envTop: envTop(),
            top: bg(document.elementFromPoint(w / 2, 2)),
            bottom: bg(document.elementFromPoint(w / 2, h - 2))
          });
        } catch (e) {}
      }
      window.__botloftReport = report;
      report();
      setTimeout(report, 800);
      setTimeout(report, 2500);
      new MutationObserver(function () { clearTimeout(window.__blr); window.__blr = setTimeout(report, 400); })
        .observe(document.documentElement, { attributes: true, attributeFilter: ['class', 'style', 'data-theme'] });
    })();
    """#

    // MARK: WKNavigationDelegate / WKUIDelegate

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        loadError = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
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
