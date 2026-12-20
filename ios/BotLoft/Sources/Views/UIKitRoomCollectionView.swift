import SwiftUI
import UIKit

/// High-performance 120Hz native UIKit UICollectionView backing BotLoft Collaboration Rooms.
/// Mirrors UIKitChatCollectionView with in-place live-reply updates, cached Markdown/base64 media,
/// true cell reuse, and smart bottom-pinning.
struct UIKitRoomCollectionView: UIViewRepresentable {
    let room: SyncedRoom

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ChatCollectionContainerView {
        let container = ChatCollectionContainerView()
        context.coordinator.attach(to: container)
        context.coordinator.apply(room: room)
        return container
    }

    func updateUIView(_ uiView: ChatCollectionContainerView, context: Context) {
        context.coordinator.apply(room: room)
    }

    // MARK: - Row Identifiers

    enum RoomRowID: Hashable, Sendable {
        case empty
        case message(String)
        case liveReply
        case typing
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        private weak var container: ChatCollectionContainerView?
        private var dataSource: UICollectionViewDiffableDataSource<Int, RoomRowID>?

        private var currentRoomId: String = ""
        private var currentRoom: SyncedRoom?
        private var currentMessagesById: [String: SyncedRoomMessage] = [:]
        private var currentLiveReply: SyncedRoomMessage?
        private var currentRowIds: [RoomRowID] = []
        private var hasPerformedInitialScroll = false
        private var isPinnedToBottom = true

        func attach(to container: ChatCollectionContainerView) {
            self.container = container
            let collectionView = container.collectionView
            collectionView.delegate = self

            container.onScrollToBottomTapped = { [weak self] in
                self?.isPinnedToBottom = true
                self?.scrollToBottom(animated: true)
            }

            container.onHeightShrank = { [weak self] in
                guard let self, self.isPinnedToBottom else { return }
                self.scrollToBottom(animated: false)
            }

            let messageReg = UICollectionView.CellRegistration<RoomMessageCell, String> { [weak self] cell, _, messageId in
                guard let self, let message = self.currentMessagesById[messageId] else { return }
                cell.configure(message: message, members: self.currentRoom?.members ?? [])
            }

            let liveReg = UICollectionView.CellRegistration<RoomMessageCell, Void> { [weak self] cell, _, _ in
                guard let self, let live = self.currentLiveReply else { return }
                cell.configure(message: live, members: self.currentRoom?.members ?? [])
            }

            let typingReg = UICollectionView.CellRegistration<RoomTypingCell, Void> { [weak self] cell, _, _ in
                cell.configure(speaker: self?.currentRoom?.speaker)
            }

            let emptyReg = UICollectionView.CellRegistration<RoomEmptyCell, Void> { [weak self] cell, _, _ in
                guard let self, let room = self.currentRoom else { return }
                cell.configure(room: room)
            }

            self.dataSource = UICollectionViewDiffableDataSource<Int, RoomRowID>(
                collectionView: collectionView
            ) { collectionView, indexPath, item in
                switch item {
                case .empty:
                    return collectionView.dequeueConfiguredReusableCell(using: emptyReg, for: indexPath, item: ())
                case .message(let id):
                    return collectionView.dequeueConfiguredReusableCell(using: messageReg, for: indexPath, item: id)
                case .liveReply:
                    return collectionView.dequeueConfiguredReusableCell(using: liveReg, for: indexPath, item: ())
                case .typing:
                    return collectionView.dequeueConfiguredReusableCell(using: typingReg, for: indexPath, item: ())
                }
            }
        }

