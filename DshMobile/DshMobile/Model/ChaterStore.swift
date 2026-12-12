import Foundation

/// One message in a Chater conversation.
struct ChaterMessage: Codable, Identifiable, Equatable {
    let id: UUID
    /// `user` or `assistant`.
    let role: String
    let text: String
    let createdAt: Date

    /// Whether this message came from the person.
    var isUser: Bool { role == "user" }

    /// Build a message, stamping it with the current time.
    /// @param role - `user` or `assistant`.
    /// @param text - the message body.
    init(role: String, text: String) {
        self.id = UUID()
        self.role = role
        self.text = text
        self.createdAt = Date()
    }

    /// Build a message with a fixed identity, used when replacing streamed text.
    /// @param id - the identity to keep.
    /// @param role - `user` or `assistant`.
    /// @param text - the message body.
    /// @param createdAt - when it was first created.
    init(id: UUID, role: String, text: String, createdAt: Date) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
    }
}

/// The wire shape one provider call expects.
struct ChaterWireMessage: Codable {
    let role: String
    let content: String

    /// Build one wire message.
    /// @param role - `system`, `user`, or `assistant`.
    /// @param content - the body.
    init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

/// One saved Chater conversation, keyed to the Session it was opened from.
///
/// Conversations are kept per Session so reopening the companion on the same
/// Session resumes rather than starts over, while a different Session gets its
/// own history. Nothing here is sent anywhere except to the chosen provider.
struct ChaterConversation: Codable, Equatable {
    /// The Session this conversation belongs to.
    let sessionId: String
    /// The Session's title at the time it was opened.
    var title: String
    /// The messages exchanged so far.
    var messages: [ChaterMessage]
    /// When the conversation last changed.
    var updatedAt: Date
}

/// Persists Chater conversations on the phone.
///
/// Everything is local plaintext in `UserDefaults`. The person chose that over
/// the Keychain, so this type makes no attempt to encrypt; it does keep the
/// conversations keyed by Session so one Session's history never leaks into
/// another.
final class ChaterStore: ObservableObject {
    /// The messages of the conversation currently open.
    @Published private(set) var messages: [ChaterMessage] = []

    /// The Session the open conversation belongs to.
    @Published private(set) var sessionId: String = ""

    /// The title of the open conversation's Session.
    @Published private(set) var title: String = ""

    /// Every stored conversation, newest first.
    @Published private(set) var conversations: [ChaterConversation] = []

    /// The defaults key holding every conversation.
    private static let storageKey = "chater.conversations"

    /// The defaults store backing this instance.
    private let defaults: UserDefaults

    /// Read every stored conversation.
    /// @param defaults - the store to read from.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.conversations = Self.load(from: defaults)
    }

    /// Load and sort the stored conversations.
    /// @param defaults - the store to read from.
    /// @returns the conversations, newest first.
    private static func load(from defaults: UserDefaults) -> [ChaterConversation] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        guard let decoded = try? JSONDecoder().decode([ChaterConversation].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Write every conversation back.
    private func persist() {
        conversations.sort { $0.updatedAt > $1.updatedAt }
        guard let data = try? JSONEncoder().encode(conversations) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    /// Open the conversation belonging to a Session, creating an empty one when
    /// this Session has never been opened.
    /// @param sessionId - the Session to open.
    /// @param title - the Session's title, stored for the history list.
    func open(sessionId: String, title: String) {
        self.sessionId = sessionId
        self.title = title
        if let index = conversations.firstIndex(where: { $0.sessionId == sessionId }) {
            messages = conversations[index].messages
        } else {
            messages = []
            conversations.insert(
                ChaterConversation(
                    sessionId: sessionId,
                    title: title,
                    messages: [],
                    updatedAt: Date()
                ),
                at: 0
            )
            persist()
        }
    }

    /// Append one message and save.
    /// @param message - the message to append.
    func append(_ message: ChaterMessage) {
        messages.append(message)
        save()
    }

    /// Replace the text of the last assistant message.
    ///
    /// Streaming writes partial text here rather than appending, so a reply
    /// interrupted midway still leaves one coherent message behind.
    /// @param text - the full text so far.
    func updateLastAssistant(_ text: String) {
        guard let index = messages.lastIndex(where: { $0.role == "assistant" }) else { return }
        let existing = messages[index]
        messages[index] = ChaterMessage(id: existing.id, role: existing.role, text: text, createdAt: existing.createdAt)
        save()
    }

    /// Append a delta to the last assistant message, creating one when absent.
    /// @param delta - the text to append.
    func appendToLastAssistant(_ delta: String) {
        guard let index = messages.lastIndex(where: { $0.role == "assistant" }) else {
            append(ChaterMessage(role: "assistant", text: delta))
            return
        }
        let existing = messages[index]
        messages[index] = ChaterMessage(
            id: existing.id,
            role: existing.role,
            text: existing.text + delta,
            createdAt: existing.createdAt
        )
        save()
    }

    /// Write the open conversation back to storage.
    private func save() {
        guard !sessionId.isEmpty else { return }
        if let index = conversations.firstIndex(where: { $0.sessionId == sessionId }) {
            conversations[index].messages = messages
            conversations[index].title = title
            conversations[index].updatedAt = Date()
        } else {
            conversations.append(
                ChaterConversation(
                    sessionId: sessionId,
                    title: title,
                    messages: messages,
                    updatedAt: Date()
                )
            )
        }
        persist()
    }

    /// Empty the open conversation.
    func clear() {
        messages = []
        save()
    }

    /// Delete every stored conversation.
    func clearAll() {
        messages = []
        conversations = []
        defaults.removeObject(forKey: Self.storageKey)
    }

    /// Whether the open conversation has anything in it.
    var isEmpty: Bool { messages.isEmpty }
}
