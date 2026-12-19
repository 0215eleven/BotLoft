import Observation
import SwiftUI
import UIKit
import WebKit

/// In-app `WKWebView` sheet for signing in to ChatGPT Dot (`https://chatgpt.com/dots`).
///
/// Captures domain-filtered ChatGPT/OpenAI cookies from `WKHTTPCookieStore`, exchanges
/// them against `https://chatgpt.com/api/auth/session` for an `accessToken`, stores
/// credentials exclusively in iOS Keychain, and dismisses. Includes Google OAuth
/// `disallowed_useragent` detection with 1-tap Firefox compatibility UA toggle.
/// Never prints or logs cookie values or tokens.
struct DotDirectLoginSheet: View {
    @Bindable var store: BotLoftStore
    let onDismiss: () -> Void

    @State private var controller = DotLoginWebController()
    @State private var verifying = false
    @State private var statusError: String?
    @State private var completed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if controller.isLoading && controller.progress < 0.99 {
                    ProgressView(value: controller.progress)
                        .tint(PlatformId.dot.brandColor)
                }

                if controller.detectedOAuthBlock {
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ArkTheme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "GeminiWeb.Direct.OAuthBlockedTitle", defaultValue: "Google blocked embedded sign-in"))
                                .font(ArkFont.semibold(12))
                                .foregroundStyle(.primary)
                            Text(String(localized: "GeminiWeb.Direct.OAuthBlockedSubtitle", defaultValue: "Switch browser compatibility mode and retry sign-in."))
                                .font(ArkFont.regular(11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            controller.toggleCompatUserAgentAndReload()
                        } label: {
                            Text(
                                controller.usingCompatUserAgent
                                    ? String(localized: "GeminiWeb.Direct.TrySafariUA", defaultValue: "Safari UA")
                                    : String(localized: "GeminiWeb.Direct.TryCompatUA", defaultValue: "Compat UA")
                            )
                            .font(ArkFont.semibold(11.5))
                            .foregroundStyle(ArkTheme.onInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(ArkTheme.ink, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(ArkTheme.amber.opacity(0.10))
                }

                if let statusError, !statusError.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ArkTheme.rose)
                        Text(statusError)
                            .font(ArkFont.medium(12))
                            .foregroundStyle(ArkTheme.rose)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(ArkTheme.rose.opacity(0.08))
                }

                DotLoginWebViewContainer(controller: controller)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            .navigationTitle(String(localized: "Dot.Direct.LoginTitle", defaultValue: "Sign in to ChatGPT Dot"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Cancel")) {
                        onDismiss()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        controller.toggleCompatUserAgentAndReload()
                    } label: {
                        Image(systemName: controller.usingCompatUserAgent ? "globe.badge.chevron.backward" : "safari")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .accessibilityLabel(String(localized: "GeminiWeb.Direct.ToggleCompatUA", defaultValue: "Toggle Compatibility Mode"))

                    if verifying {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button(String(localized: "GeminiWeb.Direct.CheckSignIn", defaultValue: "Verify")) {
                            Task { await inspectCookiesAndVerify(showMissingError: true) }
                        }
                        .font(ArkFont.semibold(14))
                    }
                }
            }
            .onAppear {
                controller.onNavigationCommitted = {
                    Task { await inspectCookiesAndVerify(showMissingError: false) }
                }
                controller.loadLoginPage()
            }
            .task {
                while !Task.isCancelled && !completed {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard !Task.isCancelled && !completed else { break }
                    await inspectCookiesAndVerify(showMissingError: false)
                }
            }
        }
    }

    @MainActor
    private func inspectCookiesAndVerify(showMissingError: Bool) async {
        guard !verifying, !completed else { return }
        let currentURL = controller.webView.url
        let onChatGPTHost = currentURL?.host?.lowercased().hasSuffix("chatgpt.com") == true
        if !showMissingError && !onChatGPTHost {
            return
        }

        let httpCookies = await controller.readAllCookies()
        let filtered = DotDirectAuth.extractCookies(from: httpCookies)
        guard !filtered.isEmpty else {
            if showMissingError {
                statusError = String(
                    localized: "Dot.Direct.SessionIncomplete",
                    defaultValue: "Sign-in is not complete yet. Finish signing in on chatgpt.com/dots first."
                )
            }
            return
        }

        verifying = true
        statusError = nil
        defer { verifying = false }

        do {
            let credentials = try await DotDirectClient.shared.fetchSessionFromCookies(filtered)
            completed = true
            store.completeDotDirectLogin(credentials)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onDismiss()
        } catch {
            if showMissingError {
                statusError = error.localizedDescription
            }
        }
    }
}

@MainActor
@Observable
private final class DotLoginWebController: NSObject, WKNavigationDelegate, WKUIDelegate {
    var isLoading = false
    var progress: Double = 0
    var usingCompatUserAgent = false
    var detectedOAuthBlock = false

    let webView: WKWebView
    @ObservationIgnored var onNavigationCommitted: (() -> Void)?

    @ObservationIgnored private var progressObservation: NSKeyValueObservation?
    @ObservationIgnored private var loadingObservation: NSKeyValueObservation?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = DotDirectAuth.safariUserAgent
        wv.allowsBackForwardNavigationGestures = true
        self.webView = wv

        super.init()
        wv.navigationDelegate = self
        wv.uiDelegate = self

        progressObservation = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in self?.progress = view.estimatedProgress }
        }
        loadingObservation = wv.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in self?.isLoading = view.isLoading }
        }
    }

    func loadLoginPage() {
        if webView.url == nil {
            webView.load(URLRequest(url: DotDirectAuth.loginURL))
        }
    }

    func toggleCompatUserAgentAndReload() {
        usingCompatUserAgent.toggle()
        detectedOAuthBlock = false
        webView.customUserAgent = usingCompatUserAgent
            ? DotDirectAuth.firefoxCompatUserAgent
            : DotDirectAuth.safariUserAgent
        webView.load(URLRequest(url: DotDirectAuth.loginURL))
    }

    func readAllCookies() async -> [HTTPCookie] {
        await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        inspectForOAuthBlock(webView)
        onNavigationCommitted?()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        inspectForOAuthBlock(webView)
        onNavigationCommitted?()
    }

    private func inspectForOAuthBlock(_ webView: WKWebView) {
        if let urlStr = webView.url?.absoluteString.lowercased(),
           urlStr.contains("disallowed_useragent") || urlStr.contains("rejected") {
            detectedOAuthBlock = true
            return
        }
        guard let host = webView.url?.host?.lowercased(), host.contains("accounts.google.com") else {
            return
        }
        webView.evaluateJavaScript("document.body ? document.body.innerText.slice(0, 600) : ''") { [weak self] result, _ in
            guard let text = result as? String else { return }
            let lower = text.lowercased()
            if lower.contains("disallowed_useragent")
                || lower.contains("browser or app may not be secure")
                || text.contains("此浏览器或应用可能不安全") {
                Task { @MainActor in
                    self?.detectedOAuthBlock = true
                }
            }
        }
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

private struct DotLoginWebViewContainer: UIViewRepresentable {
    let controller: DotLoginWebController

    func makeUIView(context: Context) -> WKWebView {
        controller.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