        func apply(room: SyncedRoom) {
            guard let dataSource, let collectionView = container?.collectionView else { return }

            let switchedRoom = (currentRoomId != room.id)
            if switchedRoom {
                currentRoomId = room.id
                hasPerformedInitialScroll = false
                isPinnedToBottom = true
                container?.setJumpButtonVisible(false, animated: false)
            }

            let previousMap = currentMessagesById
            let previousLive = currentLiveReply
            let previousSpeaker = currentRoom?.speaker
            let previousRowIds = currentRowIds

            currentRoom = room

            var nextMap: [String: SyncedRoomMessage] = Dictionary(minimumCapacity: room.messages.count)
            var nextRowIds: [RoomRowID] = []
            nextRowIds.reserveCapacity(room.messages.count + 2)

            if room.messages.isEmpty {
                nextRowIds.append(.empty)
            } else {
                for message in room.messages {
                    if nextMap[message.id] == nil {
                        nextRowIds.append(.message(message.id))
                    }
                    nextMap[message.id] = message
                }
            }

            let activeLive: SyncedRoomMessage? = {
                if let live = room.liveReply, !live.text.isEmpty {
                    return live
                }
                return nil
            }()

            if activeLive != nil {
                nextRowIds.append(.liveReply)
            } else if room.running {
                nextRowIds.append(.typing)
            }

            currentMessagesById = nextMap
            currentLiveReply = activeLive
            currentRowIds = nextRowIds

            // Fast-path: only liveReply text streamed in place
            if !switchedRoom && previousRowIds == nextRowIds {
                let messagesUnchanged = room.messages.allSatisfy { previousMap[$0.id] == $0 }
                if messagesUnchanged {
                    if let activeLive, activeLive != previousLive,
                       let indexPath = dataSource.indexPath(for: .liveReply),
                       let cell = collectionView.cellForItem(at: indexPath) as? RoomMessageCell {
                        UIView.performWithoutAnimation {
                            cell.configure(message: activeLive, members: room.members)
                            collectionView.collectionViewLayout.invalidateLayout()
                            collectionView.layoutIfNeeded()
                        }
                        if isPinnedToBottom {
                            scrollToBottom(animated: false)
                        }
                        return
                    }
                    if activeLive == nil && room.running && previousSpeaker != room.speaker,
                       let indexPath = dataSource.indexPath(for: .typing),
                       let cell = collectionView.cellForItem(at: indexPath) as? RoomTypingCell {
                        cell.configure(speaker: room.speaker)
                        return
                    }
                    if activeLive == previousLive {
                        return
                    }
                }
            }

            let addedNewMessage = nextMap.count > previousMap.count
            let userJustSent = addedNewMessage && (room.messages.last?.isUser == true)

            var snapshot = NSDiffableDataSourceSnapshot<Int, RoomRowID>()
            snapshot.appendSections([0])
            snapshot.appendItems(nextRowIds, toSection: 0)

            if !switchedRoom {
                let existingSet = Set(previousRowIds)
                var toReconfigure: [RoomRowID] = room.messages.compactMap { msg in
                    let rowId = RoomRowID.message(msg.id)
                    guard existingSet.contains(rowId), previousMap[msg.id] != msg else { return nil }
                    return rowId
                }
                if existingSet.contains(.liveReply), activeLive != nil, activeLive != previousLive {
                    toReconfigure.append(.liveReply)
                }
                if existingSet.contains(.typing), activeLive == nil && room.running && previousSpeaker != room.speaker {
                    toReconfigure.append(.typing)
                }
                if !toReconfigure.isEmpty {
                    snapshot.reconfigureItems(toReconfigure)
                }
            }

            dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                guard let self else { return }
                if !self.hasPerformedInitialScroll {
                    if !room.messages.isEmpty || activeLive != nil || room.running {
                        self.hasPerformedInitialScroll = true
                        self.isPinnedToBottom = true
                        self.scrollToBottom(animated: false)
                    }
                } else if userJustSent {
                    self.isPinnedToBottom = true
                    self.scrollToBottom(animated: true)
                } else if self.isPinnedToBottom {
                    self.scrollToBottom(animated: addedNewMessage && activeLive == nil)
                }
            }
        }

        // MARK: - UIScrollViewDelegate (Smart Bottom Pinning)

