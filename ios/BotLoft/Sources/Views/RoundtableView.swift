import SwiftUI
import UIKit

/// Roundtable: ask once, every signed-in direct agent answers on one shared board,
/// the summarizer (Hark by default) concludes, then the others give feedback on it.
struct RoundtableView: View {
    @Bindable var store: BotLoftStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String = ""
    @FocusState private var inputFocused: Bool

    private var rt: RoundtableStore { store.roundtables }

    var body: some View {
        let eligible = rt.eligibleMembers(in: store)
        VStack(spacing: 0) {
            header
            if eligible.isEmpty {
                emptyState
            } else {
                memberBar(eligible)
                board
                composer
            }
        }
        .background { ArkBackdrop() }
        .onAppear {
            if rt.current == nil, !eligible.isEmpty {
                rt.startNew(in: store)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .liquidGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 1) {
                Text(String(localized: "Roundtable.Title", defaultValue: "Roundtable"))
                    .font(ArkFont.bold(18))
                if let title = rt.current?.title, !title.isEmpty {
                    Text(title)
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Menu {
                Button {
                    rt.startNew(in: store)
                } label: {
                    Label(String(localized: "Roundtable.New", defaultValue: "New Roundtable"), systemImage: "plus")
                }
                if rt.tables.count > 1 {
                    Section(String(localized: "Roundtable.History", defaultValue: "History")) {
                        ForEach(rt.tables) { table in
                            Button {
                                rt.select(table.id)
                            } label: {
                                let title = table.title.isEmpty
                                    ? String(localized: "Roundtable.Untitled", defaultValue: "Untitled")
                                    : table.title
                                if table.id == rt.currentId {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(title)
                                }
                            }
                        }
                    }
                }
                if let id = rt.currentId {
                    Divider()
                    Button(role: .destructive) {
                        rt.delete(id)
                    } label: {
                        Label(String(localized: "Roundtable.Delete", defaultValue: "Delete This Roundtable"), systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .liquidGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.3")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text(String(localized: "Roundtable.Empty", defaultValue: "Sign in to at least one direct agent (Hark, ChatGPT Dot, Gemini) to start a roundtable."))
                .font(ArkFont.medium(14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Members

    private func memberBar(_ eligible: [SyncedBot]) -> some View {
        let table = rt.current
        let selected = Set(table?.memberBotIds ?? [])
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(eligible) { bot in
                    let isOn = selected.contains(bot.id)
                    let isSummarizer = table?.summarizerBotId == bot.id
                    Menu {
                        Button {
                            rt.toggleMember(bot.id)
                        } label: {
                            Label(
                                isOn
                                    ? String(localized: "Roundtable.Member.Remove", defaultValue: "Leave Out")
                                    : String(localized: "Roundtable.Member.Add", defaultValue: "Include"),
                                systemImage: isOn ? "minus.circle" : "plus.circle"
                            )
                        }
                        if !isSummarizer {
                            Button {
                                rt.setSummarizer(bot.id)
                            } label: {
                                Label(String(localized: "Roundtable.Member.MakeSummarizer", defaultValue: "Make Summarizer"), systemImage: "crown")
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            AgentMarkTile(platform: bot.platformId, size: 20)
                            Text(store.displayName(for: bot))
                                .font(ArkFont.semibold(12))
                                .lineLimit(1)
                            if isSummarizer {
                                Image(systemName: "crown.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(ArkTheme.amber)
                            }
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .liquidGlassCapsule(interactive: true)
                        .opacity(isOn ? 1 : 0.4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    // MARK: Board

    private var board: some View {
        let entries = rt.current?.entries ?? []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if entries.isEmpty {
                        Text(String(localized: "Roundtable.Hint", defaultValue: "Ask once and every member answers here. Tap Summarize for a conclusion; everyone then reviews it."))
                            .font(ArkFont.regular(13))
                            .foregroundStyle(.secondary)
                            .padding(.top, 30)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                    }
                    ForEach(entries) { entry in
                        entryView(entry)
                            .id(entry.id)
                    }
                    Color.clear.frame(height: 1).id("rt-bottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: entries.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("rt-bottom", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func entryView(_ entry: RoundtableEntry) -> some View {
        switch entry.kind {
        case .question:
            HStack {
                Spacer(minLength: 40)
                Text(entry.text)
                    .font(ArkFont.medium(14.5))
                    .foregroundStyle(ArkTheme.onInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(ArkTheme.ink, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .textSelection(.enabled)
            }
            .padding(.top, 6)
        default:
            memberCard(entry)
        }
    }

    private func memberCard(_ entry: RoundtableEntry) -> some View {
        let isSummary = entry.kind == .summary
        let agrees = entry.kind == .feedback && entry.state == .done && RoundtablePrompts.isAgreement(entry.text)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentMarkTile(platform: entry.platform, size: 22)
                Text(entry.authorName)
                    .font(ArkFont.semibold(13))
                Text(kindLabel(entry.kind))
                    .font(ArkFont.medium(11))
                    .foregroundStyle(isSummary ? ArkTheme.emerald : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((isSummary ? ArkTheme.emerald : Color.secondary).opacity(0.12), in: Capsule())
                if entry.kind == .feedback && entry.state == .done {
                    Image(systemName: agrees ? "checkmark.circle.fill" : "exclamationmark.bubble.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(agrees ? ArkTheme.emerald : ArkTheme.amber)
                }
                Spacer(minLength: 4)
                if entry.isActive {
                    ProgressView().controlSize(.mini)
                }
            }

            if entry.state == .failed {
                VStack(alignment: .leading, spacing: 6) {
                    if !entry.text.isEmpty {
                        richText(entry.text)
                    }
                    HStack(spacing: 8) {
                        Text(entry.error ?? String(localized: "Roundtable.Error.Generic", defaultValue: "Failed"))
                            .font(ArkFont.regular(12))
                            .foregroundStyle(ArkTheme.rose)
                            .lineLimit(3)
                        Spacer(minLength: 4)
                        if entry.kind == .answer || entry.kind == .feedback {
                            Button(String(localized: "Roundtable.Retry", defaultValue: "Retry")) {
                                rt.retry(entryId: entry.id, store: store)
                            }
                            .font(ArkFont.semibold(12))
                            .disabled(rt.isBusy)
                        }
                    }
                }
            } else if entry.text.isEmpty {
                Text(String(localized: "Roundtable.Thinking", defaultValue: "Thinking…"))
                    .font(ArkFont.regular(13))
                    .foregroundStyle(.tertiary)
            } else {
                richText(entry.text)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSummary ? ArkTheme.emerald.opacity(0.6) : ArkTheme.glassBorder, lineWidth: isSummary ? 1.2 : 0.75)
        )
    }

    private func richText(_ text: String) -> some View {
        let attributed = (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
        return Text(attributed)
            .font(ArkFont.regular(14))
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func kindLabel(_ kind: RoundtableEntryKind) -> String {
        switch kind {
        case .question: return ""
        case .answer: return String(localized: "Roundtable.Kind.Answer", defaultValue: "Answer")
        case .summary: return String(localized: "Roundtable.Kind.Summary", defaultValue: "Summary")
        case .feedback: return String(localized: "Roundtable.Kind.Feedback", defaultValue: "Feedback")
        }
    }

    // MARK: Composer

    private var composer: some View {
        let busy = rt.isBusy
        let summarizerName: String = {
            guard let id = rt.current?.summarizerBotId,
                  let bot = store.snapshot.bots.first(where: { $0.id == id }) else { return "" }
            return store.displayName(for: bot)
        }()
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    rt.summarize(store: store)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.system(size: 13, weight: .semibold))
                        Text(summarizerName.isEmpty
                             ? String(localized: "Roundtable.Summarize", defaultValue: "Summarize")
                             : String.localizedStringWithFormat(
                                String(localized: "Roundtable.SummarizeWith", defaultValue: "Summarize (%@)"),
                                summarizerName))
                            .font(ArkFont.semibold(13))
                    }
                    .foregroundStyle(rt.canSummarize ? .primary : .tertiary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(!rt.canSummarize)

                Spacer(minLength: 4)
                if busy {
                    ProgressView().controlSize(.small)
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        rt.stopCurrent()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .liquidGlassCircle(interactive: true, tint: ArkTheme.rose)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Roundtable.Stop", defaultValue: "Stop"))
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    String(localized: "Roundtable.Placeholder", defaultValue: "Ask everyone…"),
                    text: $draft,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .font(ArkFont.regular(15))
                .focused($inputFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .liquidGlassCapsule(interactive: false)

                Button {
                    let text = draft
                    draft = ""
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    rt.ask(text, store: store)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(ArkTheme.onInk)
                        .frame(width: 40, height: 40)
                        .background(ArkTheme.ink, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }
}
