import SwiftUI
import UIKit

enum RoomMentionAutocomplete {
    static func activeQuery(in text: String) -> String? {
        guard let lastAt = text.lastIndex(where: { $0 == "@" || $0 == "＠" }) else { return nil }
        if lastAt > text.startIndex {
            let prev = text[text.index(before: lastAt)]
            if !prev.isWhitespace && !prev.isNewline { return nil }
        }
        let query = String(text[text.index(after: lastAt)...])
        if query.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "@" || $0 == "＠" }) { return nil }
        return query
    }

    static func matchingMembers(query: String?, members: [SyncedRoomMember]) -> [SyncedRoomMember] {
        guard let query else { return [] }
        let needle = query.lowercased()
        if needle.isEmpty { return members }
        return members.filter { $0.name.lowercased().contains(needle) }
    }

    static func insertingMention(member: SyncedRoomMember, into text: String) -> String {
        guard activeQuery(in: text) != nil,
              let lastAt = text.lastIndex(where: { $0 == "@" || $0 == "＠" }) else {
            let separator = text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") ? "" : " "
            return text + separator + "@\(member.name) "
        }
        return String(text[..<lastAt]) + "@\(member.name) "
    }
}

private struct CreateRoomSession: Identifiable {
    let id = UUID()
}

struct RoomsView: View {
    @Bindable var store: BotLoftStore
    let onSelectRoom: (String) -> Void
    /// Inside the side drawer: no own backdrop / top bar (the drawer supplies them).
    var embedded: Bool = false
    var selectedRoomId: String? = nil
    /// Bumped by the drawer's "New Room" button to open the create-room sheet.
    var createRoomRequest: Int = 0
    @State private var createRoomSession: CreateRoomSession?
    @State private var pendingRenameRoomId: String?
    @State private var renameText = ""