        /// True while a programmatic "go to bottom" animation runs, so the jump pill doesn't
        /// flash back mid-scroll and the end-of-animation settle knows to run.
        private var isAutoScrollingToBottom = false

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            let distance = distanceFromBottom(scrollView)
            // Only disengage bottom-pinning when the user is actively dragging/decelerating up.
            if scrollView.isDragging || scrollView.isDecelerating {
                isPinnedToBottom = distance <= 72
            }
            if isAutoScrollingToBottom { return }
            container?.setJumpButtonVisible(distance > 160 && !currentMessagesById.isEmpty, animated: true)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            // The user took over: abandon any pending settle.
            isAutoScrollingToBottom = false
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            guard isAutoScrollingToBottom else { return }
            isAutoScrollingToBottom = false
            // Rows near the end have now self-sized, so contentSize is real: close any gap the
            // estimated heights left (either a strip of blank space or the last bubble under the
            // composer).
            settleAtBottom(animated: true)
        }

        /// The composer / keyboard / safe area changed the bottom inset (SwiftUI's
        /// `safeAreaInset` + keyboard avoidance feed `adjustedContentInset`, not our bounds).
        func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
            guard hasPerformedInitialScroll, isPinnedToBottom else { return }
            scrollToBottom(animated: false)
        }

        private func distanceFromBottom(_ scrollView: UIScrollView) -> CGFloat {
            max(0, bottomOffsetY(scrollView) - scrollView.contentOffset.y)
        }

        /// Offset that puts the end of the content (last row + section bottom padding) right on
        /// the top edge of the bottom inset. `adjustedContentInset` already contains the floating
        /// composer, keyboard and home-indicator safe area exactly once; nothing else is added.
        private func bottomOffsetY(_ scrollView: UIScrollView) -> CGFloat {
            let inset = scrollView.adjustedContentInset
            return max(-inset.top, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        }

        private var lastIndexPath: IndexPath? {
            guard let collectionView = container?.collectionView,
                  collectionView.numberOfSections > 0 else { return nil }
            let count = collectionView.numberOfItems(inSection: 0)
            return count > 0 ? IndexPath(item: count - 1, section: 0) : nil
        }

        private func scrollToBottom(animated: Bool) {
            guard let collectionView = container?.collectionView, !currentRowIds.isEmpty else { return }
            collectionView.layoutIfNeeded()
            container?.setJumpButtonVisible(false, animated: animated)

            guard let last = lastIndexPath else {
                settleAtBottom(animated: false)
                return
            }
            if animated {
                if distanceFromBottom(collectionView) <= 1 {
                    settleAtBottom(animated: false)
                    return
                }
                // scrollToItem lays out (and self-sizes) the destination rows instead of trusting
                // the 64pt estimates in contentSize; the settle afterwards trims the remainder.
                isAutoScrollingToBottom = true
                collectionView.scrollToItem(at: last, at: .bottom, animated: true)
                // If UIKit decided no animation was needed there is no end callback; don't leave
                // the flag stuck (it would keep the jump pill hidden).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                    guard let self, self.isAutoScrollingToBottom else { return }
                    self.isAutoScrollingToBottom = false
                    self.settleAtBottom(animated: true)
                }
            } else {
                isAutoScrollingToBottom = false
                collectionView.scrollToItem(at: last, at: .bottom, animated: false)
                collectionView.layoutIfNeeded()
                settleAtBottom(animated: false)
            }
        }

        private func settleAtBottom(animated: Bool) {
            guard let collectionView = container?.collectionView else { return }
            collectionView.layoutIfNeeded()
            let target = bottomOffsetY(collectionView)
            guard abs(collectionView.contentOffset.y - target) > 0.5 else { return }
            let apply = { collectionView.contentOffset = CGPoint(x: 0, y: target) }
            if animated {
                UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction], animations: apply)
            } else {
                apply()
            }
        }
    }
}

// MARK: - Native UIKit Room Message Cell

private final class RoomMessageCell: UICollectionViewCell {
    private let noticeContainer = UIView()
    private let noticeLabel = UILabel()

