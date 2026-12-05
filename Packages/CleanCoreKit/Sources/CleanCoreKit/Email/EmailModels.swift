import Foundation

/// Metadata of one Gmail message: what Email Cleanup needs to group and act on it.
/// Bodies and attachments are never fetched (Gmail `format=metadata`).
public struct EmailMessage: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public var threadID: String
    public var senderName: String
    /// Lowercased address from the From header. Empty when the header is missing or unreadable.
    public var senderEmail: String
    public var subject: String
    public var date: Date
    /// Gmail's own size estimate in bytes (headers, body and attachments).
    public var sizeBytes: Int64
    public var labelIDs: Set<String>
    /// Raw `List-Unsubscribe` header, nil when the message has none.
    public var listUnsubscribe: String?
    /// True when `List-Unsubscribe-Post: List-Unsubscribe=One-Click` is present (RFC 8058).
    public var oneClickPost: Bool

    public init(id: String, threadID: String = "", senderName: String, senderEmail: String, subject: String, date: Date,
                sizeBytes: Int64, labelIDs: Set<String>, listUnsubscribe: String? = nil, oneClickPost: Bool = false) {
        self.id = id
        self.threadID = threadID
        self.senderName = senderName
        self.senderEmail = senderEmail
        self.subject = subject
        self.date = date
        self.sizeBytes = sizeBytes
        self.labelIDs = labelIDs
        self.listUnsubscribe = listUnsubscribe
        self.oneClickPost = oneClickPost
    }

    public var isUnread: Bool { labelIDs.contains(GmailLabel.unread) }
    public var isInInbox: Bool { labelIDs.contains(GmailLabel.inbox) }
    public var isSpam: Bool { labelIDs.contains(GmailLabel.spam) }
    public var isDraft: Bool { labelIDs.contains(GmailLabel.draft) }
    public var isSent: Bool { labelIDs.contains(GmailLabel.sent) }
    public var isStarred: Bool { labelIDs.contains(GmailLabel.starred) }
    public var isImportant: Bool { labelIDs.contains(GmailLabel.important) }

    public var unsubscribe: UnsubscribeOptions? {
        guard let header = listUnsubscribe else { return nil }
        let options = UnsubscribeOptions(header: header, oneClickPost: oneClickPost)
        return options.isEmpty ? nil : options
    }
}

/// Gmail system label IDs.
public enum GmailLabel {
    public static let inbox = "INBOX"
    public static let unread = "UNREAD"
    public static let spam = "SPAM"
    public static let trash = "TRASH"
    public static let draft = "DRAFT"
    public static let sent = "SENT"
    public static let starred = "STARRED"
    public static let important = "IMPORTANT"
    public static let promotions = "CATEGORY_PROMOTIONS"
    public static let social = "CATEGORY_SOCIAL"
    public static let updates = "CATEGORY_UPDATES"
    public static let forums = "CATEGORY_FORUMS"
}

/// A connected mailbox.
public struct EmailAccount: Codable, Sendable, Hashable {
    public let email: String
    public let messagesTotal: Int

    public init(email: String, messagesTotal: Int) {
        self.email = email
        self.messagesTotal = messagesTotal
    }
}

/// The local copy of a mailbox's metadata. Lets a rescan fetch only what changed.
public struct EmailSnapshot: Codable, Sendable {
    public var account: String
    public var messages: [String: EmailMessage]
    /// Draft ID for each draft message ID (drafts are deleted by draft ID).
    public var draftIDs: [String: String]
    /// Gmail history ID at the start of the last finished listing; nil until one finished.
    public var historyID: String?
    public var updatedAt: Date
    /// Senders the user unsubscribed from here, so the list can say so.
    public var unsubscribed: [String: Date]
    /// True when the listing stopped at the message limit (the oldest mail was not read).
    public var truncated: Bool

    public init(account: String, messages: [String: EmailMessage] = [:], draftIDs: [String: String] = [:], historyID: String? = nil,
                updatedAt: Date = .distantPast, unsubscribed: [String: Date] = [:], truncated: Bool = false) {
        self.account = account
        self.messages = messages
        self.draftIDs = draftIDs
        self.historyID = historyID
        self.updatedAt = updatedAt
        self.unsubscribed = unsubscribed
        self.truncated = truncated
    }

    public var totalBytes: Int64 { messages.values.reduce(0) { $0 + $1.sizeBytes } }
}
