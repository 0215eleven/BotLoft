import XCTest
@testable import BotLoft

final class WorkspaceDiskStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceDiskStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var storeDirectory: URL { root.appendingPathComponent("workspace-v2", isDirectory: true) }
    private var legacyFile: URL { root.appendingPathComponent("workspace-cache.json") }

    private let largeDataURL = "data:image/png;base64," + String(repeating: "QUJD", count: 4_000)

    private func makeSnapshot() -> WorkspaceSnapshot {
        var snapshot = WorkspaceSnapshot.empty
        snapshot.hostName = "iPhone"
        snapshot.messages = [
            "bot_a": [
                SyncedMessage(id: "a1", botId: "bot_a", accountId: "acc", role: "user", text: "photo", createdAt: 1,
                              delivery: "sent", media: [SyncedMediaPart(kind: "image", path: largeDataURL, name: "p.png", mimeType: "image/png")]),
                SyncedMessage(id: "a2", botId: "bot_a", accountId: "acc", role: "bot", text: "nice", createdAt: 2)
            ],
            "bot_b": [
                SyncedMessage(id: "b1", botId: "bot_b", accountId: "acc", role: "user", text: "hello", createdAt: 3)
            ]
        ]
        snapshot.rooms = [
            SyncedRoom(
                id: "room_ios_test",
                title: "Team",
                mode: "manual",
                goal: "",
                turnLimit: 4,
                members: [SyncedRoomMember(botId: "bot_a", name: "A", platformId: PlatformId.hark.rawValue)],
                messages: [SyncedRoomMessage(id: "r1", author: "User", text: "hi all", createdAt: 4)],
                updatedAtMs: 4
            )
        ]
        return snapshot
    }

    /// Loaded messages keep a reference to stored media; this reads each one back, the way the
    /// chat does when it shows the message.
    private func resolvingStoredMedia(_ messages: [String: [SyncedMessage]]?) -> [String: [SyncedMessage]]? {
        guard let messages else { return nil }
        var result = messages
        for (botId, list) in messages {
            result[botId] = list.map { message -> SyncedMessage in
                var copy = message
                copy.media = message.media?.map { part -> SyncedMediaPart in
                    guard WorkspaceDiskStore.isMediaReference(part.path),
                          let stored = WorkspaceDiskStore.storedMedia(
                              reference: part.path,
                              conversationId: botId,
                              in: storeDirectory
                          ) else { return part }
                    return SyncedMediaPart(kind: part.kind, path: stored, name: part.name, mimeType: part.mimeType)
                }
                return copy
            }
        }
        return result
    }

    func testRoundTripKeepsMessagesAndStoresLargeMediaOutsideTheChatFile() async throws {
        let snapshot = makeSnapshot()
        let writer = WorkspaceDiskStore(directory: storeDirectory)
        let stats = await writer.save(snapshot)
        XCTAssertEqual(stats, WorkspaceDiskStore.SaveStats(chatsWritten: 2, roomsWritten: 1, indexWritten: true))

        let chatFile = storeDirectory
            .appendingPathComponent("chats")
            .appendingPathComponent(WorkspaceDiskStore.fileKey(for: "bot_a") + ".json")
        let chatText = try String(contentsOf: chatFile, encoding: .utf8)
        XCTAssertFalse(chatText.contains("QUJDQUJD"), "large media must not be embedded in the chat file")
        XCTAssertTrue(chatText.contains(WorkspaceDiskStore.mediaReferencePrefix))

        let reader = WorkspaceDiskStore(directory: storeDirectory)
        let loaded = await reader.load()
        // Stored media is not read into memory when the cache is loaded.
        let loadedPart = try XCTUnwrap(loaded?.messages["bot_a"]?.first?.media?.first)
        XCTAssertTrue(WorkspaceDiskStore.isMediaReference(loadedPart.path))
        XCTAssertEqual(loadedPart.kind, "image")
        XCTAssertEqual(loadedPart.name, "p.png")
        // Read back on demand it is the original, and nothing else changed.
        XCTAssertEqual(resolvingStoredMedia(loaded?.messages), snapshot.messages)
        XCTAssertEqual(loaded?.rooms, snapshot.rooms)
        XCTAssertEqual(loaded?.hostName, "iPhone")
    }

    func testLoadedReferencesSurviveLaterSaves() async throws {
        let writer = WorkspaceDiskStore(directory: storeDirectory)
        await writer.save(makeSnapshot())

        let store = WorkspaceDiskStore(directory: storeDirectory)
        let firstLoad = await store.load()
        var loaded = try XCTUnwrap(firstLoad)

        // Saving what was just loaded writes nothing and keeps the media file.
        let unchanged = await store.save(loaded)
        XCTAssertEqual(unchanged, WorkspaceDiskStore.SaveStats())
        XCTAssertEqual(resolvingStoredMedia(loaded.messages), makeSnapshot().messages)

        // A new message in the same conversation rewrites the chat file, not the media.
        loaded.messages["bot_a"]?.append(
            SyncedMessage(id: "a3", botId: "bot_a", accountId: "acc", role: "user", text: "more", createdAt: 6)
        )
        let changed = await store.save(loaded)
        XCTAssertEqual(changed, WorkspaceDiskStore.SaveStats(chatsWritten: 1, roomsWritten: 0, indexWritten: false))

        let reopened = WorkspaceDiskStore(directory: storeDirectory)
        let secondLoad = await reopened.load()
        let reloaded = try XCTUnwrap(secondLoad)
        XCTAssertEqual(reloaded.messages["bot_a"]?.count, 3)
        let part = try XCTUnwrap(reloaded.messages["bot_a"]?.first?.media?.first)
        XCTAssertEqual(
            WorkspaceDiskStore.storedMedia(reference: part.path, conversationId: "bot_a", in: storeDirectory),
            largeDataURL
        )

        // A reference never reaches outside its own conversation folder.
        XCTAssertNil(WorkspaceDiskStore.storedMedia(reference: part.path, conversationId: "bot_b", in: storeDirectory))
        XCTAssertNil(
            WorkspaceDiskStore.storedMedia(
                reference: WorkspaceDiskStore.mediaReferencePrefix + "../index.json",
                conversationId: "bot_a",
                in: storeDirectory
            )
        )
        XCTAssertNil(WorkspaceDiskStore.storedMedia(reference: largeDataURL, conversationId: "bot_a", in: storeDirectory))
    }

    func testSecondSaveWritesOnlyTheConversationThatChanged() async {
        var snapshot = makeSnapshot()
        let store = WorkspaceDiskStore(directory: storeDirectory)
        await store.save(snapshot)

        let unchanged = await store.save(snapshot)
        XCTAssertEqual(unchanged, WorkspaceDiskStore.SaveStats())

        snapshot.messages["bot_b"]?.append(
            SyncedMessage(id: "b2", botId: "bot_b", accountId: "acc", role: "bot", text: "hi", createdAt: 5)
        )
        let changed = await store.save(snapshot)
        XCTAssertEqual(changed, WorkspaceDiskStore.SaveStats(chatsWritten: 1, roomsWritten: 0, indexWritten: false))
    }

    func testRemovedConversationDeletesItsFilesAndStaleSavesAreIgnored() async {
        var snapshot = makeSnapshot()
        let store = WorkspaceDiskStore(directory: storeDirectory)
        await store.save(snapshot, revision: 2)

        let key = WorkspaceDiskStore.fileKey(for: "bot_a")
        let chatFile = storeDirectory.appendingPathComponent("chats").appendingPathComponent(key + ".json")
        let mediaFolder = storeDirectory.appendingPathComponent("media").appendingPathComponent(key)
        XCTAssertTrue(FileManager.default.fileExists(atPath: chatFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mediaFolder.path))

        snapshot.messages["bot_a"] = []
        let stale = await store.save(snapshot, revision: 1)
        XCTAssertEqual(stale, WorkspaceDiskStore.SaveStats())
        XCTAssertTrue(FileManager.default.fileExists(atPath: chatFile.path))

        await store.save(snapshot, revision: 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: chatFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mediaFolder.path))
    }

    func testMigratesTheLegacySingleFileAndKeepsItAsABackup() async throws {
        let snapshot = makeSnapshot()
        try JSONEncoder().encode(snapshot).write(to: legacyFile)

        let store = WorkspaceDiskStore(directory: storeDirectory, legacyFile: legacyFile)
        let loaded = await store.load()
        XCTAssertEqual(loaded?.messages, snapshot.messages)
        XCTAssertEqual(loaded?.rooms, snapshot.rooms)

        let migrated = try XCTUnwrap(loaded)
        await store.save(migrated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("workspace-cache.migrated.json").path
        ))

        let reopened = WorkspaceDiskStore(directory: storeDirectory, legacyFile: legacyFile)
        let reloaded = await reopened.load()
        XCTAssertEqual(resolvingStoredMedia(reloaded?.messages), snapshot.messages)
        XCTAssertEqual(reloaded?.rooms, snapshot.rooms)

        await reopened.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("workspace-cache.migrated.json").path
        ))
    }
}