    private let rowStack = UIStackView()
    private let avatarContainer = UIView()
    private let avatarImageView = UIImageView()
    private let avatarSymbolView = UIImageView()
    private let columnStack = UIStackView()

    private let authorRow = UIStackView()
    private let authorNameLabel = UILabel()
    private let platformBadge = UILabel()
    private let finalBadge = UILabel()

    private let mediaStack = UIStackView()
    private let bubbleView = UIView()
    private let messageTextView = UITextView()
    private let footerLabel = UILabel()

    private var rowLeadingConstraint: NSLayoutConstraint!
    private var rowTrailingConstraint: NSLayoutConstraint!
    private var rowLeadingMinConstraint: NSLayoutConstraint!
    private var rowTrailingMinConstraint: NSLayoutConstraint!
    private var noticeBottomConstraint: NSLayoutConstraint!
    private var rowBottomConstraint: NSLayoutConstraint!

    private var currentMessageId: String = ""
    private var currentIsUser: Bool = false
    private var currentIsFinal: Bool = false
    private var currentBodyText: String = ""
    private var currentMedia: [SyncedMediaPart]?
    private var imageDecodeTasks: [Task<Void, Never>] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        // Centered notice pill
        noticeContainer.backgroundColor = ArkTheme.uiSubtleFill
        noticeContainer.layer.cornerRadius = 11
        noticeContainer.layer.cornerCurve = .continuous
        noticeContainer.translatesAutoresizingMaskIntoConstraints = false
        noticeContainer.isHidden = true
        contentView.addSubview(noticeContainer)

        noticeLabel.font = ArkFont.uiRegular(11)
        noticeLabel.textColor = UIColor.secondaryLabel
        noticeLabel.textAlignment = .center
        noticeLabel.numberOfLines = 0
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        noticeContainer.addSubview(noticeLabel)

