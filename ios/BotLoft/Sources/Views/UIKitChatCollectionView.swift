import SwiftUI
import UIKit

/// High-performance 120Hz native UIKit UICollectionView backing 1-to-1 BotLoft chats.
/// Uses true cell reuse, diffable data source with `reconfigureItems`, in-place streaming updates,
/// cached Markdown/base64 rendering, and smart bottom-pinning that never fights user scroll gestures.
struct UIKitChatCollectionView: UIViewRepresentable {
    let bot: SyncedBot
    let botStatus: ConnectionStatus
    let messages: [SyncedMessage]
    let isTyping: Bool
    let onOpenImage: (UIImage) -> Void
    let onOpenVideo: (SyncedMediaPart) -> Void
    /// A file card in a reply was tapped; the file is not on the device yet.
    var onOpenFile: (SyncedMediaPart) -> Void = { _ in }
    var onRefresh: (() async -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenImage: onOpenImage, onOpenVideo: onOpenVideo, onOpenFile: onOpenFile, onRefresh: onRefresh)
    }

    func makeUIView(context: Context) -> ChatCollectionContainerView {
        let container = ChatCollectionContainerView()
        context.coordinator.attach(to: container)
        context.coordinator.updateRefreshHandler(onRefresh)
        context.coordinator.apply(bot: bot, botStatus: botStatus, messages: messages, isTyping: isTyping)
        return container
    }

    func updateUIView(_ uiView: ChatCollectionContainerView, context: Context) {
        context.coordinator.onOpenImage = onOpenImage
        context.coordinator.onOpenVideo = onOpenVideo
        context.coordinator.onOpenFile = onOpenFile
        context.coordinator.updateRefreshHandler(onRefresh)
        context.coordinator.apply(bot: bot, botStatus: botStatus, messages: messages, isTyping: isTyping)
    }

    // MARK: - Row Identifiers

    enum ChatRowID: Hashable, Sendable {
        case empty
        case message(String)
        case typing
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        var onOpenImage: (UIImage) -> Void
        var onOpenVideo: (SyncedMediaPart) -> Void
        var onOpenFile: (SyncedMediaPart) -> Void
        var onRefresh: (() async -> Void)?

        private weak var container: ChatCollectionContainerView?
        private var dataSource: UICollectionViewDiffableDataSource<Int, ChatRowID>?
        private let refreshControl = UIRefreshControl()

        private var currentBotId: String = ""
        private var currentBot: SyncedBot?
        private var currentBotStatus: ConnectionStatus = .offline
        private var currentMessagesById: [String: SyncedMessage] = [:]
        private var currentRowIds: [ChatRowID] = []
        private var hasPerformedInitialScroll = false
        private var isPinnedToBottom = true

        init(
            onOpenImage: @escaping (UIImage) -> Void,
            onOpenVideo: @escaping (SyncedMediaPart) -> Void,
            onOpenFile: @escaping (SyncedMediaPart) -> Void,
            onRefresh: (() async -> Void)?
        ) {
            self.onOpenImage = onOpenImage
            self.onOpenVideo = onOpenVideo
            self.onOpenFile = onOpenFile
            self.onRefresh = onRefresh
            super.init()
            refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        }

        func updateRefreshHandler(_ handler: (() async -> Void)?) {
            onRefresh = handler
            guard let collectionView = container?.collectionView else { return }
            if handler != nil {
                if collectionView.refreshControl !== refreshControl {
                    collectionView.refreshControl = refreshControl
                }
            } else if collectionView.refreshControl != nil {
                refreshControl.endRefreshing()
                collectionView.refreshControl = nil
            }
        }

        @objc private func handlePullToRefresh() {
            guard let handler = onRefresh else {
                refreshControl.endRefreshing()
                return
            }
            Task { @MainActor [weak self] in
                await handler()
                self?.refreshControl.endRefreshing()
            }
        }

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

            let messageReg = UICollectionView.CellRegistration<ChatMessageCell, String> { [weak self] cell, _, messageId in
                guard let self, let message = self.currentMessagesById[messageId] else { return }
                cell.configure(
                    message: message,
                    onOpenImage: self.onOpenImage,
                    onOpenVideo: self.onOpenVideo,
                    onOpenFile: self.onOpenFile
                )
            }

            let typingReg = UICollectionView.CellRegistration<ChatTypingCell, Void> { cell, _, _ in
                cell.startAnimating()
            }

            let emptyReg = UICollectionView.CellRegistration<ChatEmptyCell, Void> { [weak self] cell, _, _ in
                guard let self, let bot = self.currentBot else { return }
                cell.configure(bot: bot, status: self.currentBotStatus)
            }

            self.dataSource = UICollectionViewDiffableDataSource<Int, ChatRowID>(
                collectionView: collectionView
            ) { collectionView, indexPath, item in
                switch item {
                case .empty:
                    return collectionView.dequeueConfiguredReusableCell(using: emptyReg, for: indexPath, item: ())
                case .message(let id):
                    return collectionView.dequeueConfiguredReusableCell(using: messageReg, for: indexPath, item: id)
                case .typing:
                    return collectionView.dequeueConfiguredReusableCell(using: typingReg, for: indexPath, item: ())
                }
            }
        }

        func apply(bot: SyncedBot, botStatus: ConnectionStatus, messages: [SyncedMessage], isTyping: Bool) {
            guard let dataSource, let collectionView = container?.collectionView else { return }

            let switchedBot = (currentBotId != bot.id)
            if switchedBot {
                currentBotId = bot.id
                hasPerformedInitialScroll = false
                isPinnedToBottom = true
                container?.setJumpButtonVisible(false, animated: false)
            }

            let botHeaderChanged = (currentBot != bot || currentBotStatus != botStatus)
            currentBot = bot
            currentBotStatus = botStatus

            var nextMap: [String: SyncedMessage] = Dictionary(minimumCapacity: messages.count)
            var nextRowIds: [ChatRowID] = []
            nextRowIds.reserveCapacity(messages.count + 2)

            if messages.isEmpty {
                nextRowIds.append(.empty)
            } else {
                for message in messages {
                    if nextMap[message.id] == nil {
                        nextRowIds.append(.message(message.id))
                    }
                    nextMap[message.id] = message
                }
            }
            if isTyping {
                nextRowIds.append(.typing)
            }

            let previousMap = currentMessagesById
            let previousRowIds = currentRowIds
            currentMessagesById = nextMap
            currentRowIds = nextRowIds

            // Fast-path: identical item list, only 1 visible message updated (streaming token delta).
            // Updating the cell in place avoids any diffable snapshot churn or cell flicker.
            if !switchedBot && previousRowIds == nextRowIds {
                var changedMessageIds: [String] = []
                for message in messages {
                    if previousMap[message.id] != message {
                        changedMessageIds.append(message.id)
                    }
                }

                if changedMessageIds.isEmpty {
                    if messages.isEmpty && botHeaderChanged {
                        var snap = dataSource.snapshot()
                        if snap.itemIdentifiers.contains(.empty) {
                            snap.reconfigureItems([.empty])
                            dataSource.apply(snap, animatingDifferences: false)
                        }
                    }
                    return
                }

                if changedMessageIds.count == 1,
                   let updatedId = changedMessageIds.first,
                   let updatedMessage = nextMap[updatedId],
                   let indexPath = dataSource.indexPath(for: .message(updatedId)),
                   let cell = collectionView.cellForItem(at: indexPath) as? ChatMessageCell {
                    UIView.performWithoutAnimation {
                        cell.configure(
                            message: updatedMessage,
                            onOpenImage: onOpenImage,
                            onOpenVideo: onOpenVideo,
                            onOpenFile: onOpenFile
                        )
                        collectionView.collectionViewLayout.invalidateLayout()
                        collectionView.layoutIfNeeded()
                    }
                    if isPinnedToBottom {
                        scrollToBottom(animated: false)
                    }
                    return
                }

                var snap = dataSource.snapshot()
                let itemsToReconfigure = changedMessageIds.map { ChatRowID.message($0) }
                    .filter { snap.itemIdentifiers.contains($0) }
                if !itemsToReconfigure.isEmpty {
                    snap.reconfigureItems(itemsToReconfigure)
                    dataSource.apply(snap, animatingDifferences: false)
                    if isPinnedToBottom {
                        scrollToBottom(animated: false)
                    }
                }
                return
            }

            // Structural update (new message, typing toggled, or switched bot).
            let previousCount = previousMap.count
            let addedNewMessage = nextMap.count > previousCount
            let userJustSent = addedNewMessage && (messages.last?.isUser == true)

            var snapshot = NSDiffableDataSourceSnapshot<Int, ChatRowID>()
            snapshot.appendSections([0])
            snapshot.appendItems(nextRowIds, toSection: 0)

            if !switchedBot {
                let existingSet = Set(previousRowIds)
                let changedExisting: [ChatRowID] = messages.compactMap { msg in
                    let rowId = ChatRowID.message(msg.id)
                    guard existingSet.contains(rowId), previousMap[msg.id] != msg else { return nil }
                    return rowId
                }
                if !changedExisting.isEmpty {
                    snapshot.reconfigureItems(changedExisting)
                }
            }

            dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                guard let self else { return }
                if !self.hasPerformedInitialScroll {
                    if !messages.isEmpty || isTyping {
                        self.hasPerformedInitialScroll = true
                        self.isPinnedToBottom = true
                        self.scrollToBottom(animated: false)
                    }
                } else if userJustSent {
                    self.isPinnedToBottom = true
                    self.scrollToBottom(animated: true)
                } else if self.isPinnedToBottom {
                    self.scrollToBottom(animated: addedNewMessage && !isTyping)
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

// MARK: - Container View (CollectionView + Floating Jump-to-Bottom Pill)

/// Shared width rules for chat and room screens, so messages, header and composer line up
/// in one readable column on wide screens (iPad, landscape) and use the full width on phones.
enum ChatLayoutMetrics {
    static let readableContentWidth: CGFloat = 760
    static let minimumSideInset: CGFloat = 16
    /// Header and composer add their own 14pt padding plus 2pt optical inset per side.
    static let chromeMaxWidth: CGFloat = readableContentWidth + 32

    static func sideInset(forContainerWidth width: CGFloat) -> CGFloat {
        max(minimumSideInset, (width - readableContentWidth) / 2)
    }
}

final class ChatCollectionContainerView: UIView {
    let collectionView: UICollectionView
    var onScrollToBottomTapped: (() -> Void)?
    var onHeightShrank: (() -> Void)?

    private let jumpGlassView: UIVisualEffectView
    private let jumpButton = UIButton(type: .system)
    private var lastBoundsHeight: CGFloat = 0
    private var isJumpVisible = false

    override init(frame: CGRect) {
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .estimated(64)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 14
            let sideInset = ChatLayoutMetrics.sideInset(
                forContainerWidth: environment.container.effectiveContentSize.width
            )
            section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: sideInset, bottom: 10, trailing: sideInset)
            return section
        }
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect()
            glass.isInteractive = true
            self.jumpGlassView = UIVisualEffectView(effect: glass)
        } else {
            self.jumpGlassView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        }
        super.init(frame: frame)

        backgroundColor = .clear
        clipsToBounds = false
        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .interactive
        collectionView.showsVerticalScrollIndicator = true
        collectionView.contentInsetAdjustmentBehavior = .automatic
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.style = .soft
            collectionView.bottomEdgeEffect.style = .soft
        }
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)

        jumpGlassView.layer.cornerRadius = 20
        jumpGlassView.layer.cornerCurve = .continuous
        if #unavailable(iOS 26.0) {
            jumpGlassView.clipsToBounds = true
            jumpGlassView.layer.borderWidth = 0.75
            jumpGlassView.layer.borderColor = ArkTheme.uiHairline.cgColor
        }
        jumpGlassView.alpha = 0
        jumpGlassView.isHidden = true
        jumpGlassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(jumpGlassView)

        let symConfig = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
        jumpButton.setImage(UIImage(systemName: "chevron.down", withConfiguration: symConfig), for: .normal)
        jumpButton.tintColor = UIColor.label
        jumpButton.translatesAutoresizingMaskIntoConstraints = false
        jumpButton.addTarget(self, action: #selector(handleJumpTapped), for: .touchUpInside)
        jumpGlassView.contentView.addSubview(jumpButton)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),

            jumpGlassView.widthAnchor.constraint(equalToConstant: 40),
            jumpGlassView.heightAnchor.constraint(equalToConstant: 40),
            jumpGlassView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),
            // Clear of the composer's bottom fade (ChatEdgeScrims) so the pill never looks dimmed.
            jumpGlassView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -26),

            jumpButton.topAnchor.constraint(equalTo: jumpGlassView.contentView.topAnchor),
            jumpButton.bottomAnchor.constraint(equalTo: jumpGlassView.contentView.bottomAnchor),
            jumpButton.leadingAnchor.constraint(equalTo: jumpGlassView.contentView.leadingAnchor),
            jumpButton.trailingAnchor.constraint(equalTo: jumpGlassView.contentView.trailingAnchor)
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            if #unavailable(iOS 26.0) {
                self.jumpGlassView.layer.borderColor = ArkTheme.uiHairline.cgColor
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if lastBoundsHeight > 0 && bounds.height < lastBoundsHeight - 20 {
            onHeightShrank?()
        }
        lastBoundsHeight = bounds.height
    }

    func setJumpButtonVisible(_ visible: Bool, animated: Bool) {
        guard isJumpVisible != visible else { return }
        isJumpVisible = visible
        if visible {
            jumpGlassView.isHidden = false
        }
        let apply = {
            self.jumpGlassView.alpha = visible ? 1 : 0
            self.jumpGlassView.transform = visible ? .identity : CGAffineTransform(scaleX: 0.85, y: 0.85)
        }
        let done: (Bool) -> Void = { _ in
            if !visible {
                self.jumpGlassView.isHidden = true
            }
        }
        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: apply, completion: done)
        } else {
            apply()
            done(true)
        }
    }

    @objc private func handleJumpTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onScrollToBottomTapped?()
    }
}

