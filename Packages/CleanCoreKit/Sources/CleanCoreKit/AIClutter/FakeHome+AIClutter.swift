import Foundation

/// AI Clutter fixtures for demo mode and tests: two Ollama models sharing a blob, a Hugging
/// Face model and dataset, Claude and Cursor caches, Claude Code chats and an old version.
public extension FakeHome {
    static let aiOllamaManifests: [String: String] = [
        "registry.ollama.ai/library/llama3.2/3b": #"{"config":{"digest":"sha256:c0f1"},"layers":[{"digest":"sha256:a11a"},{"digest":"sha256:5ha2"}]}"#,
        "registry.ollama.ai/library/llama3.2-vision/latest": #"{"config":{"digest":"sha256:c0f2"},"layers":[{"digest":"sha256:b22b"},{"digest":"sha256:5ha2"}]}"#,
    ]

    static func addAIClutter(to fs: InMemoryFileSystem, home: String = "/Users/alex", now: Date = Date()) {
        let mb: Int64 = 1_000_000
        func file(_ rel: String, _ size: Int64, ageDays: Double) {
            fs.addFile(home + "/" + rel, size: size, modified: now.addingTimeInterval(-ageDays * 86_400))
        }
        for path in aiOllamaManifests.keys { file(".ollama/models/manifests/" + path, 1_000, ageDays: 40) }
        file(".ollama/models/blobs/sha256-c0f1", 1_000, ageDays: 40)
        file(".ollama/models/blobs/sha256-c0f2", 1_000, ageDays: 40)
        file(".ollama/models/blobs/sha256-a11a", 2_019 * mb, ageDays: 40)
        file(".ollama/models/blobs/sha256-b22b", 7_800 * mb, ageDays: 40)
        file(".ollama/models/blobs/sha256-5ha2", 12 * mb, ageDays: 40)
        file(".ollama/logs/server.log", 4 * mb, ageDays: 1)

        file(".cache/huggingface/hub/models--openai--whisper-large-v3/blobs/9f1e", 3_090 * mb, ageDays: 120)
        file(".cache/huggingface/hub/datasets--mozilla-foundation--common_voice/blobs/aa01", 640 * mb, ageDays: 200)

        file("Library/Application Support/Claude/Cache/Cache_Data/data_1", 22 * mb, ageDays: 0)
        file("Library/Application Support/Claude/Code Cache/js/index", 48 * mb, ageDays: 2)
        file("Library/Logs/Claude/main.log", 6 * mb, ageDays: 0)
        file("Library/Application Support/Claude/claude-code/2.1.300/claude", 180 * mb, ageDays: 30)
        file("Library/Application Support/Claude/claude-code/2.1.331/claude", 182 * mb, ageDays: 2)

        file(".claude/projects/-Users-alex-Programs-diploma/1a2b.jsonl", 310 * mb, ageDays: 95)
        file(".claude/projects/-Users-alex-Programs-old-prototype/9f8e.jsonl", 42 * mb, ageDays: 220)

        file("Library/Application Support/Cursor/CachedData/abc/chrome/js", 210 * mb, ageDays: 10)
        file("Library/Application Support/Cursor/logs/20261120/main.log", 3 * mb, ageDays: 10)
        file("Library/Caches/com.openai.chat/Cache.db", 95 * mb, ageDays: 3)
        fs.addDirectory(home + "/Programs/diploma")
    }

    /// Manifest contents for `addAIClutter`, keyed by full path.
    static func aiClutterReadData(home: String = "/Users/alex") -> @Sendable (URL) -> Data? {
        let byPath = Dictionary(uniqueKeysWithValues: aiOllamaManifests.map { (home + "/.ollama/models/manifests/" + $0.key, Data($0.value.utf8)) })
        return { url in byPath[url.path] }
    }
}
