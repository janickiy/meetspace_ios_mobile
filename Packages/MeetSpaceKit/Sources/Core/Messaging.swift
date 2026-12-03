import Foundation

public struct Conversation: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let type: String
    public let peer: Peer?
    public let name: String?
    public let description: String
    public let memberCount: Int?
    public let myRole: String?
    public let updatedAt: Date
    public let lastMessageAt: Date?
    public let lastMessageID: UUID?
    public let preview: String
    public let unreadCount: Int
    public let notificationsEnabled: Bool
    public var title: String { type == "group" ? (name ?? "") : (peer?.displayName ?? "") }
    public var isGroup: Bool { type == "group" }
    public var canManage: Bool { isGroup && ["owner", "admin"].contains(myRole ?? "") }
    enum CodingKeys: String, CodingKey {
        case id, type, peer, name, description, memberCount, myRole, updatedAt, lastMessageAt
        case lastMessageID = "lastMessageId"
        case preview, unreadCount, notificationsEnabled
    }
}

public struct Peer: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let displayName: String
}
public struct ContactProfile: Decodable, Sendable {
    public let id: UUID
    public let displayName: String
    public let email: String
    public let bio: String
}
public struct GroupMember: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let displayName: String
    public let role: String
    public let online: Bool?
}
public struct ConversationPage: Decodable, Sendable {
    public let items: [Conversation]
    public let nextCursor: String?
    public let unreadCount: Int
}
public struct Attachment: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let conversationId: UUID?
    public let ownerId: UUID
    public let filename: String
    public let mimeType: String
    public let size: Int64
    public let checksum: String?
    public let status: String
    public let messageId: UUID?
    public let expiresAt: Date
}
public struct ReplyPreview: Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let senderName: String
    public let deleted: Bool
}
public struct CallHistory: Codable, Equatable, Sendable {
    public let id: UUID
    public let status: String
    public let durationSec: Int64
}

public struct ForwardedMessageOrigin: Codable, Equatable, Sendable {
    public let senderName: String
}

public struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let sequence: Int64
    public let conversationId: UUID?
    public let senderId: UUID
    public let senderName: String
    public let clientRequestId: UUID
    public let text: String
    public let replyTo: UUID?
    public let replyPreview: ReplyPreview?
    public let version: Int64
    public let createdAt: Date
    public let updatedAt: Date
    public let deletedAt: Date?
    public let attachments: [Attachment]
    public let call: CallHistory?
    public let pinned: Bool
    public let forwardedFrom: ForwardedMessageOrigin?
    public var isActionable: Bool { !isDeleted && call == nil }
    public var shareText: String {
        guard isActionable else { return "" }
        return ([text] + attachments.map(\.filename)).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    public var isDeleted: Bool { deletedAt != nil }
    /// Определяет, может ли пользователь редактировать данное сообщение чата.
    /// - Parameter user: Идентификатор пользователя, для которого проверяются права на сообщение.
    public func canEdit(as user: UUID) -> Bool { senderId == user && isActionable && forwardedFrom == nil }

    enum CodingKeys: String, CodingKey {
        case id, sequence, conversationId, senderId, senderName, clientRequestId, text, replyTo, replyPreview
        case version, createdAt, updatedAt, deletedAt, attachments, call, pinned, forwardedFrom
    }
    /// Декодирует сообщение, включая его версию, автора и данные вложений.
    /// - Parameter decoder: Декодер, установленный вызывающей стороной для чтения полей модели.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        let raw = try c.decode(String.self, forKey: .sequence)
        guard let number = Int64(raw), number > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .sequence, in: c, debugDescription: "Invalid sequence")
        }
        sequence = number
        conversationId = try c.decodeIfPresent(UUID.self, forKey: .conversationId)
        senderId = try c.decode(UUID.self, forKey: .senderId)
        senderName = try c.decode(String.self, forKey: .senderName)
        clientRequestId = try c.decode(UUID.self, forKey: .clientRequestId)
        text = try c.decode(String.self, forKey: .text)
        replyTo = try c.decodeIfPresent(UUID.self, forKey: .replyTo)
        replyPreview = try c.decodeIfPresent(ReplyPreview.self, forKey: .replyPreview)
        version = try c.decode(Int64.self, forKey: .version)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
        call = try c.decodeIfPresent(CallHistory.self, forKey: .call)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        forwardedFrom = try c.decodeIfPresent(ForwardedMessageOrigin.self, forKey: .forwardedFrom)
    }
    /// Кодирует сообщение в формате API переписки.
    /// - Parameter encoder: Кодировщик, в который записываются поля модели.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(String(sequence), forKey: .sequence)
        try c.encodeIfPresent(conversationId, forKey: .conversationId)
        try c.encode(senderId, forKey: .senderId); try c.encode(senderName, forKey: .senderName)
        try c.encode(clientRequestId, forKey: .clientRequestId); try c.encode(text, forKey: .text)
        try c.encodeIfPresent(replyTo, forKey: .replyTo); try c.encodeIfPresent(replyPreview, forKey: .replyPreview)
        try c.encode(version, forKey: .version); try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt); try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try c.encode(attachments, forKey: .attachments); try c.encodeIfPresent(call, forKey: .call)
        try c.encode(pinned, forKey: .pinned); try c.encodeIfPresent(forwardedFrom, forKey: .forwardedFrom)
    }
}