// MARK: - Native UIKit Message Cell

private final class ChatMessageCell: UICollectionViewCell {
    private let columnStack = UIStackView()
    private let toolsStack = UIStackView()
    private let mediaStack = UIStackView()
    private let bubbleView = UIView()
    private let messageTextView = UITextView()
    private let footerLabel = UILabel()

    private var leadingEdgeConstraint: NSLayoutConstraint!
    private var trailingEdgeConstraint: NSLayoutConstraint!
    private var leadingMarginConstraint: NSLayoutConstraint!
    private var trailingMarginConstraint: NSLayoutConstraint!
    private var textTopConstraint: NSLayoutConstraint!
    private var textBottomConstraint: NSLayoutConstraint!
    private var textLeadingConstraint: NSLayoutConstraint!
    private var textTrailingConstraint: NSLayoutConstraint!

    private var currentMessageId: String = ""
    private var currentIsUser: Bool = false
    private var currentText: String = ""
    private var currentTools: [SyncedToolCall]?
    private var currentMedia: [SyncedMediaPart]?
    private var imageDecodeTasks: [Task<Void, Never>] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        columnStack.axis = .vertical
        columnStack.spacing = 8
        columnStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(columnStack)

        toolsStack.axis = .vertical
        toolsStack.spacing = 5
        toolsStack.alignment = .leading
        toolsStack.isHidden = true

