import Foundation

/// One message in a Chater conversation.
struct ChaterMessage: Codable, Identifiable, Equatable {
    let id: UUID
    /// `user`, `assistant`, or `context`.
    ///
    /// `context` is material the app inserted, not something the person typed:
    /// it carries the part of the agent's Session that moved since the last
    /// question. Keeping it a separate role means the transcript can draw it
    /// differently while the wire still sends it as the person's turn.
    let role: String
    let text: String
    let createdAt: Date

    /// Whether this message came from the person.
    var isUser: Bool { role == "user" }

    /// Whether this message is inserted Session material.
    var isContext: Bool { role == "context" }

    /// The role to send to the provider.
    ///
    /// A provider accepts only `user` and `assistant`. Inserted context is
    /// framed as the person's own words because that is the only way to hand a
    /// chat model a block of background without inventing a system turn partway
    /// down the conversation.
    var wireRole: String { isContext ? "user" : role }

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
    /// Fingerprints of the Session entries already handed to the model.
    ///
    /// Stored rather than derived because the conversation outlives the reason
    /// it was read: reopening the companion must not re-append material the
    /// model has already seen. An older conversation decodes with an empty list,
    /// which simply reports everything as new once and then settles.
    var delivered: [String]

    /// Build a conversation, defaulting the delivery record.
    /// @param sessionId - the Session it belongs to.
    /// @param title - the Session's title.
    /// @param messages - the messages so far.
    /// @param updatedAt - when it last changed.
    /// @param delivered - fingerprints already handed over.
    init(
        sessionId: String,
        title: String,
        messages: [ChaterMessage],
        updatedAt: Date,
        delivered: [String] = []
    ) {
        self.sessionId = sessionId
        self.title = title
        self.messages = messages
        self.updatedAt = updatedAt
        self.delivered = delivered
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, title, messages, updatedAt, delivered
    }

    /// Decode, treating a missing delivery record as "nothing sent yet".
    /// @param decoder - the decoder to read from.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = (try? container.decode(String.self, forKey: .sessionId)) ?? ""
        title = (try? container.decode(String.self, forKey: .title)) ?? ""
        messages = (try? container.decode([ChaterMessage].self, forKey: .messages)) ?? []
        updatedAt = (try? container.decode(Date.self, forKey: .updatedAt)) ?? Date()
        delivered = (try? container.decode([String].self, forKey: .delivered)) ?? []
    }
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

    /// Fingerprints of the Session entries already handed to the model.
    @Published private(set) var delivered: [String] = []

    /// The defaults key holding every conversation.
    private static let storageKey = "chater.conversations"

    /// The defaults store backing this instance.
    private let defaults: UserDefaults

    /// A pending write, coalescing a burst of streaming changes into one write.
    private var persistWorkItem: DispatchWorkItem?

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
            delivered = conversations[index].delivered
        } else {
            messages = []
            delivered = []
            conversations.insert(
                ChaterConversation(
                    sessionId: sessionId,
                    title: title,
                    messages: [],
                    updatedAt: Date(),
                    delivered: []
                ),
                at: 0
            )
            persist()
        }
    }

    /// Record that these entries have been handed to the model.
    ///
    /// The list grows rather than being replaced, because entries are appended
    /// to an ongoing conversation: forgetting an early one would make it look
    /// new again on a later send and duplicate it.
    /// @param fingerprints - the fingerprints just delivered.
    func markDelivered(_ fingerprints: [String]) {
        guard !fingerprints.isEmpty else { return }
        var known = Set(delivered)
        var added = false
        for fingerprint in fingerprints where !known.contains(fingerprint) {
            known.insert(fingerprint)
            delivered.append(fingerprint)
            added = true
        }
        if added { flush() }
    }

    /// Append one message and save.
    /// @param message - the message to append.
    func append(_ message: ChaterMessage) {
        messages.append(message)
        flush()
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
        schedulePersist()
    }

    /// Append a delta to the last assistant message, creating one when absent.
    ///
    /// Streaming calls this once per token, so it must not touch storage: a
    /// reply of a few thousand tokens would otherwise re-encode and rewrite
    /// every stored conversation a few thousand times, and the phone freezes
    /// while it does. The text is kept in memory and written on a later tick.
    /// @param delta - the text to append.
    func appendToLastAssistant(_ delta: String) {
        guard let index = messages.lastIndex(where: { $0.role == "assistant" }) else {
            messages.append(ChaterMessage(role: "assistant", text: delta))
            schedulePersist()
            return
        }
        let existing = messages[index]
        messages[index] = ChaterMessage(
            id: existing.id,
            role: existing.role,
            text: existing.text + delta,
            createdAt: existing.createdAt
        )
        schedulePersist()
    }

    /// Write the conversation once the current burst of changes settles.
    ///
    /// Coalescing matters while a reply streams: without it every token costs a
    /// full encode-and-write of the whole conversation, which grows as the
    /// conversation does.
    private func schedulePersist() {
        persistWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveNow()
        }
        persistWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Write the open conversation immediately.
    ///
    /// Called when a burst ends: sending, stopping, clearing, and closing the
    /// panel all need the text to be on disk right away.
    func flush() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        saveNow()
    }

    /// Write the open conversation back to storage immediately.
    private func saveNow() {
        guard !sessionId.isEmpty else { return }
        if let index = conversations.firstIndex(where: { $0.sessionId == sessionId }) {
            conversations[index].messages = messages
            conversations[index].title = title
            conversations[index].delivered = delivered
            conversations[index].updatedAt = Date()
        } else {
            conversations.append(
                ChaterConversation(
                    sessionId: sessionId,
                    title: title,
                    messages: messages,
                    updatedAt: Date(),
                    delivered: delivered
                )
            )
        }
        persist()
    }

    /// Empty the open conversation.
    ///
    /// The delivery record is cleared with it: the next question re-reads the
    /// Session from scratch, so everything counts as new again. Keeping the old
    /// fingerprints would silently suppress the very transcript the person just
    /// asked to start over from.
    func clear() {
        messages = []
        delivered = []
        flush()
    }

    /// Delete every stored conversation.
    func clearAll() {
        messages = []
        delivered = []
        conversations = []
        defaults.removeObject(forKey: Self.storageKey)
    }

    /// Whether the open conversation has anything in it.
    var isEmpty: Bool { messages.isEmpty }
}
