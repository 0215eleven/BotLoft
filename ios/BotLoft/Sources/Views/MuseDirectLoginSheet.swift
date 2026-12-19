import Observation
import SwiftUI
import UIKit
import WebKit

/// In-app `WKWebView` sheet for signing in to Meta Muse (`https://muse.ai/`).
///
/// Captures domain-filtered Muse/Meta cookies from `WKHTTPCookieStore`, verifies them via
/// `POST https://muse.ai/api/auth/check`, stores credentials exclusively in iOS Keychain,
/// and dismisses. Includes Google OAuth `disallowed_useragent` detection with 1-tap Firefox
/// compatibility UA toggle. Never prints or logs cookie values or tokens.
struct MuseDirectLoginSheet: View {
    @Bindable var store: BotLoftStore
    let onDismiss: () -> Void

    @State private var controller = MuseLoginWebController()
    @State private var verifying = false
    @State private var automaticVerificationPaused = false
    @State private var statusError: String?
    @State private var completed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if controller.isLoading && controller.progress < 0.99 {
                    ProgressView(value: controller.progress)
                        .tint(PlatformId.metaMuse.brandColor)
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
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if automaticVerificationPaused {
                            Link(
                                String(localized: "Muse.Direct.OpenWebsite", defaultValue: "Open website"),
                                destination: MuseDirectAuth.loginURL
                            )
                            .font(ArkFont.semibold(12))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(ArkTheme.rose.opacity(0.08))
                }

                MuseLoginWebViewContainer(controller: controller)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            .navigationTitle(String(localized: "Muse.Direct.LoginTitle", defaultValue: "Sign in to Meta Muse"))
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
                        Image(systemName: controller.usingCompatUserAgent ? "safari.fill" : "globe")
                    }
                    .accessibilityLabel(String(localized: "GeminiWeb.Direct.TryCompatUA", defaultValue: "Compat UA"))

                    Button {
                        Task { await checkAndCaptureSession(showMissingError: true) }
                    } label: {
                        if verifying {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(String(localized: "Hark.Direct.VerifySession", defaultValue: "Done"))
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(verifying)
                }
            }
            .onAppear {
                controller.onNavigationCommitted = {
                    Task { await checkAndCaptureSession(showMissingError: false) }
                }
                controller.loadLoginPage()
            }
            .task {
                // Poll cookies gently so OAuth / OTP redirects auto-complete once hatch_sess is minted.
                while !Task.isCancelled && !completed {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if Task.isCancelled { break }
                    if completed || verifying || automaticVerificationPaused { continue }
                    await checkAndCaptureSession(showMissingError: false)
                }
            }
        }
    }

    private func checkAndCaptureSession(showMissingError: Bool) async {
        guard !verifying, !completed, !Task.isCancelled else { return }
        if automaticVerificationPaused && !showMissingError { return }
        verifying = true
        defer { verifying = false }

        let allCookies = await controller.readAllCookies()
        let filtered = MuseDirectAuth.filterCookies(allCookies)
        guard MuseDirectAuth.hasNonEmptyHatchSession(filtered) else {
            if showMissingError {
                statusError = String(
                    localized: "Muse.Direct.SessionIncomplete",
                    defaultValue: "Sign-in is not complete yet. Finish signing in on muse.ai first."
                )
            }
            return
        }

        if !automaticVerificationPaused { statusError = nil }

        do {
            let credentials = try await MuseDirectClient.shared.verifyAuth(cookies: filtered)
            completed = true
            store.completeMuseDirectLogin(credentials)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onDismiss()
        } catch let error as MuseDirectError where error.isAuthFailure {
            // Do not retry rejected credentials every two seconds or on every navigation.
            // Done remains an explicit retry after the user has taken action.
            automaticVerificationPaused = true
            statusError = error.localizedDescription
        } catch {
            if showMissingError {
                statusError = error.localizedDescription
            }
        }
    }
}

@MainActor
@Observable
private final class MuseLoginWebController: NSObject, WKNavigationDelegate, WKUIDelegate {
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
        wv.customUserAgent = MuseDirectAuth.safariUserAgent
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
            webView.load(URLRequest(url: MuseDirectAuth.loginURL))
        }
    }

    func toggleCompatUserAgentAndReload() {
        usingCompatUserAgent.toggle()
        detectedOAuthBlock = false
        webView.customUserAgent = usingCompatUserAgent
            ? MuseDirectAuth.firefoxCompatUserAgent
            : MuseDirectAuth.safariUserAgent
        webView.load(URLRequest(url: MuseDirectAuth.loginURL))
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

private struct MuseLoginWebViewContainer: UIViewRepresentable {
    let controller: MuseLoginWebController

    func makeUIView(context: Context) -> WKWebView {
        controller.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