        mediaStack.axis = .vertical
        mediaStack.spacing = 6
        mediaStack.alignment = .leading
        mediaStack.isHidden = true

        bubbleView.layer.cornerCurve = .continuous
        bubbleView.layer.cornerRadius = 22
        bubbleView.clipsToBounds = true
        bubbleView.translatesAutoresizingMaskIntoConstraints = false

        messageTextView.isEditable = false
        messageTextView.isScrollEnabled = false
        messageTextView.isSelectable = true
        messageTextView.backgroundColor = .clear
        messageTextView.textContainerInset = .zero
        messageTextView.textContainer.lineFragmentPadding = 0
        messageTextView.dataDetectorTypes = [.link]
        messageTextView.adjustsFontForContentSizeCategory = false
        messageTextView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.addSubview(messageTextView)

        textTopConstraint = messageTextView.topAnchor.constraint(equalTo: bubbleView.topAnchor, constant: 11)
        textBottomConstraint = messageTextView.bottomAnchor.constraint(equalTo: bubbleView.bottomAnchor, constant: -11)
        textLeadingConstraint = messageTextView.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 16)
        textTrailingConstraint = messageTextView.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -16)

        NSLayoutConstraint.activate([
            textTopConstraint,
            textBottomConstraint,
            textLeadingConstraint,
            textTrailingConstraint
        ])

        footerLabel.numberOfLines = 2
        footerLabel.isHidden = true

        columnStack.addArrangedSubview(toolsStack)
        columnStack.addArrangedSubview(mediaStack)
        columnStack.addArrangedSubview(bubbleView)
        columnStack.addArrangedSubview(footerLabel)

        leadingEdgeConstraint = columnStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
        trailingEdgeConstraint = columnStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        leadingMarginConstraint = columnStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 54)
        trailingMarginConstraint = columnStack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -10)
        trailingMarginConstraint.priority = .init(999)
        leadingMarginConstraint.priority = .init(999)

        let bottomConstraint = columnStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottomConstraint.priority = .init(999)

        NSLayoutConstraint.activate([
            columnStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            bottomConstraint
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
        currentText = ""
        currentTools = nil
        currentMedia = nil
    }

    private func cancelImageTasks() {
        for task in imageDecodeTasks {
            task.cancel()
        }
        imageDecodeTasks.removeAll(keepingCapacity: true)
    }

    func configure(
        message: SyncedMessage,
        onOpenImage: @escaping (UIImage) -> Void,
        onOpenVideo: @escaping (SyncedMediaPart) -> Void,
        onOpenFile: @escaping (SyncedMediaPart) -> Void
    ) {
        let sameMessage = (currentMessageId == message.id)
        currentMessageId = message.id
        currentIsUser = message.isUser

        // Alignment
        columnStack.alignment = message.isUser ? .trailing : .leading
        mediaStack.alignment = message.isUser ? .trailing : .leading
        leadingEdgeConstraint.isActive = !message.isUser
        trailingMarginConstraint.isActive = !message.isUser
        trailingEdgeConstraint.isActive = message.isUser
        leadingMarginConstraint.isActive = message.isUser

        // Tools (rebuild only when tools changed)
        if !sameMessage || currentTools != message.tools {
            currentTools = message.tools
            rebuildTools(message.tools)
        }

        // Media (rebuild only when media list changed)
        if !sameMessage || currentMedia != message.media {
            currentMedia = message.media
            rebuildMedia(
                message.media,
                messageId: message.id,
                botId: message.botId,
                onOpenImage: onOpenImage,
                onOpenVideo: onOpenVideo,
                onOpenFile: onOpenFile
            )
        }

        // Text bubble
        if message.text.isEmpty {
            bubbleView.isHidden = true
            currentText = ""
        } else {
            bubbleView.isHidden = false
            applyBubbleChrome()
            if !sameMessage || currentText != message.text {
                currentText = message.text
                refreshTextStyling()
            }
        }

        // Footer (error / sending)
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
            // Soft rounded pill matching Agents Anywhere's UserMessageBubble
            bubbleView.backgroundColor = ArkTheme.uiUserBubble
            bubbleView.layer.cornerRadius = 22
            bubbleView.layer.borderWidth = 0
            bubbleView.layer.borderColor = UIColor.clear.cgColor
            bubbleView.layer.maskedCorners = [
                .layerMinXMinYCorner, .layerMaxXMinYCorner,
                .layerMinXMaxYCorner, .layerMaxXMaxYCorner
            ]
            textTopConstraint.constant = 11
            textBottomConstraint.constant = -11
            textLeadingConstraint.constant = 16
            textTrailingConstraint.constant = -16
        } else {
            // Clean borderless editorial reading canvas for assistant responses
            bubbleView.backgroundColor = .clear
            bubbleView.layer.cornerRadius = 0
            bubbleView.layer.borderWidth = 0
            bubbleView.layer.borderColor = UIColor.clear.cgColor
            textTopConstraint.constant = 2
            textBottomConstraint.constant = -2
            textLeadingConstraint.constant = 2
            textTrailingConstraint.constant = -2
        }
    }

    private func refreshTextStyling() {
        guard !currentText.isEmpty else { return }
        let isDark = traitCollection.userInterfaceStyle == .dark
        let colorSig = (isDark ? "dark-" : "light-") + ArkTheme.paletteSignature
        let textColor = UIColor.label
        let linkColor = ArkTheme.uiAccent
        messageTextView.attributedText = RenderCache.shared.markdownAttributedString(
            for: currentText,
            isUser: currentIsUser,
            fontSize: ArkFont.scaled(15.0),
            lineSpacing: 4.0,
            textColor: textColor,
            linkColor: linkColor,
            colorSignature: colorSig
        )
        messageTextView.linkTextAttributes = [
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
    }

    private func rebuildTools(_ tools: [SyncedToolCall]?) {
        for sub in toolsStack.arrangedSubviews {
            toolsStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        guard let tools, !tools.isEmpty else {
            toolsStack.isHidden = true
            return
        }
        toolsStack.isHidden = false
        for tool in tools {
            toolsStack.addArrangedSubview(ChatToolPillView(tool: tool))
        }
    }

    private func rebuildMedia(
        _ media: [SyncedMediaPart]?,
        messageId: String,
        botId: String,
        onOpenImage: @escaping (UIImage) -> Void,
        onOpenVideo: @escaping (SyncedMediaPart) -> Void,
        onOpenFile: @escaping (SyncedMediaPart) -> Void
    ) {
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
            // A file a reply carries: a card that downloads the file when tapped.
            if HarkFileReference.isReference(part.path) {
                mediaStack.addArrangedSubview(
                    ChatMediaPillView(
                        title: part.name ?? String(localized: "File Attachment"),
                        subtitle: String(localized: "Chat.File.TapToDownload", defaultValue: "Tap to download"),
                        iconName: "arrow.down.doc.fill",
                        isSyncing: false,
                        isVideo: false,
                        onTap: { onOpenFile(part) }
                    )
                )
                continue
            }
            let lowerPath = part.path.lowercased()
            let isVideoPart = part.kind == "video"
                || (part.mimeType?.hasPrefix("video/") == true)
                || lowerPath.hasPrefix("data:video/")
                || lowerPath.hasSuffix(".mp4")
                || lowerPath.hasSuffix(".mov")
                || lowerPath.hasSuffix(".webm")

            if part.kind == "image" || (!isVideoPart && lowerPath.hasPrefix("data:image/")) {
                if let cached = RenderCache.shared.cachedImage(for: part.path) {
                    let imgView = ChatImageThumbView(image: cached, onTap: { onOpenImage(cached) })
                    mediaStack.addArrangedSubview(imgView)
                } else if part.path.hasPrefix("data:") || WorkspaceDiskStore.isMediaReference(part.path) {
                    let imgView = ChatImageThumbView(image: nil, onTap: nil)
                    mediaStack.addArrangedSubview(imgView)
                    let rawPath = part.path
                    // Media kept in its own file is read here, when the message is shown.
                    let loadStored: (@Sendable () -> String?)?
                    if WorkspaceDiskStore.isMediaReference(rawPath) {
                        loadStored = { BotLoftStore.storedMediaDataURL(reference: rawPath, botId: botId) }
                    } else {
                        loadStored = nil
                    }
                    let task = Task { [weak self, weak imgView] in
                        guard let decoded = await RenderCache.shared.decodeImageAsync(for: rawPath, load: loadStored) else { return }
                        guard !Task.isCancelled, let self, self.currentMessageId == messageId, let imgView else { return }
                        imgView.setImage(decoded, onTap: { onOpenImage(decoded) })
                    }
                    imageDecodeTasks.append(task)
                } else {
                    let title = part.name ?? (part.path as NSString).lastPathComponent
                    mediaStack.addArrangedSubview(
                        ChatMediaPillView(
                            title: title,
                            subtitle: String(localized: "Syncing image from workspace…"),
                            iconName: "photo",
                            isSyncing: true,
                            isVideo: false,
                            onTap: nil
                        )
                    )
                }
            } else if isVideoPart {
                let ready = part.path.hasPrefix("data:video/") || WorkspaceDiskStore.isMediaReference(part.path)
                let title = part.name ?? (part.path as NSString).lastPathComponent
                mediaStack.addArrangedSubview(
                    ChatMediaPillView(
                        title: title,
                        subtitle: ready ? String(localized: "Tap to Play Video") : String(localized: "Syncing video…"),
                        iconName: "play.fill",
                        isSyncing: !ready,
                        isVideo: true,
                        onTap: ready ? { onOpenVideo(part) } : nil
                    )
                )
            } else {
                let title = part.name ?? (part.path as NSString).lastPathComponent
                mediaStack.addArrangedSubview(
                    ChatMediaPillView(
                        title: title,
                        subtitle: part.mimeType ?? String(localized: "File Attachment"),
                        iconName: "doc.fill",
                        isSyncing: false,
                        isVideo: false,
                        onTap: nil
                    )
                )
            }
        }
    }
}