        NSLayoutConstraint.activate([
            noticeLabel.topAnchor.constraint(equalTo: noticeContainer.topAnchor, constant: 5),
            noticeLabel.bottomAnchor.constraint(equalTo: noticeContainer.bottomAnchor, constant: -5),
            noticeLabel.leadingAnchor.constraint(equalTo: noticeContainer.leadingAnchor, constant: 12),
            noticeLabel.trailingAnchor.constraint(equalTo: noticeContainer.trailingAnchor, constant: -12),
            noticeContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            noticeContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            noticeContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 20),
            noticeContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -20)
        ])
        noticeBottomConstraint = noticeContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        noticeBottomConstraint.priority = .init(999)
        noticeBottomConstraint.isActive = false

        // Main chat row
        rowStack.axis = .horizontal
        rowStack.alignment = .top
        rowStack.spacing = 8
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rowStack)

        avatarContainer.layer.cornerRadius = 9
        avatarContainer.layer.cornerCurve = .continuous
        avatarContainer.clipsToBounds = true
        avatarContainer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatarContainer.widthAnchor.constraint(equalToConstant: 28),
            avatarContainer.heightAnchor.constraint(equalToConstant: 28)
        ])

        avatarImageView.contentMode = .scaleAspectFit
        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.addSubview(avatarImageView)

        avatarSymbolView.contentMode = .scaleAspectFit
        avatarSymbolView.tintColor = UIColor.secondaryLabel
        avatarSymbolView.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.addSubview(avatarSymbolView)

        NSLayoutConstraint.activate([
            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor, constant: 6.5),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor, constant: -6.5),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor, constant: 6.5),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: -6.5),
            avatarSymbolView.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarSymbolView.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            avatarSymbolView.widthAnchor.constraint(equalToConstant: 13),
            avatarSymbolView.heightAnchor.constraint(equalToConstant: 13)
        ])

        columnStack.axis = .vertical
        columnStack.spacing = 5

        authorRow.axis = .horizontal
        authorRow.alignment = .center
        authorRow.spacing = 6

        authorNameLabel.font = ArkFont.uiSemibold(11.5)
        authorNameLabel.textColor = UIColor.secondaryLabel

        platformBadge.font = ArkFont.uiSemibold(9.5)
        platformBadge.layer.cornerRadius = 8
        platformBadge.clipsToBounds = true

        finalBadge.text = "  \(String(localized: "Final"))  "
        finalBadge.font = ArkFont.uiSemibold(9.5)
        finalBadge.textColor = ArkTheme.uiEmerald
        finalBadge.backgroundColor = ArkTheme.uiEmerald.withAlphaComponent(0.12)
        finalBadge.layer.cornerRadius = 8
        finalBadge.clipsToBounds = true

        authorRow.addArrangedSubview(authorNameLabel)
        authorRow.addArrangedSubview(platformBadge)
        authorRow.addArrangedSubview(finalBadge)

        mediaStack.axis = .vertical
        mediaStack.spacing = 6
        mediaStack.isHidden = true

        bubbleView.layer.cornerCurve = .continuous
        bubbleView.layer.cornerRadius = 16
        bubbleView.clipsToBounds = true

        messageTextView.isEditable = false
        messageTextView.isScrollEnabled = false
        messageTextView.isSelectable = true
        messageTextView.backgroundColor = .clear
        messageTextView.textContainerInset = .zero
        messageTextView.textContainer.lineFragmentPadding = 0
        messageTextView.dataDetectorTypes = [.link]
        messageTextView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.addSubview(messageTextView)

        NSLayoutConstraint.activate([
            messageTextView.topAnchor.constraint(equalTo: bubbleView.topAnchor, constant: 9),
            messageTextView.bottomAnchor.constraint(equalTo: bubbleView.bottomAnchor, constant: -9),
            messageTextView.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12),
            messageTextView.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12)
        ])

        footerLabel.numberOfLines = 2
        footerLabel.isHidden = true

        columnStack.addArrangedSubview(authorRow)
        columnStack.addArrangedSubview(mediaStack)
        columnStack.addArrangedSubview(bubbleView)
        columnStack.addArrangedSubview(footerLabel)

        rowStack.addArrangedSubview(avatarContainer)
        rowStack.addArrangedSubview(columnStack)

        rowLeadingConstraint = rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
        rowTrailingConstraint = rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        rowLeadingMinConstraint = rowStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 44)
        rowTrailingMinConstraint = rowStack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -28)
        rowLeadingMinConstraint.priority = .init(999)
        rowTrailingMinConstraint.priority = .init(999)

        rowBottomConstraint = rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        rowBottomConstraint.priority = .init(999)

        NSLayoutConstraint.activate([
            rowStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            rowBottomConstraint
        ])

        // The text size is a trait too: changing it in Settings re-renders the message.
        registerForTraitChanges(
            [UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]
        ) { (self: Self, _) in
            self.applyBubbleChrome()
            self.refreshTextStyling()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelImageTasks()
        currentMessageId = ""
        currentBodyText = ""
        currentMedia = nil
    }

    private func cancelImageTasks() {
        for task in imageDecodeTasks {
            task.cancel()
        }
        imageDecodeTasks.removeAll(keepingCapacity: true)
    }

    func configure(message: SyncedRoomMessage, members: [SyncedRoomMember]) {
        let sameMessage = (currentMessageId == message.id)
        currentMessageId = message.id

        if message.notice == true {
            noticeContainer.isHidden = false
            rowStack.isHidden = true
            rowBottomConstraint.isActive = false
            noticeBottomConstraint.isActive = true
            noticeLabel.text = message.text
            return
        }

        noticeContainer.isHidden = true
        rowStack.isHidden = false
        noticeBottomConstraint.isActive = false
        rowBottomConstraint.isActive = true

        currentIsUser = message.isUser
        currentIsFinal = (message.final == true)

        avatarContainer.isHidden = message.isUser
        authorRow.isHidden = message.isUser
        columnStack.alignment = message.isUser ? .trailing : .leading

        rowLeadingConstraint.isActive = !message.isUser
        rowTrailingMinConstraint.isActive = !message.isUser
        rowTrailingConstraint.isActive = message.isUser
        rowLeadingMinConstraint.isActive = message.isUser

        if !message.isUser {
            let member = message.authorBotId.flatMap { botId in
                members.first { $0.botId == botId }
            }
            let platform = member?.platform
            authorNameLabel.text = message.author
            if let platform {
                let brand = platform.brandUIColor
                // The badge only adds information when the name does not already say the platform.
                platformBadge.isHidden = message.author.localizedCaseInsensitiveContains(platform.shortLabel)
                platformBadge.text = "  \(platform.shortLabel)  "
                platformBadge.textColor = brand
                platformBadge.backgroundColor = brand.withAlphaComponent(0.10)

                avatarContainer.backgroundColor = AgentMark.uiTileFill
                avatarImageView.image = AgentMark.uiImage(for: platform)
                avatarImageView.tintColor = ArkTheme.uiInk
                avatarImageView.isHidden = false
                avatarSymbolView.isHidden = true
            } else {
                platformBadge.isHidden = true
                avatarContainer.backgroundColor = AgentMark.uiTileFill
                avatarImageView.isHidden = true
                avatarSymbolView.image = UIImage(systemName: AgentMark.fallbackSymbol)
                avatarSymbolView.tintColor = ArkTheme.uiInk
                avatarSymbolView.isHidden = false
            }
            finalBadge.isHidden = !currentIsFinal
        }

        if !sameMessage || currentMedia != message.media {
            currentMedia = message.media
            rebuildMedia(message.media, messageId: message.id)
        }

        let cleaned = Self.stripFinalPrefix(message.text)
        if cleaned.isEmpty {
            bubbleView.isHidden = true
            currentBodyText = ""
        } else {
            bubbleView.isHidden = false
            applyBubbleChrome()
            if !sameMessage || currentBodyText != cleaned {
                currentBodyText = cleaned
                refreshTextStyling()
            }
        }

        if let error = message.error, !error.isEmpty {
            footerLabel.isHidden = false
            footerLabel.font = ArkFont.uiMedium(11)
            footerLabel.textColor = ArkTheme.uiRose
            footerLabel.text = "⚠︎ \(error)"
        } else if message.isUser && message.delivery == "sending" {
            footerLabel.isHidden = false
            footerLabel.font = ArkFont.uiMono(10)
            footerLabel.textColor = UIColor.tertiaryLabel
            footerLabel.text = String(localized: "Sending")
        } else {
            footerLabel.isHidden = true
            footerLabel.text = nil
        }
    }

    private func applyBubbleChrome() {
        if currentIsUser {
            bubbleView.backgroundColor = ArkTheme.uiUserBubble
            bubbleView.layer.cornerRadius = 20
            bubbleView.layer.borderWidth = 0
            bubbleView.layer.borderColor = UIColor.clear.cgColor
            bubbleView.layer.maskedCorners = [
                .layerMinXMinYCorner, .layerMaxXMinYCorner,
                .layerMinXMaxYCorner, .layerMaxXMaxYCorner
            ]
        } else {
            bubbleView.backgroundColor = ArkTheme.uiSurface
            bubbleView.layer.cornerRadius = 18
            if currentIsFinal {
                bubbleView.layer.borderWidth = 0.9
                bubbleView.layer.borderColor = ArkTheme.uiEmerald.withAlphaComponent(0.45).cgColor
            } else {
                bubbleView.layer.borderWidth = 0.65
                bubbleView.layer.borderColor = ArkTheme.uiHairline.cgColor
            }
            bubbleView.layer.maskedCorners = [
                .layerMinXMinYCorner, .layerMaxXMinYCorner,
                .layerMinXMaxYCorner, .layerMaxXMaxYCorner
            ]
        }
    }

    private func refreshTextStyling() {
        guard !currentBodyText.isEmpty else { return }
        let isDark = traitCollection.userInterfaceStyle == .dark
        let colorSig = (isDark ? "dark-" : "light-") + ArkTheme.paletteSignature
        let textColor = UIColor.label
        let linkColor = ArkTheme.uiAccent
        messageTextView.attributedText = RenderCache.shared.markdownAttributedString(
            for: currentBodyText,
            isUser: currentIsUser,
            fontSize: ArkFont.scaled(14.5),
            lineSpacing: 3.5,
            textColor: textColor,
            linkColor: linkColor,
            colorSignature: colorSig
        )
        messageTextView.linkTextAttributes = [
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
    }

    private func rebuildMedia(_ media: [SyncedMediaPart]?, messageId: String) {
        cancelImageTasks()
        for sub in mediaStack.arrangedSubviews {
            mediaStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        guard let media, !media.isEmpty else {
            mediaStack.isHidden = true
            return
        }
        mediaStack.isHidden = false

        for part in media {
            if let cached = RenderCache.shared.cachedImage(for: part.path) {
                mediaStack.addArrangedSubview(makeRoomImageView(image: cached))
            } else if part.path.hasPrefix("data:image/") {
                let iv = makeRoomImageView(image: nil)
                mediaStack.addArrangedSubview(iv)
                let rawPath = part.path
                let task = Task { [weak self, weak iv] in
                    guard let decoded = await RenderCache.shared.decodeImageAsync(for: rawPath) else { return }
                    guard !Task.isCancelled, let self, self.currentMessageId == messageId, let iv else { return }
                    iv.image = decoded
                }
                imageDecodeTasks.append(task)
            } else {
                let label = UILabel()
                label.font = ArkFont.uiRegular(11)
                label.textColor = UIColor.secondaryLabel
                label.text = "📎 \(part.name ?? String(localized: "Attachment"))"
                mediaStack.addArrangedSubview(label)
            }
        }
    }

    private func makeRoomImageView(image: UIImage?) -> UIImageView {
        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.backgroundColor = ArkTheme.uiSubtleFill
        iv.layer.cornerRadius = 12
        iv.layer.cornerCurve = .continuous
        iv.clipsToBounds = true
        iv.translatesAutoresizingMaskIntoConstraints = false
        let w = iv.widthAnchor.constraint(lessThanOrEqualToConstant: 220)
        let h = iv.heightAnchor.constraint(lessThanOrEqualToConstant: 220)
        w.priority = .init(999)
        h.priority = .init(999)
        NSLayoutConstraint.activate([w, h])
        return iv
    }

    private static func stripFinalPrefix(_ raw: String) -> String {
        raw.replacingOccurrences(
            of: #"^\s*\[FINAL\]\s*"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
    }
}

private final class RoomTypingCell: UICollectionViewCell {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)

        spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        spinner.startAnimating()

        label.font = ArkFont.uiMedium(12)
        label.textColor = UIColor.secondaryLabel

        row.addArrangedSubview(spinner)
        row.addArrangedSubview(label)

        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = .init(999)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor),
            bottom
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(speaker: String?) {
        spinner.startAnimating()
        if let speaker {
            label.text = String.localizedStringWithFormat(String(localized: "%@ is thinking…"), speaker)
        } else {
            label.text = String(localized: "Coordinating…")
        }
    }
}

private final class RoomEmptyCell: UICollectionViewCell {
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        titleLabel.font = ArkFont.uiSemibold(15)
        titleLabel.textColor = UIColor.label
        titleLabel.textAlignment = .center

        subtitleLabel.font = ArkFont.uiRegular(12)
        subtitleLabel.textColor = UIColor.secondaryLabel
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(subtitleLabel)

        let bottom = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -24)
        bottom.priority = .init(999)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 48),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -28),
            bottom
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(room: SyncedRoom) {
        titleLabel.text = room.title
        subtitleLabel.text = room.mode == "manual"
            ? String(localized: "Manual mode: @mention a member below to assign a task.")
            : String(localized: "Send a brief to start the collaboration round.")
    }
}
