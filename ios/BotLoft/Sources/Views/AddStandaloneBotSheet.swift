import SwiftUI
import UIKit

/// Tactile platform picker sheet triggered from the workspace `+` button so users can
/// add standalone web bots (Antigravity, Muse, Grok, Dot, Hark, Cue) or pair Desktop anytime.
struct AddBotPickerSheet: View {
    @Bindable var store: BotLoftStore
    let onPickPlatform: (PlatformId) -> Void
    let onOpenScanner: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showsLocalCodexInfo = false
    @State private var showsLocalAntigravityInfo = false
    @State private var showsMorePlatforms = false

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                ArkBackdrop()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                onOpenScanner()
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "qrcode.viewfinder")
                                    .font(.system(size: 14, weight: .semibold))
                                Text(String(localized: "Pair Desktop for Native Chat"))
                                    .font(ArkFont.semibold(13.5))
                            }
                            .foregroundStyle(ArkTheme.onInk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(ArkTheme.ink, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Text(String(localized: "Scan the desktop QR code to use supported bots in BotLoft’s native chat."))
                            .font(ArkFont.regular(12.5))
                            .foregroundStyle(.secondary)

                        localAgentRow(
                            title: String(localized: "Local Codex"),
                            status: String(localized: "Desktop preview only"),
                            icon: "terminal"
                        ) { showsLocalCodexInfo = true }
                        localAgentRow(
                            title: String(localized: "Local Antigravity"),
                            status: String(localized: "Not connected yet"),
                            icon: "desktopcomputer"
                        ) { showsLocalAntigravityInfo = true }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "Add Standalone Agent"))
                                .font(ArkFont.bold(20))
                                .tracking(-0.4)
                            Text(String(localized: "Opens an isolated web session on this device without needing the desktop app."))
                                .font(ArkFont.regular(12.5))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 4)

                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(PlatformId.pickerOrder.filter { $0 != .antigravity }) { platform in
                                PlatformPickerCard(platform: platform) {
                                    pickStandalone(platform)
                                }
                            }
                        }

                        DisclosureGroup(isExpanded: $showsMorePlatforms) {
                            PlatformPickerCard(platform: .antigravity, nameOverride: "Agy Cloud") {
                                pickStandalone(.antigravity)
                            }
                            .padding(.top, 8)
                        } label: {
                            Text(String(localized: "More platforms"))
                                .font(ArkFont.semibold(13.5))
                        }

                    }
                    .padding(18)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .alert(String(localized: "Local Codex"), isPresented: $showsLocalCodexInfo) {
                Button(String(localized: "Close"), role: .cancel) {}
            } message: {
                Text(String(localized: "Open Add Agent → Local Codex in BotLoft on your computer. This previews existing sessions there. iPhone chat and history sync are not available yet."))
            }
            .alert(String(localized: "Local Antigravity"), isPresented: $showsLocalAntigravityInfo) {
                Button(String(localized: "Close"), role: .cancel) {}
            } message: {
                Text(String(localized: "Local Antigravity is not connected yet. Agy Cloud under More platforms opens the web version."))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Close")) { dismiss() }
                        .font(ArkFont.medium(14))
                }
            }
        }
    }
    private func pickStandalone(_ platform: PlatformId) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            onPickPlatform(platform)
        }
    }

    private func localAgentRow(title: String, status: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(ArkFont.semibold(13.5)).foregroundStyle(.primary)
                    Text(status).font(ArkFont.regular(11)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }

}

/// Reusable tactile 2-column card used both right at launch AND inside AddBotPickerSheet.
struct PlatformPickerCard: View {
    let platform: PlatformId
    var nameOverride: String? = nil
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    AgentMarkTile(platform: platform, size: 36)

                    Spacer(minLength: 4)

                    Text(platform.standaloneTag)
                        .font(ArkFont.medium(9.5))
                        .foregroundStyle(platform.brandColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(platform.brandColor.opacity(0.10), in: Capsule())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(nameOverride ?? platform.displayName)
                        .font(ArkFont.semibold(13.5))
                        .tracking(-0.2)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(platform.standaloneSubtitle)
                        .font(ArkFont.regular(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }
}

/// Quick-create sheet for launching a standalone web bot (Antigravity, Muse, Grok, Dot, Hark).
struct AddStandaloneWebBotSheet: View {
    @Bindable var store: BotLoftStore
    let platform: PlatformId
    let onCreated: (SyncedBot) -> Void
    let onSwitchToQR: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                ArkBackdrop()

                VStack(spacing: 18) {
                    // Platform emblem with soft brand aura
                    ZStack {
                        Circle()
                            .fill(ArkTheme.accent.opacity(0.16))
                            .frame(width: 78, height: 78)
                            .blur(radius: 16)
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(ArkTheme.surface)
                            .frame(width: 64, height: 64)
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(ArkTheme.hairline, lineWidth: 0.8)
                            )
                            .shadow(color: ArkTheme.cardShadow, radius: 12, y: 4)
                        PlatformIconView(platform: platform, size: 34, color: ArkTheme.ink)
                    }
                    .padding(.top, 10)

                    VStack(spacing: 4) {
                        Text(platform.displayName)
                            .font(ArkFont.bold(19))
                            .tracking(-0.3)
                        Text(platform.defaultHomeUrl)
                            .font(ArkFont.mono(11.5))
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(localized: "Name"))
                            .font(ArkFont.medium(11.5))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)

                        TextField(platform.displayName, text: $name)
                            .font(ArkFont.medium(14.5))
                            .padding(.horizontal, 14)
                            .frame(height: 44)
                            .background(ArkTheme.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(ArkTheme.hairline, lineWidth: 0.8)
                            )
                    }

                    Text(String(localized: "Opens the official sign-in page in a separate local session. The desktop app does not need to be online."))
                        .font(ArkFont.regular(12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)

                    Spacer(minLength: 8)

                    VStack(spacing: 10) {
                        Button {
                            let created = store.addStandaloneWebBot(
                                platformId: platform,
                                name: name.isEmpty ? platform.displayName : name
                            )
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                onCreated(created)
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "arrow.up.right.circle.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                Text(String(localized: "Create and Sign In"))
                                    .font(ArkFont.semibold(14.5))
                            }
                            .foregroundStyle(ArkTheme.onInk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(ArkTheme.ink, in: Capsule())
                            .shadow(color: .black.opacity(0.14), radius: 12, y: 5)
                        }
                        .buttonStyle(.plain)

                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                                onSwitchToQR()
                            }
                        } label: {
                            Text(String(localized: "Already using the desktop app? Scan to sync"))
                                .font(ArkFont.medium(12.5))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .onAppear {
                if name.isEmpty { name = platform.displayName }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                        .font(ArkFont.medium(14))
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
