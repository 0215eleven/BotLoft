import CryptoKit
import Foundation

/// On-disk layout for the workspace cache. It is written per conversation, so a streaming
/// reply rewrites one small file instead of every chat:
///
///     <directory>/index.json           bots, accounts and rooms, without any messages
///     <directory>/chats/<key>.json     one file per bot conversation
///     <directory>/rooms/<key>.json     one file per room's messages
///     <directory>/media/<key>/<name>   large inline media, stored once per conversation
///
/// In memory the snapshot is unchanged and media stays a `data:` URL. Only the files differ.
actor WorkspaceDiskStore {
    struct SaveStats: Equatable, Sendable {
        var chatsWritten = 0
        var roomsWritten = 0
        var indexWritten = false
    }

    static let mediaReferencePrefix = "botloft-media:"
    /// Inline media smaller than this stays inside the chat file.
    static let inlineMediaLimit = 4 * 1024

    private struct ChatFile: Codable {
        let botId: String
        let messages: [SyncedMessage]

        init(botId: String, messages: [SyncedMessage]) {
            self.botId = botId
            self.messages = messages
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            botId = try container.decode(String.self, forKey: .botId)
            messages = try container.decode(LossyArray<SyncedMessage>.self, forKey: .messages).elements
        }
    }

    private struct RoomFile: Codable {
        let roomId: String
        let messages: [SyncedRoomMessage]

        init(roomId: String, messages: [SyncedRoomMessage]) {
            self.roomId = roomId
            self.messages = messages
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            roomId = try container.decode(String.self, forKey: .roomId)
            messages = try container.decode(LossyArray<SyncedRoomMessage>.self, forKey: .messages).elements
        }
    }

    private let directory: URL
    private let legacyFile: URL?

    private var savedChats: [String: [SyncedMessage]] = [:]
    private var savedRoomMessages: [String: [SyncedRoomMessage]] = [:]
    private var savedIndex: WorkspaceSnapshot?
    private var mediaNameCache: [String: String] = [:]
    private var lastAppliedRevision: UInt64 = 0

    /// - Parameters:
    ///   - directory: Folder that holds the split layout.
    ///   - legacyFile: The old single-file cache. It is read once when no split layout exists,
    ///     then kept next to it as `workspace-cache.migrated.json`.
    init(directory: URL, legacyFile: URL? = nil) {
        self.directory = directory
        self.legacyFile = legacyFile
    }

    // MARK: - Paths

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private var chatsDirectory: URL { directory.appendingPathComponent("chats", isDirectory: true) }
    private var roomsDirectory: URL { directory.appendingPathComponent("rooms", isDirectory: true) }
    private var mediaRootDirectory: URL { directory.appendingPathComponent("media", isDirectory: true) }

    private func mediaDirectory(forKey key: String) -> URL {
        mediaRootDirectory.appendingPathComponent(key, isDirectory: true)
    }

    private var migratedLegacyFile: URL? {
        legacyFile?.deletingLastPathComponent().appendingPathComponent("workspace-cache.migrated.json")
    }

    private var unreadableLegacyFile: URL? {
        legacyFile?.deletingLastPathComponent().appendingPathComponent("workspace-cache.unreadable.json")
    }

    /// File-system safe name for a bot or room id.
    static func fileKey(for id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Load

    /// Reads the split layout, or the legacy single file when the split layout does not exist yet.
    func load() -> WorkspaceSnapshot? {
        if let data = try? Data(contentsOf: indexURL) {
            if var snapshot = try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data) {
                savedIndex = snapshot

                var chats: [String: [SyncedMessage]] = [:]
                for url in jsonFiles(in: chatsDirectory) {
                    guard let fileData = try? Data(contentsOf: url),
                          let file = try? JSONDecoder().decode(ChatFile.self, from: fileData) else { continue }
                    chats[file.botId] = restoreMedia(in: file.messages, key: Self.fileKey(for: file.botId))
                }
                snapshot.messages = chats
                savedChats = chats

                var roomMessages: [String: [SyncedRoomMessage]] = [:]
                for url in jsonFiles(in: roomsDirectory) {
                    guard let fileData = try? Data(contentsOf: url),
                          let file = try? JSONDecoder().decode(RoomFile.self, from: fileData) else { continue }
                    roomMessages[file.roomId] = file.messages
                }
                if var rooms = snapshot.rooms {
                    for index in rooms.indices {
                        rooms[index].messages = roomMessages[rooms[index].id] ?? []
                    }
                    snapshot.rooms = rooms
                }
                savedRoomMessages = roomMessages
                return snapshot
            }
            // Keep an index that cannot be read so the next save does not destroy it.
            let backup = directory.appendingPathComponent("index.unreadable.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: indexURL, to: backup)
        }

        guard let legacyFile, let data = try? Data(contentsOf: legacyFile) else { return nil }
        if let snapshot = try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data) {
            return snapshot
        }
        if let unreadableLegacyFile {
            try? FileManager.default.removeItem(at: unreadableLegacyFile)
            try? FileManager.default.copyItem(at: legacyFile, to: unreadableLegacyFile)
        }
        return nil
    }

    // MARK: - Save

    /// Writes only what changed since the last load or save. Saves that arrive out of order
    /// (an older `revision` after a newer one) are ignored.
    @discardableResult
    func save(_ snapshot: WorkspaceSnapshot, revision: UInt64? = nil) -> SaveStats {
        var stats = SaveStats()
        if let revision {
            guard revision > lastAppliedRevision else { return stats }
            lastAppliedRevision = revision
        }
        for folder in [directory, chatsDirectory, roomsDirectory] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        for (botId, messages) in snapshot.messages {
            if messages.isEmpty || savedChats[botId] == messages { continue }
            let key = Self.fileKey(for: botId)
            let file = ChatFile(botId: botId, messages: externalizeMedia(in: messages, key: key))
            if write(file, to: chatsDirectory.appendingPathComponent(key + ".json")) {
                savedChats[botId] = messages
                stats.chatsWritten += 1
            }
        }
        for botId in Array(savedChats.keys) where (snapshot.messages[botId] ?? []).isEmpty {
            let key = Self.fileKey(for: botId)
            try? FileManager.default.removeItem(at: chatsDirectory.appendingPathComponent(key + ".json"))
            try? FileManager.default.removeItem(at: mediaDirectory(forKey: key))
            savedChats[botId] = nil
        }

        let rooms = snapshot.rooms ?? []
        var roomIdsWithMessages = Set<String>()
        for room in rooms where !room.messages.isEmpty {
            roomIdsWithMessages.insert(room.id)
            if savedRoomMessages[room.id] == room.messages { continue }
            let key = Self.fileKey(for: room.id)
            let file = RoomFile(roomId: room.id, messages: room.messages)
            if write(file, to: roomsDirectory.appendingPathComponent(key + ".json")) {
                savedRoomMessages[room.id] = room.messages
                stats.roomsWritten += 1
            }
        }
        for roomId in Array(savedRoomMessages.keys) where !roomIdsWithMessages.contains(roomId) {
            let key = Self.fileKey(for: roomId)
            try? FileManager.default.removeItem(at: roomsDirectory.appendingPathComponent(key + ".json"))
            savedRoomMessages[roomId] = nil
        }

        var index = snapshot
        index.messages = [:]
        if let snapshotRooms = snapshot.rooms {
            var stripped = snapshotRooms
            for position in stripped.indices {
                stripped[position].messages = []
                stripped[position].liveReply = nil
            }
            index.rooms = stripped
        }
        if savedIndex != index, write(index, to: indexURL) {
            savedIndex = index
            stats.indexWritten = true
            retireLegacyFile()
        }
        return stats
    }

    /// Deletes everything this store wrote, including the legacy file and its backups.
    func removeAll(revision: UInt64? = nil) {
        if let revision {
            // Saves issued before the wipe must not bring files back.
            lastAppliedRevision = max(lastAppliedRevision, revision)
        }
        try? FileManager.default.removeItem(at: directory)
        for url in [legacyFile, migratedLegacyFile, unreadableLegacyFile] {
            if let url {
                try? FileManager.default.removeItem(at: url)
            }
        }
        savedChats = [:]
        savedRoomMessages = [:]
        savedIndex = nil
        mediaNameCache = [:]
    }

    // MARK: - Helpers

    private func write<Value: Encodable>(_ value: Value, to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return true
        } catch {
            return false
        }
    }

    private func jsonFiles(in folder: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.pathExtension == "json" }
    }

    /// The split layout is complete once the index is written, so the old single file is no
    /// longer read. It is renamed rather than deleted, as a one-time safety copy.
    private func retireLegacyFile() {
        guard let legacyFile, let migratedLegacyFile,
              FileManager.default.fileExists(atPath: legacyFile.path) else { return }
        try? FileManager.default.removeItem(at: migratedLegacyFile)
        try? FileManager.default.moveItem(at: legacyFile, to: migratedLegacyFile)
    }

    private func mediaFileName(for path: String, cacheKey: String) -> String {
        if let cached = mediaNameCache[cacheKey] { return cached }
        let name = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined() + ".txt"
        mediaNameCache[cacheKey] = name
        return name
    }

    /// Moves large `data:` URLs out of the chat file into media files and leaves a reference.
    private func externalizeMedia(in messages: [SyncedMessage], key: String) -> [SyncedMessage] {
        let folder = mediaDirectory(forKey: key)
        var referenced = Set<String>()
        var result = messages
        for messageIndex in result.indices {
            guard let media = result[messageIndex].media, !media.isEmpty else { continue }
            var stored: [SyncedMediaPart] = []
            for (offset, part) in media.enumerated() {
                if part.path.hasPrefix(Self.mediaReferencePrefix) {
                    referenced.insert(String(part.path.dropFirst(Self.mediaReferencePrefix.count)))
                    stored.append(part)
                    continue
                }
                let size = part.path.utf8.count
                guard part.path.hasPrefix("data:"), size >= Self.inlineMediaLimit else {
                    stored.append(part)
                    continue
                }
                let cacheKey = "\(key)|\(result[messageIndex].id)|\(offset)|\(size)"
                let name = mediaFileName(for: part.path, cacheKey: cacheKey)
                let fileURL = folder.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    do {
                        try Data(part.path.utf8).write(to: fileURL, options: [.atomic, .completeFileProtection])
                    } catch {
                        // Could not store it separately: keep it inline so nothing is lost.
                        stored.append(part)
                        continue
                    }
                }
                referenced.insert(name)
                stored.append(
                    SyncedMediaPart(
                        kind: part.kind,
                        path: Self.mediaReferencePrefix + name,
                        name: part.name,
                        mimeType: part.mimeType
                    )
                )
            }
            result[messageIndex].media = stored
        }

        let existing = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in existing where !referenced.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
        return result
    }

    /// Puts stored media back as `data:` URLs, which is what the rest of the app expects.
    private func restoreMedia(in messages: [SyncedMessage], key: String) -> [SyncedMessage] {
        let folder = mediaDirectory(forKey: key)
        var result = messages
        for messageIndex in result.indices {
            guard let media = result[messageIndex].media, !media.isEmpty else { continue }
            var restored: [SyncedMediaPart] = []
            for part in media {
                if part.path.hasPrefix(Self.mediaReferencePrefix) {
                    let name = String(part.path.dropFirst(Self.mediaReferencePrefix.count))
                    let fileURL = folder.appendingPathComponent(name)
                    if fileURL.lastPathComponent == name,
                       let data = try? Data(contentsOf: fileURL),
                       let dataURL = String(data: data, encoding: .utf8) {
                        restored.append(
                            SyncedMediaPart(kind: part.kind, path: dataURL, name: part.name, mimeType: part.mimeType)
                        )
                        continue
                    }
                }
                restored.append(part)
            }
            result[messageIndex].media = restored
        }
        return result
    }
}
