import SwiftUI
import UIKit
import WebKit

/// In-app `WKWebView` sheet for signing in to `https://app.hark.com`.
///
/// Automatically reads Hark session cookies from `WKHTTPCookieStore`, verifies them
/// via `/api/auth/get-session`, saves credentials to iOS Keychain, and dismisses.
/// Never prints or logs cookie values or tokens.
struct HarkDirectLoginSheet: View {
    @Bindable var store: BotLoftStore
    let onDismiss: () -> Void

    @StateObject private var controller = HarkLoginWebController()
    @State private var verifying = false
    @State private var statusError: String?
    @State private var completed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if controller.isLoading && controller.progress < 0.99 {
                    ProgressView(value: controller.progress)
                        .tint(PlatformId.hark.brandColor)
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

                HarkLoginWebViewContainer(controller: controller)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            .navigationTitle(String(localized: "Hark.Direct.LoginTitle", defaultValue: "Sign in to Hark"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Cancel")) {
                        onDismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if verifying {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button(String(localized: "Hark.Direct.CheckSignIn", defaultValue: "Verify")) {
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
                // Gently poll WKHTTPCookieStore while the sheet is open so SPA/OAuth logins
                // that don't trigger a full document navigation still complete automatically.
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
        let httpCookies = await controller.readAllCookies()
        guard var candidate = HarkDirectAuth.extractCredentials(from: httpCookies) else {
            if showMissingError {
                statusError = String(
                    localized: "Hark.Direct.LoginIncomplete",
                    defaultValue: "Sign-in is not complete yet. Finish signing in on the page first."
                )
            }
            return
        }

        verifying = true
        statusError = nil
        defer { verifying = false }

        do {
            let verified = try await HarkDirectClient.shared.verifySession(credentials: candidate)
            candidate.handle = verified.handle
            candidate.displayName = verified.displayName
            candidate.userId = verified.userId
            completed = true
            store.completeHarkDirectLogin(candidate)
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
private final class HarkLoginWebController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var isLoading = false
    @Published var progress: Double = 0

    let webView: WKWebView
    var onNavigationCommitted: (() -> Void)?

    private var progressObservation: NSKeyValueObservation?
    private var loadingObservation: NSKeyValueObservation?

    override init() {
        let config = WKWebViewConfiguration()
        // Use a dedicated ephemeral data store per login session so signing out / re-logging
        // never reuses stale or revoked cookies.
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: config)
        // Standard iOS Safari UA so Google / Apple / magic-link sign-in pages allow OAuth.
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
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
            webView.load(URLRequest(url: HarkDirectAuth.loginURL))
        }
    }

    func readAllCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onNavigationCommitted?()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        onNavigationCommitted?()
    }

    // MARK: - WKUIDelegate (keep OAuth popups inside the same sheet)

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

private struct HarkLoginWebViewContainer: UIViewRepresentable {
    @ObservedObject var controller: HarkLoginWebController

    func makeUIView(context: Context) -> WKWebView {
        controller.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