public struct MessagePage: Decodable, Sendable {
    public let items: [ChatMessage]
    public let nextCursor: String?
    public let unreadCount: Int
    public let lastReadMessageId: UUID?
}
public struct ReadState: Decodable, Sendable {
    public let unreadCount: Int
    public let lastReadMessageId: UUID?
}
public struct MessageDraft: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID { clientRequestId }
    public let clientRequestId: UUID
    public let text: String
    public let replyTo: UUID?
    public let attachmentIds: [UUID]
    /// Подготавливает исходящее сообщение, проверяя текст, список вложений и наличие содержимого.
    /// - Parameters:
    ///   - id: Идентификатор клиентского запроса для повторной отправки того же сообщения.
    ///   - text: Текст сообщения.
    ///   - replyTo: Идентификатор сообщения, на которое отвечает пользователь.
    ///   - attachmentIds: Идентификаторы вложений в порядке прикрепления.
    public init(id: UUID = UUID(), text: String, replyTo: UUID? = nil, attachmentIds: [UUID] = []) throws {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.unicodeScalars.count <= 4000, !normalized.contains("\0"),
              !normalized.isEmpty || !attachmentIds.isEmpty,
              attachmentIds.count <= 5, Set(attachmentIds).count == attachmentIds.count else { throw ClientError.invalidInput }
        self.clientRequestId = id; self.text = normalized; self.replyTo = replyTo; self.attachmentIds = attachmentIds
    }
}

/// REST, mutation responses and WS share this merge rule. A stale page cannot resurrect a tombstone.
public struct MessageTimeline: Sendable {
    /// Упорядоченный снимок истории. Повторное чтение не сортирует сообщения и не копирует буфер.
    public private(set) var messages: [ChatMessage] = []
    private var positions: [UUID: Int] = [:]
    /// Создаёт пустую локальную историю сообщений.
    public init() {}

    /// Убирает выбранные сообщения из локальной истории.
    /// - Parameter ids: Идентификаторы выбранных сообщений.
    public mutating func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        messages.removeAll { ids.contains($0.id) }
        rebuildPositions()
    }
    /// Объединяет сообщения одного чата, оставляя для каждого идентификатора самую новую версию.
    /// - Parameters:
    ///   - incoming: Входящие версии сообщений для объединения с историей.
    ///   - conversation: Идентификатор чата.
    public mutating func merge(_ incoming: [ChatMessage], conversation: UUID) {
        var unordered: [UUID: ChatMessage] = [:]
        for message in incoming where message.conversationId == conversation {
            if let queued = unordered[message.id] {
                if message.version > queued.version { unordered[message.id] = message }
                continue
            }
            if let index = positions[message.id] {
                guard messages[index].version < message.version else { continue }
                if messages[index].sequence == message.sequence {
                    messages[index] = message
                    continue
                }
            } else if messages.last.map({ Self.precedes($0, message) }) ?? true {
                positions[message.id] = messages.count
                messages.append(message)
                continue
            }
            unordered[message.id] = message
        }
        guard !unordered.isEmpty else { return }

        // Сортируем только старую страницу и записи с изменившимся порядком, затем сливаем за один проход.
        var page = unordered.values.sorted(by: Self.precedes)[...]
        var merged: [ChatMessage] = []
        merged.reserveCapacity(messages.count + page.count)
        for existing in messages where unordered[existing.id] == nil {
            while let first = page.first, Self.precedes(first, existing) {
                merged.append(page.removeFirst())
            }
            merged.append(existing)
        }
        merged.append(contentsOf: page)
        messages = merged
        rebuildPositions()
    }

    /// Сравнивает порядок сообщений и разрешает совпадения номеров по стабильному идентификатору.
    /// - Parameters:
    ///   - lhs: Первое сообщение.
    ///   - rhs: Второе сообщение.
    private static func precedes(_ lhs: ChatMessage, _ rhs: ChatMessage) -> Bool {
        lhs.sequence == rhs.sequence ? lhs.id.uuidString < rhs.id.uuidString : lhs.sequence < rhs.sequence
    }

    /// Обновляет индекс после сдвига строк при загрузке страницы или удалении.
    private mutating func rebuildPositions() {
        positions.removeAll(keepingCapacity: true)
        for (index, message) in messages.enumerated() { positions[message.id] = index }
    }
}
