// Derived from OpenMinis/OpenMinis (https://github.com/OpenMinis/OpenMinis),
// licensed under the GNU General Public License, Version 3.0 (GPL-3.0).
// Adapted for BotLoft iOS.

import SwiftUI
import UIKit

/// Google OAuth PKCE sign-in sheet for Gemini OAuth Direct (Cloud Code Assist).
///
/// Opens in-app Safari (`ASWebAuthenticationSession`) against `accounts.google.com`,
/// captures the `http://localhost:8085/oauth2callback` redirect in-app via `Network.framework`,
/// runs `loadCodeAssist -> onboardUser`, and stores tokens exclusively in iOS Keychain.
/// Includes a collapsible manual callback URL fallback and optional custom OAuth client inputs.
struct GeminiOAuthLoginSheet: View {
    @Bindable var store: BotLoftStore
    let onDismiss: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var coordinator = GeminiASWebAuthCoordinator()
    @State private var signingIn = false
    @State private var stageMessage: String?
    @State private var statusError: String?
    @State private var showManualFallback = false
    @State private var manualInput = ""
    @State private var submittingManual = false
    @State private var showAdvancedClient = false
    @State private var customClientId = ""
    @State private var customClientSecret = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heroCard
                    riskWarningCard

                    if let statusError, !statusError.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.top, 1)
                            Text(statusError)
                                .font(ArkFont.medium(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(ArkTheme.rose.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    if let stageMessage, !stageMessage.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(stageMessage)
                                .font(ArkFont.medium(12.5))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    Button {
                        startGoogleOAuth()
                    } label: {
                        HStack(spacing: 8) {
                            if signingIn {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(ArkTheme.onInk)
                            } else {
                                Image(systemName: "person.badge.key.fill")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            Text(
                                signingIn
                                    ? String(localized: "GeminiOAuth.SigningIn", defaultValue: "Authorizing with Google…")
                                    : String(localized: "GeminiOAuth.ContinueWithGoogle", defaultValue: "Authorize with Google (OAuth)")
                            )
                            .font(ArkFont.semibold(14))
                        }
                        .foregroundStyle(ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(ArkTheme.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(signingIn || submittingManual)

                    manualFallbackSection
                    advancedClientSection
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .navigationTitle(String(localized: "GeminiOAuth.LoginTitle", defaultValue: "Gemini OAuth Direct"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Cancel")) {
                        coordinator.cancel()
                        onDismiss()
                    }
                }
            }
            .onDisappear {
                coordinator.cancel()
            }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                PlatformIconView(platform: .geminiOAuth, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "GeminiOAuth.HeroTitle", defaultValue: "Google OAuth PKCE · Cloud Code Assist"))
                        .font(ArkFont.semibold(15.5))
                        .foregroundStyle(.primary)
                    Text("accounts.google.com · localhost:8085")
                        .font(ArkFont.mono(11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            Text(String(
                localized: "GeminiOAuth.HeroSubtitle",
                defaultValue: "Sign in directly on this iPhone via in-app Safari — no computer and no cookies required. Automatically discovers your Cloud Code Assist project and stores tokens only in iOS Keychain."
            ))
            .font(ArkFont.regular(13))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .liquidGlassCard(cornerRadius: 20)
    }

    private var riskWarningCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ArkTheme.amber)
                .padding(.top, 1)
            Text(String(
                localized: "GeminiOAuth.RiskNotice",
                defaultValue: "Third-party use of this OAuth authorization may cause Gemini CLI / Code Assist access to be suspended. A secondary Google account is recommended."
            ))
            .font(ArkFont.medium(12))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(ArkTheme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var manualFallbackSection: some View {
        DisclosureGroup(
            isExpanded: $showManualFallback,
            content: {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(
                        localized: "GeminiOAuth.ManualInstructions",
                        defaultValue: "If localhost:8085 callback capture fails, open Google sign-in in Safari, complete authorization, then copy the http://localhost:8085/oauth2callback?code=... URL from Safari's address bar and paste it below."
                    ))
                    .font(ArkFont.regular(12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    Button {
                        let url = coordinator.prepareManualSession(
                            clientId: effectiveClientId,
                            clientSecret: effectiveClientSecret
                        )
                        statusError = nil
                        openURL(url)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "safari")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(String(localized: "GeminiOAuth.OpenInSafari", defaultValue: "Open Google Sign-In in Safari"))
                                .font(ArkFont.semibold(12.5))
                        }
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(ArkTheme.subtleFill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    TextField(
                        String(localized: "GeminiOAuth.ManualPlaceholder", defaultValue: "Paste callback URL (?code=...) or Google OAuth token"),
                        text: $manualInput,
                        axis: .vertical
                    )
                    .lineLimit(2...4)
                    .font(ArkFont.mono(11.5))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(10)
                    .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button {
                        submitManualFallback()
                    } label: {
                        HStack(spacing: 6) {
                            if submittingManual {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(ArkTheme.onInk)
                            }
                            Text(String(localized: "GeminiOAuth.CompleteManual", defaultValue: "Complete Sign-In"))
                                .font(ArkFont.semibold(12.5))
                        }
                        .foregroundStyle(ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(ArkTheme.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(submittingManual || manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 10)
            },
            label: {
                HStack(spacing: 6) {
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "GeminiOAuth.ManualFallbackTitle", defaultValue: "Paste Callback URL Fallback"))
                        .font(ArkFont.medium(12.5))
                        .foregroundStyle(.secondary)
                }
            }
        )
        .padding(14)
        .liquidGlassCard(cornerRadius: 16)
    }

    private var advancedClientSection: some View {
        DisclosureGroup(
            isExpanded: $showAdvancedClient,
            content: {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(
                        localized: "GeminiOAuth.AdvancedClientNote",
                        defaultValue: "Optional: supply your own Google Cloud Console Desktop OAuth Client ID / Client Secret (stored only in iOS Keychain) if Google requires a client_secret during token exchange."
                    ))
                    .font(ArkFont.regular(11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    TextField(
                        String(localized: "GeminiOAuth.CustomClientIdPlaceholder", defaultValue: "OAuth Client ID (optional, default built-in)"),
                        text: $customClientId
                    )
                    .font(ArkFont.mono(11.5))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(10)
                    .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    SecureField(
                        String(localized: "GeminiOAuth.CustomClientSecretPlaceholder", defaultValue: "OAuth Client Secret (optional)"),
                        text: $customClientSecret
                    )
                    .font(ArkFont.mono(11.5))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(10)
                    .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(.top, 10)
            },
            label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "GeminiOAuth.AdvancedClientTitle", defaultValue: "Custom OAuth Client (Optional)"))
                        .font(ArkFont.medium(12.5))
                        .foregroundStyle(.secondary)
                }
            }
        )
        .padding(14)
        .liquidGlassCard(cornerRadius: 16)
    }

    private var effectiveClientId: String? {
        let trimmed = customClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var effectiveClientSecret: String? {
        let trimmed = customClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func startGoogleOAuth() {
        guard !signingIn else { return }
        signingIn = true
        statusError = nil
        stageMessage = String(
            localized: "GeminiOAuth.Stage.StartingLoopback",
            defaultValue: "Listening on 127.0.0.1:8085 and opening Google sign-in…"
        )

        Task { @MainActor in
            defer {
                signingIn = false
                stageMessage = nil
            }
            do {
                let credentials = try await coordinator.signIn(
                    clientId: effectiveClientId,
                    clientSecret: effectiveClientSecret
                ) { stage in
                    stageMessage = stage
                }
                store.completeGeminiOAuthLogin(credentials)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDismiss()
            } catch let oauthErr as GeminiOAuthError {
                if case .cancelled = oauthErr {
                    return
                }
                statusError = oauthErr.localizedDescription
                if case .listenerUnavailable = oauthErr {
                    showManualFallback = true
                }
            } catch {
                statusError = error.localizedDescription
            }
        }
    }

    private func submitManualFallback() {
        let input = manualInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !submittingManual else { return }
        submittingManual = true
        statusError = nil

        Task { @MainActor in
            defer {
                submittingManual = false
                stageMessage = nil
            }
            do {
                let credentials = try await coordinator.completeManualInput(
                    input,
                    clientId: effectiveClientId,
                    clientSecret: effectiveClientSecret
                ) { stage in
                    stageMessage = stage
                }
                manualInput = ""
                store.completeGeminiOAuthLogin(credentials)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDismiss()
            } catch {
                statusError = error.localizedDescription
            }
        }
    }
}