// MARK: - Lightweight UIKit Subviews (Image Thumb, Media Pill, Tool Pill, Typing, Empty)

private final class ChatImageThumbView: UIView {
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var onTap: (() -> Void)?
    private var heightConstraint: NSLayoutConstraint!
    private var widthConstraint: NSLayoutConstraint!

    init(image: UIImage?, onTap: (() -> Void)?) {
        self.onTap = onTap
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = ArkTheme.uiSubtleFill
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.8
        layer.borderColor = ArkTheme.uiHairline.cgColor
        clipsToBounds = true

        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)

        widthConstraint = widthAnchor.constraint(equalToConstant: 210)
        heightConstraint = heightAnchor.constraint(equalToConstant: 140)
        widthConstraint.priority = .init(999)
        heightConstraint.priority = .init(999)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthConstraint,
            heightConstraint
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        if let image {
            setImage(image, onTap: onTap)
        } else {
            spinner.startAnimating()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setImage(_ image: UIImage, onTap: (() -> Void)?) {
        self.onTap = onTap
        spinner.stopAnimating()
        imageView.image = image
        let maxW: CGFloat = 232
        let maxH: CGFloat = 240
        let rawW = max(1, image.size.width)
        let rawH = max(1, image.size.height)
        let scale = min(maxW / rawW, maxH / rawH, 1.0)
        widthConstraint.constant = max(72, floor(rawW * scale))
        heightConstraint.constant = max(56, floor(rawH * scale))
    }

    @objc private func handleTap() {
        onTap?()
    }
}

private final class ChatMediaPillView: UIView {
    private var onTap: (() -> Void)?

