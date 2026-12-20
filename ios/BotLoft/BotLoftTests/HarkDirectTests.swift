import XCTest
@testable import BotLoft

final class HarkDirectTests: XCTestCase {

    // MARK: - SSE Parser Tests

    func testSseParserHandlesChunkBoundariesCRLFAndMultilineData() throws {
        var parser = HarkSseParser()

        // Split mid-line, mid-CRLF, and across multi-line data blocks.
        let chunks = [
            "event: mes",
            "sage\r",
            "\ndata: {\"type\":\"snap",
            "shot\"}\r\n\r\n",
            "data: line1\n",
            "data: line2\n\n"
        ]

        var frames: [HarkSseFrame] = []
        for chunk in chunks {
            frames.append(contentsOf: try parser.feed(chunk))
        }
        frames.append(contentsOf: try parser.flush())

        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0], HarkSseFrame(event: "message", data: "{\"type\":\"snapshot\"}"))
        XCTAssertEqual(frames[1], HarkSseFrame(event: "message", data: "line1\nline2"))
    }

    func testAttachmentBytesAreDecodedFromDataURL() {
        XCTAssertEqual(
            HarkDirectClient.attachmentBytes(fromDataURL: "data:image/png;base64,aGVsbG8="),
            Data("hello".utf8)
        )
        XCTAssertNil(HarkDirectClient.attachmentBytes(fromDataURL: "https://example.com/a.png"))
        XCTAssertNil(HarkDirectClient.attachmentBytes(fromDataURL: "data:image/png;base64"))
    }

    func testSseParserIgnoresCommentKeepalivesSoHeartbeatsEmitNoFrames() throws {
        var parser = HarkSseParser()

        let keepaliveStream = ": keepalive\n\n: beat 1\r\n: beat 2\r\n\r\n"
        let keepaliveFrames = try parser.feed(keepaliveStream)
        XCTAssertTrue(keepaliveFrames.isEmpty, "SSE comments/heartbeats must not emit frames or reset idle timer")

        let dataFrames = try parser.feed(": keepalive\ndata: {\"type\":\"patches\",\"data\":[]}\n\n")
        XCTAssertEqual(dataFrames, [HarkSseFrame(event: "message", data: "{\"type\":\"patches\",\"data\":[]}")])
    }

    func testSyncStateReturnsFalseForHeartbeatAndNoOpFrames() {
        let state = HarkConversationSyncState()

        XCTAssertFalse(state.applyFrame("{\"type\":\"heartbeat\"}"))
        XCTAssertFalse(state.applyFrame("not-json"))
        XCTAssertFalse(state.applyFrame("{\"type\":\"patches\",\"data\":[]}"))
        XCTAssertEqual(state.historyRevision, 0)
    }

    // MARK: - Send Ack & Reply ID Matching Tests (d5eaa50 regressions)

    func testSendAckPrefersServerAssignedResponseAndUserMessageIds() {
        let json: [String: Any] = [
            "messageId": "srv_user_42",
            "responseMessageId": "srv_assistant_99"
        ]
        let ack = HarkSendAck.parse(
            responseJSON: json,
            clientIdempotencyKey: "client_idem_1",
            clientResponseMessageId: "client_uuid_1"
        )
        XCTAssertEqual(ack.userMessageId, "srv_user_42")
        XCTAssertEqual(ack.responseMessageId, "srv_assistant_99")
        XCTAssertTrue(ack.serverAssignedResponseId)

        let snakeJson: [String: Any] = [
            "message_id": "srv_user_43",
            "assistantMessageId": "srv_assistant_100"
        ]
        let ack2 = HarkSendAck.parse(
            responseJSON: snakeJson,
            clientIdempotencyKey: "client_idem_2",
            clientResponseMessageId: "client_uuid_2"
        )
        XCTAssertEqual(ack2.userMessageId, "srv_user_43")
        XCTAssertEqual(ack2.responseMessageId, "srv_assistant_100")
        XCTAssertTrue(ack2.serverAssignedResponseId)

        let fallbackAck = HarkSendAck.parse(
            responseJSON: [:],
            clientIdempotencyKey: "client_idem_3",
            clientResponseMessageId: "client_uuid_3"
        )
        XCTAssertNil(fallbackAck.userMessageId)
        XCTAssertEqual(fallbackAck.responseMessageId, "client_uuid_3")
        XCTAssertFalse(fallbackAck.serverAssignedResponseId)
    }

    func testReplyMatcherMatchesServerAssignedIdViaTriggeredByMessageId() {
        let state = HarkConversationSyncState()

        let snapshot = """
        {
          "type": "snapshot",
          "shape": "records",
          "data": {
            "log": [{"id": "old_u"}, {"id": "old_a"}],
            "messages": {
              "old_u": {"role": "user", "content": "hi"},
              "old_a": {"role": "assistant", "content": "hello", "jobStatus": "completed"}
            }
          }
        }
        """
        XCTAssertTrue(state.applyFrame(snapshot))

        // Client generated UUID "client_uuid", but server assigned "srv_reply_77" linked to "srv_user_55".
        var matcher = HarkReplyMatcher(
            responseMessageId: "client_uuid",
            userMessageId: "srv_user_55",
            afterMessageIds: ["old_u", "old_a", "srv_user_55"],
            hasAfterBaseline: true
        )

        let addUserAndReply = """
        {
          "type": "patches",
          "data": [
            {
              "op": "entry_add",
              "entry": "message",
              "id": "srv_user_55",
              "value": {"role": "user", "content": "check weather"}
            },
            {
              "op": "entry_add",
              "entry": "message",
              "id": "srv_reply_77",
              "value": {
                "role": "assistant",
                "content": "Checking...",
                "isStreaming": true,
                "triggeredByMessageId": "srv_user_55"
              }
            }
          ]
        }
        """
        XCTAssertTrue(state.applyFrame(addUserAndReply))
        XCTAssertEqual(matcher.resolveTargetId(in: state), "srv_reply_77")
        XCTAssertNil(HarkConversationSyncState.replyOutcome(for: state.messages["srv_reply_77"]!))

        let finishPatch = """
        {
          "type": "patches",
          "data": [
            {
              "op": "message_update",
              "id": "srv_reply_77",
              "fields": {
                "content": "It is sunny and 24°C.",
                "jobStatus": "completed"
              }
            }
          ]
        }
        """
        XCTAssertTrue(state.applyFrame(finishPatch))
        XCTAssertEqual(matcher.resolveTargetId(in: state), "srv_reply_77")
        XCTAssertEqual(state.messages["srv_reply_77"]?.content, "It is sunny and 24°C.")
        XCTAssertEqual(HarkConversationSyncState.replyOutcome(for: state.messages["srv_reply_77"]!), .completed)
    }

    func testReplyMatcherFallsBackToOrderAfterUserMessageAndIgnoresOtherTriggeredReplies() {
        let state = HarkConversationSyncState()

        let snapshot = """
        {
          "type": "snapshot",
          "shape": "records",
          "data": {
            "log": [{"id": "prev_a"}, {"id": "u_other"}, {"id": "a_other"}, {"id": "u_mine"}],
            "messages": {
              "prev_a": {"role": "assistant", "content": "old reply", "jobStatus": "completed"},
              "u_other": {"role": "user", "content": "other prompt"},
              "a_other": {"role": "assistant", "content": "other reply", "triggeredByMessageId": "u_other", "jobStatus": "completed"},
              "u_mine": {"role": "user", "content": "my prompt"}
            }
          }
        }
        """
        XCTAssertTrue(state.applyFrame(snapshot))

        var matcher = HarkReplyMatcher(
            responseMessageId: "client_uuid_unused",
            userMessageId: "u_mine",
            afterMessageIds: ["prev_a", "u_other", "a_other", "u_mine"],
            hasAfterBaseline: true
        )

        // Before my reply arrives, must NOT match `a_other` or `prev_a`.
        XCTAssertEqual(matcher.resolveTargetId(in: state), "client_uuid_unused")

        let replyPatch = """
        {
          "type": "patches",
          "data": [
            {
              "op": "message_add",
              "id": "srv_reply_new",
              "value": {"role": "assistant", "content": "Here is your answer", "isStreaming": false}
            }
          ]
        }
        """
        XCTAssertTrue(state.applyFrame(replyPatch))
        XCTAssertEqual(matcher.resolveTargetId(in: state), "srv_reply_new")
        XCTAssertEqual(HarkConversationSyncState.replyOutcome(for: state.messages["srv_reply_new"]!), .completed)
    }

    // MARK: - Auth Cookie Classification Tests

    func testSessionCookieClassificationAndHeaderFormatting() {
        XCTAssertTrue(HarkDirectAuth.looksLikeSessionCookie("__Secure-hark.session_token"))
        XCTAssertTrue(HarkDirectAuth.looksLikeSessionCookie("__Secure-better-auth.session_token"))
        XCTAssertTrue(HarkDirectAuth.looksLikeSessionCookie("better-auth.session_token"))
        XCTAssertFalse(HarkDirectAuth.looksLikeSessionCookie("__Secure-hark.state"))
        XCTAssertFalse(HarkDirectAuth.looksLikeSessionCookie("__Secure-hark.region_flow"))
        XCTAssertFalse(HarkDirectAuth.looksLikeSessionCookie("theme"))

        XCTAssertTrue(HarkDirectAuth.isHarkCookieDomain("app.hark.com"))
        XCTAssertTrue(HarkDirectAuth.isHarkCookieDomain(".hark.com"))
        XCTAssertFalse(HarkDirectAuth.isHarkCookieDomain("evil-hark.com"))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let creds = HarkDirectCredentials(cookies: [
            HarkDirectCookie(name: "__Secure-hark.session_token", value: "tok_live", domain: "app.hark.com", expiresAt: now.timeIntervalSince1970 + 3600),
            HarkDirectCookie(name: "expired_cookie", value: "old", domain: "app.hark.com", expiresAt: now.timeIntervalSince1970 - 10)
        ])
        XCTAssertTrue(creds.hasSessionCookie)
        XCTAssertEqual(creds.cookieHeaderValue(at: now), "__Secure-hark.session_token=tok_live")
    }

    // MARK: - Consecutive Two-Message Matching & Upsert Regression Tests

    func testConsecutiveTwoMessagesBothMatchRepliesInSameConversation() {
        // Turn 1: fresh conversation, server assigns its own IDs.
        let ack1 = HarkSendAck.parse(
            responseJSON: ["data": ["messageId": "srv_u1", "responseMessageId": "srv_a1"]],
            clientIdempotencyKey: "idem_1",
            clientResponseMessageId: "client_r1"
        )
        XCTAssertEqual(ack1.userMessageId, "srv_u1")
        XCTAssertEqual(ack1.responseMessageId, "srv_a1")
        XCTAssertTrue(ack1.serverAssignedResponseId)

        let state1 = HarkConversationSyncState()
        var matcher1 = HarkReplyMatcher(
            responseMessageId: ack1.responseMessageId,
            userMessageId: ack1.userMessageId,
            afterMessageIds: ["idem_1", "srv_u1"],
            hasAfterBaseline: true,
            idempotencyKey: ack1.idempotencyKey,
            serverAssignedResponseId: ack1.serverAssignedResponseId
        )

        let turn1Frame = """
        {
          "type": "snapshot",
          "shape": "records",
          "data": {
            "log": [{"id": "srv_u1"}, {"id": "srv_a1"}],
            "messages": {
              "srv_u1": {"role": "user", "content": "First question"},
              "srv_a1": {"role": "assistant", "content": "First answer", "jobStatus": "completed", "triggeredByMessageId": "srv_u1"}
            }
          }
        }
        """
        XCTAssertTrue(state1.applyFrame(turn1Frame))
        XCTAssertEqual(matcher1.resolveTargetId(in: state1), "srv_a1")
        XCTAssertEqual(HarkConversationSyncState.replyOutcome(for: state1.messages["srv_a1"]!), .completed)

        // Turn 2 in the SAME conversation:
        // - Baseline includes desktop-prefixed `hark_srv_a1` and raw `srv_u1`
        // - Server only echoes `messageId: "srv_u2"` (no responseMessageId)
        // - Assistant reply `srv_a2` arrives via `message_update` (without prior `entry_add`)
        //   and carries a mismatched `triggeredByMessageId: "internal_trigger_xyz"`.
        let ack2 = HarkSendAck.parse(
            responseJSON: ["messageId": "srv_u2"],
            clientIdempotencyKey: "idem_2",
            clientResponseMessageId: "client_r2"
        )
        XCTAssertEqual(ack2.userMessageId, "srv_u2")
        XCTAssertEqual(ack2.responseMessageId, "client_r2")
        XCTAssertFalse(ack2.serverAssignedResponseId)

        let state2 = HarkConversationSyncState()
        var matcher2 = HarkReplyMatcher(
            responseMessageId: ack2.responseMessageId,
            userMessageId: ack2.userMessageId,
            afterMessageIds: ["srv_u1", "hark_srv_a1", "ios_msg_local", "idem_2", "srv_u2"],
            hasAfterBaseline: true,
            idempotencyKey: ack2.idempotencyKey,
            serverAssignedResponseId: ack2.serverAssignedResponseId
        )

        // Initial SSE snapshot has Turn 1 + Turn 2's user message (no reply yet).
        // Must NOT falsely match `srv_a1` even though baseline carried `hark_srv_a1`.
        let turn2Snapshot = """
        {
          "type": "snapshot",
          "shape": "records",
          "data": {
            "log": [{"id": "srv_u1"}, {"id": "srv_a1"}, {"id": "srv_u2"}],
            "messages": {
              "srv_u1": {"role": "user", "content": "First question"},
              "srv_a1": {"role": "assistant", "content": "First answer", "jobStatus": "completed", "triggeredByMessageId": "srv_u1"},
              "srv_u2": {"role": "user", "content": "Second question"}
            }
          }
        }
        """
        XCTAssertTrue(state2.applyFrame(turn2Snapshot))
        XCTAssertEqual(matcher2.resolveTargetId(in: state2), "client_r2")
        XCTAssertNil(state2.messages["client_r2"])

        // Reply arrives via `message_update` upsert with a non-matching triggeredByMessageId.
        // Matcher must fall back to the first assistant message after `srv_u2`.
        let turn2ReplyUpdate = """
        {
          "type": "patches",
          "data": [
            {
              "op": "message_update",
              "id": "srv_a2",
              "fields": {
                "role": "assistant",
                "content": "Second answer",
                "triggeredByMessageId": "internal_trigger_xyz",
                "jobStatus": "completed"
              }
            }
          ]
        }
        """
        XCTAssertTrue(state2.applyFrame(turn2ReplyUpdate))
        XCTAssertEqual(matcher2.resolveTargetId(in: state2), "srv_a2")
        XCTAssertEqual(state2.messages["srv_a2"]?.content, "Second answer")
        XCTAssertEqual(HarkConversationSyncState.replyOutcome(for: state2.messages["srv_a2"]!), .completed)
    }

    // MARK: - Direct Hark Projects Parsing & Merge Tests

    func testParseHarkProjectsAndCreateBodyAndPendingMerge() throws {
        let payload: [String: Any] = [
            "conversations": [
                ["id": "c_main", "title": NSNull(), "archivedAt": NSNull()],
                ["id": "c_proj1", "title": "Research", "archivedAt": NSNull()],
                ["id": "c_arch", "title": "Old", "archivedAt": "2026-10-01T00:00:00Z"]
            ]
        ]
        let projects = try parseHarkProjects(from: payload)
        XCTAssertEqual(projects.count, 3)
        XCTAssertEqual(projects[0].id, "c_main")
        XCTAssertTrue(projects[0].isMain)
        XCTAssertFalse(projects[0].isArchived)
        XCTAssertEqual(projects[1].title, "Research")
        XCTAssertFalse(projects[1].isMain)
        XCTAssertTrue(projects[2].isArchived)

        let autoBody = buildHarkCreateProjectBody(title: "   ", timezone: "Asia/Shanghai")
        XCTAssertEqual(autoBody["autoTitle"] as? Bool, true)
        XCTAssertEqual(autoBody["timezone"] as? String, "Asia/Shanghai")

        let namedBody = buildHarkCreateProjectBody(title: "Trip Plan", timezone: "Asia/Shanghai")
        XCTAssertEqual(namedBody["autoTitle"] as? Bool, false)
        XCTAssertEqual(namedBody["title"] as? String, "Trip Plan")

        let pending = [HarkPendingProject(id: "c_new", title: "Trip Plan", createdAt: 1_000)]
        let merged = HarkProjectsMerge.merge(rows: projects, pending: pending, now: 1_010)
        XCTAssertEqual(merged.map(\.id), ["c_main", "c_new", "c_proj1", "c_arch"])
        XCTAssertEqual(HarkProjectsMerge.prune(rows: merged, pending: pending, now: 1_010).count, 0)
    }

    // MARK: - Reply Media

    func testReplyMediaIsParsedFromArtifactsAndAttachments() {
        let state = HarkConversationSyncState()
        let snapshot = """
        {"type":"snapshot","data":{"messages":[{"id":"a1","role":"assistant","content":"","isStreaming":true,"jobStatus":"running"}]}}
        """
        XCTAssertTrue(state.applyFrame(snapshot))
        XCTAssertTrue(state.orderedMessages()[0].mediaItems.isEmpty)

        let patch = """
        {"type":"patches","data":[{"op":"message_update","id":"a1","fields":{"content":"画好了","isStreaming":false,"jobStatus":"completed","attachments":[{"s3Key":"gen/rainforest_01.png","name":"rainforest.png","mediaType":"image/png"}],"artifacts":[{"name":"output.png","downloadUrl":"/api/files/download/output.png","mimeType":"image/png"},{"name":"notes.pdf","downloadUrl":"/api/files/download/notes.pdf"}]}}]}
        """
        XCTAssertTrue(state.applyFrame(patch))
        let message = state.orderedMessages()[0]
        XCTAssertEqual(message.content, "画好了")
        XCTAssertEqual(message.artifacts.count, 2)
        XCTAssertEqual(message.attachments.count, 1)
        XCTAssertEqual(message.mediaItems.map(\.kind), ["image", "file", "image"])

        let stored = message.attachments[0]
        XCTAssertEqual(stored.storageKey, "gen/rainforest_01.png")
        XCTAssertNil(stored.downloadLink(presigned: [:]))
        XCTAssertEqual(
            stored.downloadLink(presigned: ["gen/rainforest_01.png": "https://cdn.example.com/signed"]),
            "https://cdn.example.com/signed"
        )
        XCTAssertEqual(stored.dedupKey(link: "https://cdn.example.com/signed"), "s3:gen/rainforest_01.png")
        XCTAssertEqual(
            message.artifacts[0].downloadLink(presigned: [:]),
            "https://app.hark.com/api/files/download/output.png"
        )

        XCTAssertEqual(HarkMediaItem(storageKey: "gen/abc").kind, "image")
        XCTAssertEqual(HarkMediaItem(storageKey: "docs/report.pdf").kind, "file")
        XCTAssertEqual(HarkMediaItem(storageKey: "gen/clip", mimeType: "video/mp4").kind, "video")
        XCTAssertEqual(HarkMediaItem.parseList([["note": "nothing to download"]]), [])
    }

    func testReplyFilesBecomeCardsThatAreDownloadedWhenOpened() {
        let items = [
            HarkMediaItem(storageKey: "gen/picture.png"),
            HarkMediaItem(url: "/api/files/download/notes.pdf?token=a&v=2", name: "/home/agent/.config/CindyGlobal/remote-agent/workspaces/a7b490f67f7b3233/7eb5a455-23fa-43b0-a974-9b4e0232bb7a/fs/tmp/work/notes.pdf"),
            HarkMediaItem(storageKey: "builds/BotLoft-0.22.0-unsigned.ipa"),
            HarkMediaItem(url: "/api/files/download/notes.pdf?token=a&v=2", name: "notes.pdf"),
            HarkMediaItem(previewUrl: "https://cdn.example.com/preview-only.bin", name: "preview-only.bin")
        ]
        XCTAssertEqual(items.map(\.kind), ["image", "file", "file", "file", "file"])

        let cards = HarkMediaItem.fileParts(from: items)
        XCTAssertEqual(cards.map(\.kind), ["file", "file"])
        XCTAssertEqual(cards.map(\.name), ["notes.pdf", "BotLoft-0.22.0-unsigned.ipa"])
        XCTAssertTrue(cards.allSatisfy { HarkFileReference.isReference($0.path) })
        XCTAssertEqual(HarkMediaItem.fileParts(from: items, limit: 1).count, 1)

        let linked = HarkFileReference(path: cards[0].path)
        XCTAssertEqual(linked?.url, "/api/files/download/notes.pdf?token=a&v=2")
        XCTAssertNil(linked?.storageKey)
        XCTAssertEqual(
            linked?.mediaItem.downloadLink(presigned: [:]),
            "https://app.hark.com/api/files/download/notes.pdf?token=a&v=2"
        )

        let stored = HarkFileReference(path: cards[1].path)
        XCTAssertNil(stored?.url)
        XCTAssertEqual(stored?.storageKey, "builds/BotLoft-0.22.0-unsigned.ipa")
        XCTAssertNil(stored?.mediaItem.downloadLink(presigned: [:]))

        XCTAssertNil(HarkFileReference(path: "data:image/png;base64,AAAA"))
        XCTAssertNil(HarkFileReference(path: "hark-file://reply"))
        XCTAssertNil(HarkFileReference(url: nil, storageKey: nil))
    }

    func testReplyFileNamesAndDownloadResponses() {
        XCTAssertEqual(HarkMediaItem(storageKey: "docs/2026/report.pdf").fileName, "report.pdf")
        XCTAssertEqual(HarkMediaItem(url: "/api/files/download/a%20b.csv?x=1").fileName, "a b.csv")
        XCTAssertEqual(HarkMediaItem(url: "https://cdn.example.com/").fileName, "file")
        XCTAssertEqual(HarkFileReference.sanitizedFileName("..\\secret:plan?.txt"), "_secret_plan_.txt")
        let long = HarkFileReference.sanitizedFileName(String(repeating: "a", count: 300) + ".zip")
        XCTAssertEqual(long.count, 120)
        XCTAssertTrue(long.hasSuffix(".zip"))

        XCTAssertTrue(HarkDirectClient.isUsableFileResponse(
            statusCode: 200, contentType: "application/octet-stream", fileName: "app.ipa"
        ))
        XCTAssertTrue(HarkDirectClient.isUsableFileResponse(statusCode: 200, contentType: nil, fileName: "app.ipa"))
        XCTAssertTrue(HarkDirectClient.isUsableFileResponse(
            statusCode: 200, contentType: "text/html; charset=utf-8", fileName: "page.html"
        ))
        XCTAssertFalse(HarkDirectClient.isUsableFileResponse(
            statusCode: 200, contentType: "text/html; charset=utf-8", fileName: "app.ipa"
        ))
        XCTAssertFalse(HarkDirectClient.isUsableFileResponse(
            statusCode: 404, contentType: "application/json", fileName: "app.ipa"
        ))
    }

    func testImageOnlyReplyCountsAsFinished() {
        let imageOnly = HarkChatMessage(
            id: "a2",
            role: "assistant",
            content: "",
            attachments: [HarkMediaItem(storageKey: "gen/only.png")]
        )
        XCTAssertTrue(imageOnly.hasPayloadOrActivity)
        XCTAssertEqual(HarkConversationSyncState.replyOutcome(for: imageOnly), .completed)
        XCTAssertNil(
            HarkConversationSyncState.replyOutcome(for: HarkChatMessage(id: "a3", role: "assistant", content: ""))
        )
    }

    func testReplyImageTypeAndCookieScope() {
        XCTAssertEqual(
            HarkDirectClient.imageMime(contentType: "image/webp; charset=binary", declaredMime: "image/png"),
            "image/webp"
        )
        XCTAssertEqual(
            HarkDirectClient.imageMime(contentType: "application/octet-stream", declaredMime: "image/jpeg"),
            "image/jpeg"
        )
        XCTAssertEqual(HarkDirectClient.imageMime(contentType: nil, declaredMime: nil), "image/png")
        XCTAssertNil(HarkDirectClient.imageMime(contentType: "text/html", declaredMime: "image/png"))

        // Hark cookies go to Hark only, never to a storage host behind a presigned link.
        XCTAssertTrue(HarkDirectClient.isHarkHost("app.hark.com"))
        XCTAssertFalse(HarkDirectClient.isHarkHost("hark.com.evil.example"))
        XCTAssertFalse(HarkDirectClient.isHarkHost("s3.amazonaws.com"))
        XCTAssertFalse(HarkDirectClient.isHarkHost(nil))
    }

    // MARK: - Hidden Bots Local Persistence Tests

    @MainActor
    func testHiddenBotsPersistenceAndStandaloneExclusion() {
        UserDefaults.standard.removeObject(forKey: BotLoftStore.hiddenBotIdsDefaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: BotLoftStore.hiddenBotIdsDefaultsKey) }

        let store = BotLoftStore()
        let webBot = SyncedBot(
            id: "bot_web_test",
            platformId: .grok,
            name: "Grok Web",
            groupId: "grp_1",
            activeAccountId: "acc_web",
            standaloneUrl: "https://grok.com"
        )
        let desktopBot = SyncedBot(
            id: "bot_desktop_test",
            platformId: .metaMuse,
            name: "Muse",
            groupId: "grp_1",
            activeAccountId: "acc_desktop"
        )
        let harkDirectBot = SyncedBot(
            id: BotLoftStore.localDirectHarkBotId,
            platformId: .hark,
            name: "Hark",
            groupId: "grp_1",
            activeAccountId: "acc_hark"
        )
        store.snapshot.bots = [webBot, desktopBot, harkDirectBot]

        // Standalone web bots cannot be hidden (they use swipe-to-delete).
        store.hideBot(botId: webBot.id)
        XCTAssertFalse(store.hiddenBotIds.contains(webBot.id))
        XCTAssertEqual(store.visibleBots.map(\.id), [webBot.id, desktopBot.id, harkDirectBot.id])

        // Desktop-synced and Hark direct bots hide locally and persist in UserDefaults.
        store.hideBot(botId: desktopBot.id)
        store.hideBot(botId: harkDirectBot.id)
        XCTAssertEqual(store.visibleBots.map(\.id), [webBot.id])
        XCTAssertEqual(Set(store.hiddenBots.map(\.id)), [desktopBot.id, harkDirectBot.id])

        let saved = UserDefaults.standard.stringArray(forKey: BotLoftStore.hiddenBotIdsDefaultsKey) ?? []
        XCTAssertEqual(Set(saved), [desktopBot.id, harkDirectBot.id])

        // Restoring a single bot makes it visible again without affecting the other.
        store.unhideBot(botId: desktopBot.id)
        XCTAssertEqual(store.visibleBots.map(\.id), [webBot.id, desktopBot.id])
        XCTAssertEqual(store.hiddenBots.map(\.id), [harkDirectBot.id])

        // Restoring all clears UserDefaults cleanly.
        store.unhideAllBots()
        XCTAssertTrue(store.hiddenBots.isEmpty)
        XCTAssertNil(UserDefaults.standard.stringArray(forKey: BotLoftStore.hiddenBotIdsDefaultsKey))
    }
}
