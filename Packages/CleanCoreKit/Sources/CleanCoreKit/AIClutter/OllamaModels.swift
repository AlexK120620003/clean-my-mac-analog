import Foundation

/// Ollama keeps each model as a manifest (`models/manifests/<registry>/<namespace>/<model>/<tag>`,
/// JSON listing layer digests) plus content-addressed blobs (`models/blobs/sha256-<hex>`) that
/// several models can share. Removing a model here does what `ollama rm` does: its manifest and
/// the blobs no other model uses. The row's size is what that frees.
public struct OllamaModelFinder: Sendable {
    public let fileSystem: FileSystem
    public let readData: @Sendable (URL) -> Data?

    public init(fileSystem: FileSystem, readData: @escaping @Sendable (URL) -> Data?) {
        self.fileSystem = fileSystem
        self.readData = readData
    }

    struct Manifest: Decodable {
        struct Layer: Decodable { let digest: String }
        let config: Layer?
        let layers: [Layer]?

        var digests: [String] { ([config].compactMap { $0 } + (layers ?? [])).map(\.digest) }
    }

    struct Model {
        let name: String
        let manifest: URL
        let modified: Date?
        let manifestSize: Int64
        let digests: [String]
    }

    var root: String { fileSystem.expandTilde(AIClutterCatalog.ollamaModelsRoot) }

    public static let reason = "Pulled with ollama pull. Removing it is the same as ollama rm; pull it again to get it back."

    public func find() -> [AIClutterEntry] {
        let manifestsRoot = root + "/manifests"
        let models = manifestFiles(under: manifestsRoot).compactMap { url -> Model? in
            guard let data = readData(url), let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return nil }
            let info = try? fileSystem.info(at: url)
            let relative = url.path.dropFirst(manifestsRoot.count + 1).split(separator: "/").map(String.init)
            return Model(name: Self.displayName(relative), manifest: url, modified: info?.modified,
                         manifestSize: info?.allocatedSize ?? 0, digests: Array(Set(manifest.digests)))
        }
        var users: [String: Int] = [:]
        for model in models { for digest in model.digests { users[digest, default: 0] += 1 } }

        let tool = AIClutterCatalog.ollama
        return models.map { model in
            var items = [scanItem(model.manifest, size: model.manifestSize, modified: model.modified)]
            var sharedBytes: Int64 = 0
            for digest in model.digests {
                let blob = URL(fileURLWithPath: root + "/blobs/" + digest.replacingOccurrences(of: ":", with: "-"))
                guard let info = try? fileSystem.info(at: blob), !info.isDirectory, !info.isSymlink else { continue }
                if users[digest, default: 0] > 1 {
                    sharedBytes += info.allocatedSize
                } else {
                    items.append(scanItem(blob, size: info.allocatedSize, modified: model.modified))
                }
            }
            let detail = sharedBytes > 0 ? "Shares \(ByteFormat.string(sharedBytes)) with other models" : nil
            return AIClutterEntry(id: "ollama:" + model.name, tool: tool, kind: .model, title: model.name, detail: detail,
                                  reason: Self.reason, items: items)
        }
    }

    func scanItem(_ url: URL, size: Int64, modified: Date?) -> ScanItem {
        ScanItem(url: url, sizeBytes: size, isDirectory: false, moduleID: .aiClutter, categoryID: "ollama-models",
                 risk: .review, selectedByDefault: false, reason: Self.reason, lastUsed: modified, mode: .trash)
    }

    /// Manifest files: leaves of the manifests tree (registry/namespace/model/tag).
    func manifestFiles(under path: String) -> [URL] {
        var files: [URL] = []
        var stack: [(URL, Int)] = [(URL(fileURLWithPath: path, isDirectory: true), 0)]
        while let next = stack.popLast() {
            let (dir, depth) = next
            guard depth < 6, let children = try? fileSystem.contentsOfDirectory(at: dir) else { continue }
            for child in children where !child.lastPathComponent.hasPrefix(".") {
                guard let info = try? fileSystem.info(at: child), !info.isSymlink else { continue }
                if info.isDirectory { stack.append((child, depth + 1)) } else { files.append(child) }
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    /// ["registry.ollama.ai", "library", "llama3.2", "3b"] -> "llama3.2:3b";
    /// ["registry.ollama.ai", "jmorgan", "mixtral", "latest"] -> "jmorgan/mixtral:latest";
    /// ["hf.co", "bartowski", "Qwen-GGUF", "Q4_K_M"] -> "hf.co/bartowski/Qwen-GGUF:Q4_K_M".
    public static func displayName(_ components: [String]) -> String {
        guard let tag = components.last, components.count >= 2 else { return components.joined(separator: "/") }
        var path = Array(components.dropLast())
        if path.first == "registry.ollama.ai" {
            path.removeFirst()
            if path.first == "library", path.count > 1 { path.removeFirst() }
        }
        return path.joined(separator: "/") + ":" + tag
    }
}