    init(title: String, subtitle: String, iconName: String, isSyncing: Bool, isVideo: Bool, onTap: (() -> Void)?) {
        self.onTap = onTap
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = ArkTheme.uiSurface
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.8
        layer.borderColor = ArkTheme.uiHairline.cgColor

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 9
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        let badge = UIView()
        badge.backgroundColor = isVideo ? ArkTheme.uiInk : ArkTheme.uiSubtleFill
        badge.layer.cornerRadius = 15
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 30),
            badge.heightAnchor.constraint(equalToConstant: 30)
        ])

        if isSyncing {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
            spinner.startAnimating()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(spinner)
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
            ])
        } else {
            let iv = UIImageView(image: UIImage(systemName: iconName))
            iv.contentMode = .scaleAspectFit
            iv.tintColor = isVideo ? ArkTheme.uiOnInk : UIColor.secondaryLabel
            iv.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(iv)
            NSLayoutConstraint.activate([
                iv.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
                iv.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 13),
                iv.heightAnchor.constraint(equalToConstant: 13)
            ])
        }

        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = 1.5

        let titleLabel = UILabel()
        titleLabel.text = title.isEmpty ? String(localized: "Media Attachment") : title
        titleLabel.font = ArkFont.uiMedium(12)
        titleLabel.textColor = UIColor.label
        titleLabel.lineBreakMode = .byTruncatingMiddle

        let subtitleLabel = UILabel()
        subtitleLabel.text = subtitle
        subtitleLabel.font = ArkFont.uiRegular(10.5)
        subtitleLabel.textColor = UIColor.secondaryLabel
        subtitleLabel.lineBreakMode = .byTruncatingTail

        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)

        row.addArrangedSubview(badge)
        row.addArrangedSubview(textStack)

        let maxWidth = widthAnchor.constraint(lessThanOrEqualToConstant: 244)
        maxWidth.priority = .init(999)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8.5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8.5),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            maxWidth
        ])

        if onTap != nil {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            addGestureRecognizer(tap)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleTap() {
        onTap?()
    }
}

