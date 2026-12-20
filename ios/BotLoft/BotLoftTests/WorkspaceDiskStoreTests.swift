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
        XCTAssertEqual(loaded?.messages, snapshot.messages)
        XCTAssertEqual(loaded?.rooms, snapshot.rooms)
        XCTAssertEqual(loaded?.hostName, "iPhone")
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
        XCTAssertEqual(reloaded?.messages, snapshot.messages)
        XCTAssertEqual(reloaded?.rooms, snapshot.rooms)

        await reopened.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("workspace-cache.migrated.json").path
        ))
    }
}
