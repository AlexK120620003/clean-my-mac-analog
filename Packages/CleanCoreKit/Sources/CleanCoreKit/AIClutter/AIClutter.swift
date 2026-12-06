import Foundation

/// An AI tool whose downloaded models, caches and logs the AI Clutter screen lists.
public struct AITool: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let symbol: String
    /// One line under the tool name on the screen.
    public let summary: String
    /// Apps that must not be running while their files are removed (Electron caches, models in use).
    public let bundleIDs: [String]

    public init(id: String, name: String, symbol: String, summary: String, bundleIDs: [String] = []) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.summary = summary
        self.bundleIDs = bundleIDs
    }
}

public enum AIClutterKind: String, Sendable, CaseIterable {
    case model, cache, logs, history, oldVersion, virtualMachine

    public var title: String {
        switch self {
        case .model: "Model"
        case .cache: "Cache"
        case .logs: "Logs"
        case .history: "Chat history"
        case .oldVersion: "Old version"
        case .virtualMachine: "Virtual machine"
        }
    }

    /// Models, chat history and virtual machines are the user's own choice to keep: never pre-selected.
    public var risk: Risk {
        switch self {
        case .model, .history, .virtualMachine: .review
        case .cache, .logs, .oldVersion: .safe
        }
    }

    public var symbol: String {
        switch self {
        case .model: "cube"
        case .cache: "archivebox"
        case .logs: "doc.text"
        case .history: "bubble.left.and.bubble.right"
        case .oldVersion: "clock.arrow.circlepath"
        case .virtualMachine: "shippingbox"
        }
    }
}

/// Where one kind of AI clutter lives. Paths are "~" glob patterns (`*` within one segment).
public struct AIClutterRule: Sendable {
    public enum Rows: Sendable, Equatable {
        /// Every match is its own row (a model, a project's chats, a version).
        case each
        /// All matches form one row with this title ("App cache").
        case combined(String)
    }

    public let id: String
    public let toolID: String
    public let kind: AIClutterKind
    public let paths: [String]
    public let rows: Rows
    /// Per pattern, leave the highest version name alone (the one in use).
    public let keepNewest: Bool
    public let reason: String

    public init(id: String, toolID: String, kind: AIClutterKind, paths: [String], rows: Rows = .each, keepNewest: Bool = false, reason: String) {
        self.id = id
        self.toolID = toolID
        self.kind = kind
        self.paths = paths
        self.rows = rows
        self.keepNewest = keepNewest
        self.reason = reason
    }
}

/// One row on the AI Clutter screen. A row can hold several files: an Ollama model is its
/// manifest plus the blobs no other model uses; "App cache" is a few Electron cache folders.
public struct AIClutterEntry: Identifiable, Sendable, Hashable {
    public let id: String
    public let tool: AITool
    public let kind: AIClutterKind
    public let title: String
    /// Extra fact shown next to the title ("Dataset", "Shares 2.0 GB with other models").
    public let detail: String?
    public let reason: String
    public let items: [ScanItem]

    public init(id: String, tool: AITool, kind: AIClutterKind, title: String, detail: String? = nil, reason: String, items: [ScanItem]) {
        self.id = id
        self.tool = tool
        self.kind = kind
        self.title = title
        self.detail = detail
        self.reason = reason
        self.items = items
    }

    public var risk: Risk { kind.risk }
    public var sizeBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
    public var modified: Date? { items.compactMap(\.lastUsed).max() }
    public var urls: [URL] { items.map(\.url) }
}

public struct AIClutterScanResult: Sendable {
    public let entries: [AIClutterEntry]
    /// Folders that exist but could not be listed (other apps' data without Full Disk Access).
    public let inaccessible: [URL]
    public let finishedAt: Date

    public init(entries: [AIClutterEntry], inaccessible: [URL], finishedAt: Date = Date()) {
        self.entries = entries
        self.inaccessible = inaccessible
        self.finishedAt = finishedAt
    }

    public var totalBytes: Int64 { entries.reduce(0) { $0 + $1.sizeBytes } }

    /// Tools that have something on disk, biggest first.
    public var tools: [AITool] {
        let present = Set(entries.map(\.tool.id))
        return AIClutterCatalog.tools.filter { present.contains($0.id) }
            .sorted { bytes(for: $0) > bytes(for: $1) }
    }

    public func entries(for tool: AITool) -> [AIClutterEntry] { entries.filter { $0.tool.id == tool.id } }
    public func bytes(for tool: AITool) -> Int64 { entries(for: tool).reduce(0) { $0 + $1.sizeBytes } }
}