private final class ChatToolPillView: UIView {
    private var isExpanded = false
    private let previewLabel = UILabel()
    private let detailLabel = UILabel()
    private let chevronView = UIImageView()
    private let expandable: Bool

    init(tool: SyncedToolCall) {
        let summaryText = tool.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.expandable = !summaryText.isEmpty && (
            tool.name.caseInsensitiveCompare("Thinking") == .orderedSame
                || summaryText.count > 42
                || summaryText.contains("\n")
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = ArkTheme.uiSurface
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.8
        layer.borderColor = ArkTheme.uiHairline.cgColor

        let container = UIStackView()
        container.axis = .vertical
        container.alignment = .fill
        container.spacing = 6
        container.translatesAutoresizingMaskIntoConstraints = false
        addSubview(container)

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 5
        container.addArrangedSubview(row)

        if tool.status == "running" {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
            spinner.startAnimating()
            row.addArrangedSubview(spinner)
        } else {
            let iconName: String
            let tint: UIColor
            switch tool.status {
            case "completed":
                iconName = tool.name.caseInsensitiveCompare("Thinking") == .orderedSame
                    ? "sparkles"
                    : "checkmark.circle.fill"
                tint = tool.name.caseInsensitiveCompare("Thinking") == .orderedSame
                    ? ArkTheme.uiAccent
                    : ArkTheme.uiEmerald
            case "errored", "failed":
                iconName = "xmark.circle.fill"
                tint = ArkTheme.uiRose
            default:
                iconName = "terminal.fill"
                tint = UIColor.secondaryLabel
            }
            let iv = UIImageView(image: UIImage(systemName: iconName))
            iv.tintColor = tint
            iv.contentMode = .scaleAspectFit
            iv.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                iv.widthAnchor.constraint(equalToConstant: 11),
                iv.heightAnchor.constraint(equalToConstant: 11)
            ])
            row.addArrangedSubview(iv)
        }