    private var rooms: [SyncedRoom] {
        store.snapshot.collaborationRooms.sorted { lhs, rhs in
            let lp = lhs.pinned == true
            let rp = rhs.pinned == true
            if lp != rp { return lp }
            return lhs.updatedAtMs > rhs.updatedAtMs
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            if !embedded {
                ArkBackdrop()
            }

            Group {
                if rooms.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(rooms) { room in
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    onSelectRoom(room.id)
                                } label: {
                                    roomRow(room, selected: room.id == selectedRoomId)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    if room.isLocalRoom {
                                        Button {
                                            renameText = room.title
                                            pendingRenameRoomId = room.id
                                        } label: {
                                            Label(
                                                String(localized: "BotList.Context.Rename", defaultValue: "Rename"),
                                                systemImage: "pencil"
                                            )
                                        }
                                        Button(role: .destructive) {
                                            store.deleteLocalRoom(roomId: room.id)
                                        } label: {
                                            Label(String(localized: "Room.Local.Delete", defaultValue: "Delete Room"), systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                        .padding(.bottom, 24)
                    }
                    .liquidGlassScrollEdge()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !embedded {
                HStack(spacing: 10) {
                    Text(String(localized: "Rooms"))
                        .font(ArkFont.bold(21))
                        .tracking(-0.4)

                    LivingPulseDot(
                        color: store.canSendToRooms ? ArkTheme.emerald : .gray,
                        size: 6,
                        animated: store.canSendToRooms
                    )

                    Spacer()

                    LiquidGlassContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if store.canCreateRooms {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    createRoomSession = CreateRoomSession()
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .frame(width: 36, height: 36)
                                        .liquidGlassCircle(interactive: true)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(String(localized: "New Collaboration Room"))
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 10)
                }
            }
        }
        .onChange(of: createRoomRequest) { _, _ in
            guard store.canCreateRooms else { return }
            createRoomSession = CreateRoomSession()
        }
        .sheet(item: $createRoomSession) { session in
            CreateRoomSheet(store: store) { roomId in
                onSelectRoom(roomId)
            }
            .id(session.id)
        }
        .alert(
            String(localized: "BotList.Rename.Title", defaultValue: "Rename"),
            isPresented: Binding(
                get: { pendingRenameRoomId != nil },
                set: { if !$0 { pendingRenameRoomId = nil } }
            )
        ) {
            TextField(
                String(localized: "BotList.Rename.Placeholder", defaultValue: "Name"),
                text: $renameText
            )
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingRenameRoomId = nil
            }
            Button(String(localized: "BotList.Rename.Save", defaultValue: "Save")) {
                if let targetId = pendingRenameRoomId {
                    store.renameLocalRoom(roomId: targetId, to: renameText)
                }
                pendingRenameRoomId = nil
            }
        } message: {
            Text(String(localized: "Room.Rename.Message", defaultValue: "Only changes the room name on this iPhone."))
        }
    }

    /// Empty rooms list. Scrolls (and pull-to-refreshes) inside its area so the drawer's header and
    /// bottom bar stay pinned. In the drawer the create action lives only in the bottom bar.
    private var emptyState: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(ArkTheme.subtleFill)
                        .overlay(Circle().strokeBorder(ArkTheme.hairline, lineWidth: 0.8))
                        .frame(width: 64, height: 64)
                    Image(systemName: BotLoftTab.rooms.icon)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(ArkTheme.accent)
                }
                .padding(.top, embedded ? 36 : 56)
                .padding(.bottom, 4)

                Text(String(localized: "Rooms.Empty.Title", defaultValue: "No Rooms Yet"))
                    .font(ArkFont.bold(17))

                Text(String(localized: "Rooms.Empty.OnDeviceSubtitle", defaultValue: "Create a group chat with your signed-in AI agents right on this iPhone."))
                    .font(ArkFont.regular(13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                if !embedded {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        createRoomSession = CreateRoomSession()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "plus")
                            Text(String(localized: "New Collaboration Room"))
                        }
                        .font(ArkFont.semibold(13))
                        .foregroundStyle(ArkTheme.onInk)
                        .padding(.horizontal, 18)
                        .frame(height: 40)
                        .background(ArkTheme.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .liquidGlassScrollEdge()
    }

    /// Flat row on the drawer backdrop (Link Harness style): no card, soft highlight only when current.
    private func roomRow(_ room: SyncedRoom, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 11) {
                RoomAvatarCluster(members: room.members, size: 32)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if room.pinned == true {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                        Text(room.title)
                            .font(ArkFont.semibold(14.5))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if room.updatedAtMs > 0 {
                            Text(Self.formatShortTime(room.updatedAtMs))
                                .font(ArkFont.mono(10))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    HStack(spacing: 6) {
                        roomBadge(RoomReplyMode(roomMode: room.mode).label, color: .secondary)
                        Text(String.localizedStringWithFormat(String(localized: "%lld members"), room.members.count))
                            .font(ArkFont.regular(11))
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            if room.running, let speaker = room.speaker {
                HStack(spacing: 6) {
                    LivingPulseDot(color: ArkTheme.accent, size: 5.5, animated: true)
                    Text(
                        room.turn != nil && RoomReplyMode(roomMode: room.mode) == .auto
                            ? String.localizedStringWithFormat(String(localized: "%@ is replying · Turn %lld/%lld"), speaker, room.turn!, room.turnLimit)
                            : String.localizedStringWithFormat(String(localized: "%@ is replying…"), speaker)
                    )
                    .font(ArkFont.medium(12))
                    .foregroundStyle(ArkTheme.accent)
                    .lineLimit(1)
                }
            } else {
                Text(previewText(for: room))
                    .font(ArkFont.regular(12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            if room.taskCounts.total > 0 {
                RoomTaskProgressBar(counts: room.taskCounts)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(ArkTheme.accent.opacity(0.14))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func roomBadge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(ArkFont.semibold(10))
            .foregroundStyle(color)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.10), in: Capsule())
    }

    private func previewText(for room: SyncedRoom) -> String {
        if let error = room.error, !error.isEmpty { return error }
        if let last = room.messages.last, !last.text.isEmpty {
            let clean = last.text
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "\n", with: " ")
            return last.isUser ? clean : "\(last.author): \(clean)"
        }
        return room.displayText
    }

    static func formatShortTime(_ ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000)
        let fmt = DateFormatter()
        fmt.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM/dd"
        return fmt.string(from: date)
    }
}

struct RoomChatView: View {
    @Bindable var store: BotLoftStore
    let roomId: String
    let onBack: () -> Void
    var backIcon: String = "chevron.left"
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var draft = ""
    @State private var showInspector = false
    @State private var showTasks = false
    @State private var pendingRenameRoomId: String?
    @State private var renameText = ""
    @State private var chromeHeaderBottomY: CGFloat = 0
    @State private var chromeComposerTopY: CGFloat = 0

    private var room: SyncedRoom? {
        store.snapshot.collaborationRooms.first { $0.id == roomId }
    }

    private var mentionSuggestions: [SyncedRoomMember] {
        guard let room else { return [] }
        return RoomMentionAutocomplete.matchingMembers(
            query: RoomMentionAutocomplete.activeQuery(in: draft),
            members: room.members
        )
    }

    var body: some View {
        Group {
            if let room {
                roomCanvas(room)
            } else {
                VStack(spacing: 12) {
                    Text(String(localized: "Room Removed"))
                        .font(ArkFont.medium(14))
                        .foregroundStyle(.secondary)
                    Button(String(localized: "Back"), action: onBack)
                        .font(ArkFont.semibold(13))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ArkTheme.canvas.ignoresSafeArea())
            }
        }
        .sheet(isPresented: $showInspector) {
            if let room {
                RoomInspectorSheet(
                    room: room,
                    onMention: { member in
                        showInspector = false
                        draft = RoomMentionAutocomplete.insertingMention(member: member, into: draft)
                    },
                    onClearMessages: room.isLocalRoom ? {
                        store.clearLocalRoomMessages(roomId: room.id)
                        showInspector = false
                    } : nil,
                    onDeleteRoom: room.isLocalRoom ? {
                        showInspector = false
                        store.deleteLocalRoom(roomId: room.id)
                        onBack()
                    } : nil,
                    addableBots: store.addableRoomBots(roomId: room.id),
                    onAddMember: room.isLocalRoom ? { bot in
                        store.addLocalRoomMember(roomId: room.id, botId: bot.id)
                    } : nil,
                    onRemoveMember: room.isLocalRoom ? { member in
                        store.removeLocalRoomMember(roomId: room.id, botId: member.botId)
                    } : nil,
                    onRetryMember: room.isLocalRoom ? { member in
                        showInspector = false
                        store.retryRoomMember(roomId: room.id, botId: member.botId)
                    } : nil,
                    onStopMember: room.isLocalRoom ? { member in
                        store.stopRoomMember(roomId: room.id, botId: member.botId)
                    } : nil,
                    onChangeMode: room.isLocalRoom ? { mode in
                        store.setLocalRoomMode(roomId: room.id, mode: mode)
                    } : nil
                )
            }
        }
    }

    private func roomCanvas(_ room: SyncedRoom) -> some View {
        let canSend = store.canSendToRoom(room)

        return UIKitRoomCollectionView(room: room)
            .overlay { ChatEdgeScrims(headerBottomY: chromeHeaderBottomY, composerTopY: chromeComposerTopY) }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    LiquidGlassContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button(action: onBack) {
                                Image(systemName: backIcon)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 38, height: 38)
                                    .liquidGlassCircle(interactive: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Back"))

                            VStack(alignment: .leading, spacing: 1) {
                                Text(room.title)
                                    .font(ArkFont.semibold(14.5))
                                    .lineLimit(1)
                                Text(headerSubtitle(for: room))
                                    .font(ArkFont.medium(10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .liquidGlassCapsule(interactive: false)
                            .contextMenu {
                                if room.isLocalRoom {
                                    Button {
                                        renameText = room.title
                                        pendingRenameRoomId = room.id
                                    } label: {
                                        Label(
                                            String(localized: "BotList.Context.Rename", defaultValue: "Rename"),
                                            systemImage: "pencil"
                                        )
                                    }
                                }
                            }
                            .alert(
                                String(localized: "BotList.Rename.Title", defaultValue: "Rename"),
                                isPresented: Binding(
                                    get: { pendingRenameRoomId != nil },
                                    set: { if !$0 { pendingRenameRoomId = nil } }
                                )
                            ) {
                                TextField(
                                    String(localized: "BotList.Rename.Placeholder", defaultValue: "Name"),
                                    text: $renameText
                                )
                                Button(String(localized: "Cancel"), role: .cancel) {
                                    pendingRenameRoomId = nil
                                }
                                Button(String(localized: "BotList.Rename.Save", defaultValue: "Save")) {
                                    if let targetId = pendingRenameRoomId {
                                        store.renameLocalRoom(roomId: targetId, to: renameText)
                                    }
                                    pendingRenameRoomId = nil
                                }
                            } message: {
                                Text(String(localized: "Room.Rename.Message", defaultValue: "Only changes the room name on this iPhone."))
                            }

                            Spacer(minLength: 4)

                            if room.running {
                                Button {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    store.stopRoom(roomId: room.id)
                                } label: {
                                    Image(systemName: "stop.fill")
                                        .font(.system(size: 11.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 36, height: 36)
                                        .liquidGlassCircle(interactive: true, tint: ArkTheme.rose)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(String(localized: "Stop Room"))
                            }

                            Button {
                                showInspector = true
                            } label: {
                                Image(systemName: "person.2.fill")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .frame(width: 38, height: 38)
                                    .liquidGlassCircle(interactive: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Members and Tasks"))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)

                    if !room.goal.isEmpty || room.taskCounts.total > 0 {
                        goalStrip(room)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 6)
                    }

                    if let error = room.error, !error.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                            Text(error)
                                .font(ArkFont.medium(11))
                                .lineLimit(2)
                            Spacer()
                        }
                        .foregroundStyle(ArkTheme.rose)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 4)
                    }

                    // Member chips only appear while a round is running, to show who is replying.
                    // Mentions stay available through the composer's @ button and autocomplete.
                    if room.running {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(room.members) { member in
                                    Button {
                                        draft = RoomMentionAutocomplete.insertingMention(member: member, into: draft)
                                    } label: {
                                        RoomMemberChip(member: member)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!canSend)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 2)
                        }
                    }
                }
                // Keep the header and composer in a readable column on iPad and in landscape.
                .frame(maxWidth: ChatLayoutMetrics.chromeMaxWidth)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { chromeHeaderBottomY = $0 }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if !mentionSuggestions.isEmpty && canSend {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(mentionSuggestions) { member in
                                    Button {
                                        draft = RoomMentionAutocomplete.insertingMention(member: member, into: draft)
                                    } label: {
                                        HStack(spacing: 5) {
                                            RoomMemberAvatar(member: member, size: 18)
                                            Text(member.name)
                                                .font(ArkFont.medium(12))
                                                .foregroundStyle(.primary)
                                            if member.isCoordinator {
                                                Text(String(localized: "Admin"))
                                                    .font(ArkFont.semibold(9.5))
                                                    .foregroundStyle(ArkTheme.prismViolet)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .liquidGlassCapsule(interactive: true)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                        }
                    }

                    LiquidGlassContainer(spacing: 10) {
                        HStack(alignment: .bottom, spacing: 6) {
                            Button {
                                let prefix = draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") ? "" : " "
                                draft += prefix + "@"
                            } label: {
                                Image(systemName: "at")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 32, height: 32)
                                    .background(ArkTheme.subtleFill, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canSend)
                            .padding(.leading, 5)
                            .padding(.vertical, 5)
                            .accessibilityLabel(String(localized: "Mention Member"))

                            TextField(
                                canSend
                                    ? String(localized: "Message room · @ to mention…")
                                    : String(localized: "Room.Local.SignInPrompt", defaultValue: "Sign in to room agents in Settings"),
                                text: $draft,
                                axis: .vertical
                            )
                            .font(ArkFont.regular(15))
                            .lineLimit(1...(verticalSizeClass == .compact ? 3 : 5))
                            .disabled(!canSend)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 10)

                            let ready = canSend && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            Button {
                                let textToSend = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !textToSend.isEmpty else { return }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                draft = ""
                                Task {
                                    await store.sendRoomMessage(roomId: room.id, text: textToSend)
                                }
                            } label: {
                                // Same send button as the single-chat composer.
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(ready ? Color.white : Color.secondary)
                                    .frame(width: 32, height: 32)
                                    .background(
                                        ready ? AnyShapeStyle(ArkTheme.accentGradient) : AnyShapeStyle(ArkTheme.subtleFill),
                                        in: Circle()
                                    )
                                    .animation(.easeOut(duration: 0.15), value: ready)
                            }
                            .buttonStyle(.plain)
                            .disabled(!ready)
                            .keyboardShortcut(.return, modifiers: .command)
                            .padding(5)
                        }
                        .liquidGlassRect(cornerRadius: 26, interactive: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                }
                // Keep the header and composer in a readable column on iPad and in landscape.
                .frame(maxWidth: ChatLayoutMetrics.chromeMaxWidth)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { chromeComposerTopY = $0 }
            }
            .background { ArkBackdrop() }
    }

    private func goalStrip(_ room: SyncedRoom) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    showTasks.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: room.isFinal ? "checkmark.seal.fill" : "target")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(room.isFinal ? ArkTheme.emerald : ArkTheme.accent)
                    Text(room.goal.isEmpty ? room.title : room.goal)
                        .font(ArkFont.medium(12))
                        .foregroundStyle(.primary)
                        .lineLimit(showTasks ? 4 : 1)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if room.taskCounts.total > 0 {
                        Text("\(room.taskCounts.done)/\(room.taskCounts.total)")
                            .font(ArkFont.mono(10.5))
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: showTasks ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)

            if room.taskCounts.total > 0 {
                RoomTaskProgressBar(counts: room.taskCounts)
            }

            if showTasks && !room.tasks.isEmpty {
                Divider().overlay(ArkTheme.hairline)
                ForEach(room.tasks.suffix(8)) { task in
                    RoomTaskRow(task: task)
                }
            }
        }
        .padding(11)
        .liquidGlassCard(cornerRadius: 16)
    }

    private func headerSubtitle(for room: SyncedRoom) -> String {
        let mode = RoomReplyMode(roomMode: room.mode)
        // Only relay counts turns against the room's turn limit.
        if room.running, let turn = room.turn, mode == .auto {
            return String.localizedStringWithFormat(String(localized: "Turn %lld/%lld · %lld members"), turn, room.turnLimit, room.members.count)
        }
        if room.isLocalRoom || store.canSendToRoom(room) {
            if room.isLocalRoom {
                let modeLabel = mode.label
                return String.localizedStringWithFormat(
                    String(localized: "Room.Local.HeaderMode", defaultValue: "%@ · %lld members"),
                    modeLabel,
                    room.members.count
                )
            }
            return String.localizedStringWithFormat(
                String(localized: "Room.Local.HeaderOnDevice", defaultValue: "On-Device · %lld members"),
                room.members.count
            )
        }
        return String.localizedStringWithFormat(String(localized: "Offline · %lld members"), room.members.count)
    }
}

struct RoomAvatarCluster: View {
    let members: [SyncedRoomMember]
    var size: CGFloat = 32

    var body: some View {
        let shown = Array(members.prefix(3))
        let width = shown.count <= 1 ? size : size + CGFloat(shown.count - 1) * (size * 0.55)
        ZStack(alignment: .leading) {
            if shown.isEmpty {
                Image(systemName: "person.3.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
                    .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
            } else {
                ForEach(Array(shown.enumerated()), id: \.element.id) { idx, member in
                    RoomMemberAvatar(member: member, size: size)
                        .overlay(
                            RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                                .strokeBorder(ArkTheme.surface, lineWidth: 2)
                        )
                        .offset(x: CGFloat(idx) * (size * 0.55))
                        .zIndex(Double(shown.count - idx))
                }
            }
        }
        .frame(width: width, height: size, alignment: .leading)
    }
}

struct RoomMemberAvatar: View {
    let member: SyncedRoomMember
    var size: CGFloat = 32

    /// Same monochrome mark tile as the chat list; unknown runtimes fall back to the shared SF Symbol.
    var body: some View {
        AgentMarkTile(platform: member.platform, size: size)
            .accessibilityLabel(member.name)
    }
}

struct RoomMemberChip: View {
    let member: SyncedRoomMember

    private var stateColor: Color {
        switch member.state {
        case "working": return ArkTheme.accent
        case "waiting": return ArkTheme.amber
        case "done": return ArkTheme.emerald
        case "failed": return ArkTheme.rose
        default: return .secondary.opacity(0.4)
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(stateColor)
                .frame(width: 6, height: 6)
            Text(member.name)
                .font(ArkFont.medium(11.5))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if member.isCoordinator {
                Image(systemName: "crown.fill")
                    .font(.system(size: 8.5))
                    .foregroundStyle(ArkTheme.amber)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(ArkTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(ArkTheme.hairline, lineWidth: 0.8))
    }
}

struct RoomTaskProgressBar: View {
    let counts: SyncedRoomTaskCounts

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { geo in
                let total = max(1, counts.total)
                HStack(spacing: 2) {
                    if counts.done > 0 {
                        Capsule()
                            .fill(ArkTheme.emerald)
                            .frame(width: geo.size.width * CGFloat(counts.done) / CGFloat(total))
                    }
                    if counts.working > 0 {
                        Capsule()
                            .fill(ArkTheme.accent)
                            .frame(width: geo.size.width * CGFloat(counts.working) / CGFloat(total))
                    }
                    if counts.failed > 0 {
                        Capsule()
                            .fill(ArkTheme.rose)
                            .frame(width: geo.size.width * CGFloat(counts.failed) / CGFloat(total))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ArkTheme.subtleFill, in: Capsule())
            }
            .frame(height: 4)

            Text(String.localizedStringWithFormat(String(localized: "%lld open · %lld done"), counts.open, counts.done))
                .font(ArkFont.mono(9.5))
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
    }
}

struct RoomTaskRow: View {
    let task: SyncedRoomTask

    private var icon: (String, Color) {
        switch task.state {
        case "working": return ("arrow.triangle.2.circlepath", ArkTheme.accent)
        case "done": return ("checkmark.circle.fill", ArkTheme.emerald)
        case "failed": return ("xmark.circle.fill", ArkTheme.rose)
        default: return ("clock", .secondary)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon.0)
                .font(.system(size: 11))
                .foregroundStyle(icon.1)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.assigneeName)
                    .font(ArkFont.semibold(11))
                    .foregroundStyle(.primary)
                Text(task.prompt)
                    .font(ArkFont.regular(11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
        }
    }
}

private struct RoomInspectorSheet: View {
    let room: SyncedRoom
    let onMention: (SyncedRoomMember) -> Void
    var onClearMessages: (() -> Void)? = nil
    var onDeleteRoom: (() -> Void)? = nil
    var addableBots: [SyncedBot] = []
    var onAddMember: ((SyncedBot) -> Void)? = nil
    var onRemoveMember: ((SyncedRoomMember) -> Void)? = nil
    var onRetryMember: ((SyncedRoomMember) -> Void)? = nil
    var onStopMember: ((SyncedRoomMember) -> Void)? = nil
    var onChangeMode: ((RoomReplyMode) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(String(localized: "Members")) {
                    ForEach(room.members) { member in
                        HStack(spacing: 10) {
                            RoomMemberAvatar(member: member, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(member.name)
                                        .font(ArkFont.semibold(13.5))
                                    if member.isCoordinator {
                                        Text(String(localized: "Admin"))
                                            .font(ArkFont.semibold(9.5))
                                            .foregroundStyle(ArkTheme.prismViolet)
                                    }
                                }
                                Text(member.detail ?? stateLabel(member.state))
                                    .font(ArkFont.regular(11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if member.state == "working", let onStopMember {
                                Button(String(localized: "Room.Member.Stop", defaultValue: "Stop")) {
                                    onStopMember(member)
                                }
                                .font(ArkFont.semibold(12))
                                .foregroundStyle(ArkTheme.rose)
                                .buttonStyle(.borderless)
                            } else if member.state == "failed", !room.running, let onRetryMember {
                                Button(String(localized: "Room.Member.Retry", defaultValue: "Retry")) {
                                    onRetryMember(member)
                                }
                                .font(ArkFont.semibold(12))
                                .buttonStyle(.borderless)
                            } else {
                                Button(String(localized: "Mention")) {
                                    onMention(member)
                                }
                                .font(ArkFont.semibold(12))
                                .buttonStyle(.borderless)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if let onRemoveMember, !room.running, room.members.count > CreateRoomRequest.minMembers {
                                Button(role: .destructive) {
                                    onRemoveMember(member)
                                } label: {
                                    Label(
                                        String(localized: "Room.Member.Remove", defaultValue: "Remove"),
                                        systemImage: "person.badge.minus"
                                    )
                                }
                            }
                        }
                    }
                    if let onAddMember, !addableBots.isEmpty {
                        Menu {
                            ForEach(addableBots) { bot in
                                Button(BotDisplayName.dedupe(bot.name)) {
                                    onAddMember(bot)
                                }
                            }
                        } label: {
                            Label(
                                String(localized: "Room.Member.Add", defaultValue: "Add Member"),
                                systemImage: "person.badge.plus"
                            )
                        }
                    }
                }

                if let onChangeMode {
                    Section(String(localized: "Reply Mode")) {
                        Picker(
                            String(localized: "Reply Mode"),
                            selection: Binding(
                                get: { RoomReplyMode(roomMode: room.mode) },
                                set: { onChangeMode($0) }
                            )
                        ) {
                            ForEach(RoomReplyMode.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .disabled(room.running)

                        Text(RoomReplyMode(roomMode: room.mode).summary)
                            .font(ArkFont.regular(12))
                            .foregroundStyle(.secondary)
                    }
                }

                if !room.tasks.isEmpty {
                    Section(String(localized: "Tasks")) {
                        ForEach(room.tasks) { task in
                            RoomTaskRow(task: task)
                                .padding(.vertical, 2)
                        }
                    }
                }

                if onClearMessages != nil || onDeleteRoom != nil {
                    Section {
                        if let onClearMessages {
                            Button {
                                onClearMessages()
                            } label: {
                                Label(String(localized: "Room.Local.ClearMessages", defaultValue: "Clear Chat History"), systemImage: "eraser")
                            }
                        }
                        if let onDeleteRoom {
                            Button(role: .destructive) {
                                onDeleteRoom()
                            } label: {
                                Label(String(localized: "Room.Local.Delete", defaultValue: "Delete Room"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle(room.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func stateLabel(_ state: String) -> String {
        switch state {
        case "working": return String(localized: "Working")
        case "waiting": return String(localized: "Queued")
        case "done": return String(localized: "Done")
        case "failed": return String(localized: "Failed")
        default: return String(localized: "Idle")
        }
    }
}

struct CreateRoomSheet: View {
    @Bindable var store: BotLoftStore
    let onCreated: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var goal = ""
    @State private var selectedIds: [String] = []
    @State private var mode: RoomReplyMode = .auto
    @State private var turnLimit = CreateRoomRequest.defaultTurnLimit
    @State private var commanderRounds = 2
    @State private var creating = false
    @State private var errorMessage: String?
    @State private var requestTracker = RoomCreateRequestTracker()

    private var eligibleBots: [SyncedBot] { store.eligibleRoomBots }

    private var placeholderTitle: String {
        let names = selectedIds.compactMap { id in eligibleBots.first { $0.id == id }.map { store.displayName(for: $0) } }
        if names.count >= 2 {
            return String.localizedStringWithFormat(
                String(localized: "Room name (default: %@)"),
                names.joined(separator: " · ")
            )
        }
        return String(localized: "Room name (optional)")
    }

    private func toggleBot(_ botId: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        errorMessage = nil
        if let idx = selectedIds.firstIndex(of: botId) {
            selectedIds.remove(at: idx)
        } else if selectedIds.count < CreateRoomRequest.maxMembers {
            selectedIds.append(botId)
        }
    }

    private func submit() {
        guard !creating else { return }
        creating = true
        errorMessage = nil
        // A commander room keeps its number of rounds in the turn limit.
        let effectiveTurnLimit = mode == .commander ? commanderRounds : turnLimit
        let requestId = requestTracker.clientRequestId(
            title: title,
            goal: goal,
            memberIds: selectedIds,
            mode: mode,
            turnLimit: effectiveTurnLimit
        )
        Task {
            do {
                let roomId = try await store.createRoom(
                    title: title,
                    goal: goal,
                    memberIds: selectedIds,
                    mode: mode,
                    turnLimit: effectiveTurnLimit,
                    clientRequestId: requestId
                )
                creating = false
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    onCreated(roomId)
                }
            } catch {
                creating = false
                errorMessage = error.localizedDescription
            }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ArkBackdrop()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "New Collaboration Room"))
                                .font(ArkFont.bold(20))
                                .tracking(-0.4)
                            Text(String(localized: "Creates a room on your paired desktop using its connected bots."))
                                .font(ArkFont.regular(12.5))
                                .foregroundStyle(.secondary)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            TextField(placeholderTitle, text: $title)
                                .font(ArkFont.medium(14))
                                .disabled(creating)
                                .padding(.horizontal, 14)
                                .frame(height: 44)
                                .background(ArkTheme.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .strokeBorder(ArkTheme.hairline, lineWidth: 0.8)
                                )

                            TextField(
                                String(localized: "Goal or first brief (optional, starts the round)"),
                                text: $goal,
                                axis: .vertical
                            )
                            .font(ArkFont.regular(14))
                            .lineLimit(2...5)
                            .disabled(creating)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(ArkTheme.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(ArkTheme.hairline, lineWidth: 0.8)
                            )
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(
                                    String.localizedStringWithFormat(
                                        String(localized: "Choose %lld–%lld members"),
                                        CreateRoomRequest.minMembers,
                                        CreateRoomRequest.maxMembers
                                    )
                                )
                                .font(ArkFont.medium(12))
                                .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(selectedIds.count) / \(CreateRoomRequest.maxMembers)")
                                    .font(ArkFont.mono(11.5))
                                    .foregroundStyle(.secondary)
                            }

                            if eligibleBots.count < CreateRoomRequest.minMembers {
                                Text(String(localized: "Room.Local.NeedTwoWebOrDirectAgents", defaultValue: "Add at least two AI agents (e.g. Hark, Muse, Gemini, Dot, or Grok) to create a local collaboration room."))
                                    .font(ArkFont.regular(12.5))
                                    .foregroundStyle(.secondary)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(ArkTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            if !eligibleBots.isEmpty {
                                ForEach(eligibleBots) { bot in
                                    let orderIndex = selectedIds.firstIndex(of: bot.id)
                                    let checked = orderIndex != nil
                                    let maxReached = !checked && selectedIds.count >= CreateRoomRequest.maxMembers
                                    let account = store.snapshot.accounts[bot.activeAccountId]

                                    Button {
                                        toggleBot(bot.id)
                                    } label: {
                                        HStack(spacing: 10) {
                                            AgentMarkTile(platform: bot.platformId, size: 34)

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(store.displayName(for: bot))
                                                    .font(ArkFont.semibold(13.5))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text(
                                                    [
                                                        bot.platformId.shortLabel,
                                                        bot.isStandaloneWeb
                                                            ? String(localized: "Platform.Tag.WebSession", defaultValue: "Web Session")
                                                            : String(localized: "Platform.Tag.NativeDirect", defaultValue: "Native Direct"),
                                                        account?.handle.isEmpty == false ? account?.handle : nil
                                                    ]
                                                    .compactMap { $0 }
                                                    .joined(separator: " · ")
                                                )
                                                .font(ArkFont.regular(11))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            }

                                            Spacer(minLength: 8)

                                            if let orderIndex {
                                                Text("\(orderIndex + 1)")
                                                    .font(ArkFont.semibold(11))
                                                    .foregroundStyle(ArkTheme.onInk)
                                                    .frame(width: 22, height: 22)
                                                    .background(ArkTheme.ink, in: Circle())
                                            } else {
                                                Circle()
                                                    .strokeBorder(ArkTheme.hairline, lineWidth: 1.2)
                                                    .frame(width: 20, height: 20)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                        .background(
                                            ArkTheme.surface,
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(checked ? ArkTheme.accent.opacity(0.55) : ArkTheme.hairline, lineWidth: 0.9)
                                        )
                                        .opacity(maxReached ? 0.5 : 1)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(creating || maxReached)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            Picker(String(localized: "Reply Mode"), selection: $mode) {
                                ForEach(RoomReplyMode.allCases) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                            .disabled(creating)

                            Text(mode.summary)
                                .font(ArkFont.regular(12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            if mode == .auto {
                                Stepper(
                                    value: $turnLimit,
                                    in: CreateRoomRequest.minTurnLimit...CreateRoomRequest.maxTurnLimit
                                ) {
                                    Text(
                                        String.localizedStringWithFormat(
                                            String(localized: "Turn limit: %lld"),
                                            turnLimit
                                        )
                                    )
                                    .font(ArkFont.medium(13))
                                }
                                .disabled(creating)
                            } else if mode == .commander {
                                Stepper(
                                    value: $commanderRounds,
                                    in: 1...LocalRoomOrchestrator.maxCommanderRounds
                                ) {
                                    Text(
                                        String.localizedStringWithFormat(
                                            String(localized: "Room.Mode.Rounds", defaultValue: "Rounds: %lld"),
                                            commanderRounds
                                        )
                                    )
                                    .font(ArkFont.medium(13))
                                }
                                .disabled(creating)
                            }
                        }
                        .padding(14)
                        .background(ArkTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(ArkTheme.hairline, lineWidth: 0.8)
                        )

                        if let errorMessage, !errorMessage.isEmpty {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(ArkFont.medium(12))
                                .foregroundStyle(ArkTheme.rose)
                        }

                        Button(action: submit) {
                            HStack(spacing: 8) {
                                if creating {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(ArkTheme.onInk)
                                } else {
                                    Image(systemName: "person.3.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                Text(creating ? String(localized: "Creating…") : String(localized: "Create Room"))
                                    .font(ArkFont.semibold(14.5))
                            }
                            .foregroundStyle(ArkTheme.onInk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(ArkTheme.ink, in: Capsule())
                            .opacity(selectedIds.count < CreateRoomRequest.minMembers || creating ? 0.55 : 1)
                        }
                        .buttonStyle(.plain)
                        .disabled(selectedIds.count < CreateRoomRequest.minMembers || creating)
                    }
                    .padding(18)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Close")) { dismiss() }
                        .font(ArkFont.medium(14))
                        .disabled(creating)
                }
            }
            .onChange(of: eligibleBots.map(\.id)) { _, availableIds in
                let available = Set(availableIds)
                selectedIds.removeAll { !available.contains($0) }
            }
        }
        .presentationDetents([.large])
    }
}
