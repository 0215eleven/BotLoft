// Portions derived from ldjx7/multi-agent-account-manager (Copyright 2026 ldjx7),
// licensed under the Apache License, Version 2.0.
// Source: https://github.com/ldjx7/multi-agent-account-manager (src-tauri/src/protocol_dot.rs)

import SwiftUI
import UIKit

/// Official OpenAI OAuth PKCE sign-in sheet for ChatGPT Dot.
///
/// Uses Apple's system `ASWebAuthenticationSession` (supporting iCloud Passkeys / Face ID
/// and Safari sessions) paired with a temporary in-app `Network.framework` loopback listener
/// on `127.0.0.1:1455` (fallback `1457`). Also provides a manual callback URL / token fallback
/// if loopback capture cannot complete. Never logs codes, verifiers, or tokens.
struct DotDirectLoginSheet: View {
    @Bindable var store: BotLoftStore
    let onDismiss: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var coordinator = DotASWebAuthCoordinator()
    @State private var signingIn = false
    @State private var statusMessage: String?
    @State private var statusError: String?
    @State private var showManualFallback = false
    @State private var manualInput = ""
    @State private var submittingManual = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heroCard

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

                    if let statusMessage, !statusMessage.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(statusMessage)
                                .font(ArkFont.medium(12.5))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    Button {
                        startOAuthSignIn()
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
                                    ? String(localized: "Dot.OAuth.SigningIn", defaultValue: "Waiting for OpenAI Authorization…")
                                    : String(localized: "Dot.OAuth.ContinueWithOpenAI", defaultValue: "Continue with OpenAI (Official OAuth)")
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
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .navigationTitle(String(localized: "Dot.Direct.LoginTitle", defaultValue: "Sign in to ChatGPT Dot"))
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
                PlatformIconView(platform: .dot, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "Dot.OAuth.HeroTitle", defaultValue: "Official OpenAI OAuth PKCE"))
                        .font(ArkFont.semibold(16))
                        .foregroundStyle(.primary)
                    Text("auth.openai.com · localhost:1455")
                        .font(ArkFont.mono(11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            Text(String(
                localized: "Dot.OAuth.HeroSubtitle",
                defaultValue: "Signs in through Apple's secure system browser with Passkey / Face ID support. Tokens are stored exclusively in iOS Keychain and refresh automatically."
            ))
            .font(ArkFont.regular(13))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                featureRow(
                    icon: "key.fill",
                    text: String(localized: "Dot.OAuth.FeaturePasskey", defaultValue: "Supports Passkeys, Face ID, and OpenAI MFA")
                )
                featureRow(
                    icon: "lock.shield.fill",
                    text: String(localized: "Dot.OAuth.FeatureLoopback", defaultValue: "Local 127.0.0.1 callback only; never leaves this device")
                )
                featureRow(
                    icon: "checkmark.seal.fill",
                    text: String(localized: "Dot.OAuth.FeatureSafe", defaultValue: "Does not modify official ChatGPT App Dot thread settings")
                )
            }
            .padding(.top, 2)
        }
        .padding(16)
        .liquidGlassCard(cornerRadius: 20)
    }

    private func featureRow(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(PlatformId.dot.brandColor)
                .frame(width: 16)
            Text(text)
                .font(ArkFont.regular(12))
                .foregroundStyle(.secondary)
        }
    }

    private var manualFallbackSection: some View {
        DisclosureGroup(
            isExpanded: $showManualFallback,
            content: {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(
                        localized: "Dot.OAuth.ManualInstructions",
                        defaultValue: "If automatic callback fails, open OpenAI sign-in in Safari, complete login, then copy the http://localhost:1455/auth/callback?code=... URL from Safari's address bar and paste it below."
                    ))
                    .font(ArkFont.regular(12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    Button {
                        let url = coordinator.prepareManualSession(port: 1455)
                        statusError = nil
                        openURL(url)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "safari")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(String(localized: "Dot.OAuth.OpenInSafari", defaultValue: "Open OpenAI Sign-In in Safari"))
                                .font(ArkFont.semibold(12.5))
                        }
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(ArkTheme.subtleFill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    TextField(
                        String(localized: "Dot.OAuth.ManualPlaceholder", defaultValue: "Paste callback URL (?code=...) or JWT Access Token"),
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
                            Text(String(localized: "Dot.OAuth.CompleteManual", defaultValue: "Complete Sign-In"))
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
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "Dot.OAuth.ManualFallbackTitle", defaultValue: "Manual Callback URL / Token Fallback"))
                        .font(ArkFont.medium(12.5))
                        .foregroundStyle(.secondary)
                }
            }
        )
        .padding(14)
        .liquidGlassCard(cornerRadius: 16)
    }

    private func startOAuthSignIn() {
        guard !signingIn else { return }
        signingIn = true
        statusError = nil
        statusMessage = String(
            localized: "Dot.OAuth.StartingLoopback",
            defaultValue: "Listening on 127.0.0.1:1455 and opening OpenAI sign-in…"
        )

        Task { @MainActor in
            defer {
                signingIn = false
                statusMessage = nil
            }
            do {
                let credentials = try await coordinator.signIn()
                store.completeDotDirectLogin(credentials)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDismiss()
            } catch let oauthErr as DotOAuthError {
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
            defer { submittingManual = false }
            do {
                let credentials = try await coordinator.completeManualInput(input)
                manualInput = ""
                store.completeDotDirectLogin(credentials)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDismiss()
            } catch {
                statusError = error.localizedDescription
            }
        }
    }
}