        let nameLabel = UILabel()
        nameLabel.text = tool.name
        nameLabel.font = ArkFont.uiMono(10.5)
        nameLabel.textColor = UIColor.label
        nameLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(nameLabel)

        if !summaryText.isEmpty {
            let singleLine = summaryText
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            previewLabel.text = singleLine
            previewLabel.font = ArkFont.uiRegular(11)
            previewLabel.textColor = UIColor.secondaryLabel
            previewLabel.lineBreakMode = .byTruncatingTail
            row.addArrangedSubview(previewLabel)
        }

        if expandable {
            chevronView.image = UIImage(systemName: "chevron.down")
            chevronView.tintColor = UIColor.tertiaryLabel
            chevronView.contentMode = .scaleAspectFit
            chevronView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                chevronView.widthAnchor.constraint(equalToConstant: 10),
                chevronView.heightAnchor.constraint(equalToConstant: 10)
            ])
            row.addArrangedSubview(chevronView)

            detailLabel.text = summaryText
            detailLabel.font = ArkFont.uiRegular(12)
            detailLabel.textColor = UIColor.secondaryLabel
            detailLabel.numberOfLines = 0
            detailLabel.lineBreakMode = .byWordWrapping
            detailLabel.isHidden = true
            container.addArrangedSubview(detailLabel)

            isUserInteractionEnabled = true
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleExpanded))
            addGestureRecognizer(tap)
        }

        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            container.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            container.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            container.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9)
        ])
    }

    @objc private func toggleExpanded() {
        guard expandable else { return }
        isExpanded.toggle()
        detailLabel.isHidden = !isExpanded
        previewLabel.isHidden = isExpanded
        chevronView.transform = isExpanded ? CGAffineTransform(rotationAngle: .pi) : .identity
        invalidateIntrinsicContentSize()

        var ancestor = superview
        while let view = ancestor {
            if let cv = view as? UICollectionView {
                cv.performBatchUpdates(nil)
                break
            }
            ancestor = view.superview
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class ChatTypingCell: UICollectionViewCell {
    private let pillView = UIView()
    private var dotLayers: [CALayer] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        pillView.backgroundColor = ArkTheme.uiSurface
        pillView.layer.cornerRadius = 14
        pillView.layer.cornerCurve = .continuous
        pillView.layer.borderWidth = 0.8
        pillView.layer.borderColor = ArkTheme.uiHairline.cgColor
        pillView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(pillView)

        let bottomConstraint = pillView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottomConstraint.priority = .init(999)

        NSLayoutConstraint.activate([
            pillView.topAnchor.constraint(equalTo: contentView.topAnchor),
            pillView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            pillView.widthAnchor.constraint(equalToConstant: 54),
            pillView.heightAnchor.constraint(equalToConstant: 28),
            bottomConstraint
        ])

        for idx in 0..<3 {
            let dot = CALayer()
            dot.backgroundColor = UIColor.secondaryLabel.cgColor
            dot.cornerRadius = 3
            dot.frame = CGRect(x: 13 + CGFloat(idx) * 11, y: 11, width: 6, height: 6)
            dot.opacity = 0.3
            pillView.layer.addSublayer(dot)
            dotLayers.append(dot)
        }

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.pillView.layer.borderColor = ArkTheme.uiHairline.cgColor
            for dot in self.dotLayers {
                dot.backgroundColor = UIColor.secondaryLabel.cgColor
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func startAnimating() {
        for (idx, dot) in dotLayers.enumerated() {
            dot.removeAnimation(forKey: "pulse")
            let anim = CAKeyframeAnimation(keyPath: "opacity")
            anim.values = [0.25, 0.85, 0.25]
            anim.keyTimes = [0, 0.4, 1.0]
            anim.duration = 1.02
            anim.beginTime = CACurrentMediaTime() + Double(idx) * 0.22
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            dot.add(anim, forKey: "pulse")
        }
    }
}

private final class ChatEmptyCell: UICollectionViewCell {
    private let avatarContainer = UIView()
    private let avatarImageView = UIImageView()
    private let emojiLabel = UILabel()
    private let nameLabel = UILabel()
    private let platformBadge = UILabel()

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

        avatarContainer.layer.cornerRadius = 16
        avatarContainer.layer.cornerCurve = .continuous
        avatarContainer.layer.borderWidth = 0.8
        avatarContainer.layer.borderColor = ArkTheme.uiHairline.cgColor
        avatarContainer.clipsToBounds = true
        avatarContainer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatarContainer.widthAnchor.constraint(equalToConstant: 52),
            avatarContainer.heightAnchor.constraint(equalToConstant: 52)
        ])

        avatarImageView.contentMode = .scaleAspectFit
        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.addSubview(avatarImageView)

        emojiLabel.font = .systemFont(ofSize: 24)
        emojiLabel.textAlignment = .center
        emojiLabel.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.addSubview(emojiLabel)

        NSLayoutConstraint.activate([
            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor, constant: 13),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor, constant: -13),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor, constant: 13),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: -13),
            emojiLabel.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            emojiLabel.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor)
        ])

        nameLabel.font = ArkFont.uiSemibold(15)
        nameLabel.textColor = UIColor.label

        platformBadge.font = ArkFont.uiSemibold(10.5)
        platformBadge.textAlignment = .center
        platformBadge.layer.cornerRadius = 9
        platformBadge.clipsToBounds = true

        stack.addArrangedSubview(avatarContainer)
        stack.addArrangedSubview(nameLabel)
        stack.addArrangedSubview(platformBadge)

        let bottomConstraint = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -24)
        bottomConstraint.priority = .init(999)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 72),
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            bottomConstraint
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(bot: SyncedBot, status: ConnectionStatus) {
        nameLabel.text = BotNameOverrides.displayName(for: bot)
        let brand = bot.platformId.brandUIColor
        avatarContainer.backgroundColor = AgentMark.uiTileFill
        avatarContainer.layer.borderColor = ArkTheme.uiHairline.resolvedColor(with: traitCollection).cgColor
        platformBadge.text = "  \(bot.platformId.shortLabel)  "
        platformBadge.textColor = brand
        platformBadge.backgroundColor = brand.withAlphaComponent(0.10)

        // Monochrome brand mark (no emoji / per-brand tile colors), tinted with the theme ink.
        avatarImageView.image = AgentMark.uiImage(for: bot.platformId)
        avatarImageView.tintColor = ArkTheme.uiInk
        avatarImageView.contentMode = .scaleAspectFit
        avatarImageView.isHidden = false
        emojiLabel.isHidden = true
    }
}
