import Foundation

/// The AI tools AI Clutter knows and where each keeps its files on macOS. Only default
/// locations: a tool pointed elsewhere (OLLAMA_MODELS, HF_HOME) is not found, never guessed.
public enum AIClutterCatalog {
    public static let ollama = AITool(id: "ollama", name: "Ollama", symbol: "cube.box",
                                      summary: "Local models pulled with ollama pull, and the server logs.",
                                      bundleIDs: ["com.electron.ollama"])
    public static let lmStudio = AITool(id: "lmstudio", name: "LM Studio", symbol: "cube.transparent",
                                        summary: "Models downloaded in LM Studio, and its server logs.",
                                        bundleIDs: ["ai.elementlabs.lmstudio"])
    public static let huggingFace = AITool(id: "huggingface", name: "Hugging Face", symbol: "shippingbox",
                                           summary: "Models and datasets cached by transformers, diffusers and huggingface_hub.")
    public static let pytorch = AITool(id: "pytorch", name: "PyTorch Hub", symbol: "flame",
                                       summary: "Pretrained weights downloaded by torch.hub and torchvision.")
    public static let whisper = AITool(id: "whisper", name: "Whisper", symbol: "waveform",
                                       summary: "Speech models downloaded by the openai-whisper Python package.")
    public static let superwhisper = AITool(id: "superwhisper", name: "superwhisper", symbol: "mic",
                                            summary: "On-device dictation models.",
                                            bundleIDs: ["com.superduper.superwhisper"])
    public static let gpt4all = AITool(id: "gpt4all", name: "GPT4All", symbol: "cube",
                                       summary: "Local models downloaded in GPT4All.")
    public static let claude = AITool(id: "claude", name: "Claude", symbol: "sparkle",
                                      summary: "Claude desktop app: web cache, logs, older bundled Claude Code versions and its Linux virtual machine.",
                                      bundleIDs: ["com.anthropic.claudefordesktop"])
    public static let claudeCode = AITool(id: "claudecode", name: "Claude Code", symbol: "terminal",
                                          summary: "Claude Code CLI: chats saved per project folder, older versions and logs.")
    public static let chatGPT = AITool(id: "chatgpt", name: "ChatGPT", symbol: "bubble.left",
                                       summary: "ChatGPT desktop app cache.",
                                       bundleIDs: ["com.openai.chat"])
    public static let codex = AITool(id: "codex", name: "Codex", symbol: "chevron.left.forwardslash.chevron.right",
                                     summary: "Codex app and CLI: caches and logs. Sessions are left alone.",
                                     bundleIDs: ["com.openai.codex"])
    public static let cursor = AITool(id: "cursor", name: "Cursor", symbol: "cursorarrow.rays",
                                      summary: "Cursor editor: web and extension caches, logs.",
                                      bundleIDs: ["com.todesktop.230313mzl4w4u92"])
    public static let windsurf = AITool(id: "windsurf", name: "Windsurf", symbol: "wind",
                                        summary: "Windsurf editor: web and extension caches, logs.",
                                        bundleIDs: ["com.exafunction.windsurf"])

    public static let tools: [AITool] = [ollama, lmStudio, huggingFace, pytorch, whisper, superwhisper, gpt4all,
                                         claude, claudeCode, chatGPT, codex, cursor, windsurf]

    public static func tool(_ id: String) -> AITool? { tools.first { $0.id == id } }

    /// Ollama models are not plain folders: they are read from manifests (see `OllamaModelFinder`).
    public static let ollamaModelsRoot = "~/.ollama/models"

    static let modelReason = "Downloaded model. Remove it if you no longer use it; the tool downloads it again when you pick it."
    static let cacheReason = "Cache. The app rebuilds it when needed."
    static let logsReason = "Logs. Only useful when reporting a bug."

    /// Electron apps keep their web caches next to their settings: only the cache folders are listed.
    static func electronCaches(_ supportFolder: String, extra: [String] = []) -> [String] {
        ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GPUPersistentCache"]
            .map { "~/Library/Application Support/\(supportFolder)/\($0)" } + extra
    }

    public static let rules: [AIClutterRule] = [
        AIClutterRule(id: "ollama-logs", toolID: "ollama", kind: .logs, paths: ["~/.ollama/logs/*"],
                      rows: .combined("Server logs"), reason: logsReason),

        AIClutterRule(id: "lmstudio-models", toolID: "lmstudio", kind: .model,
                      paths: ["~/.lmstudio/models/*/*", "~/.cache/lm-studio/models/*/*"], reason: modelReason),
        AIClutterRule(id: "lmstudio-logs", toolID: "lmstudio", kind: .logs, paths: ["~/.lmstudio/server-logs/*"],
                      rows: .combined("Server logs"), reason: logsReason),

        AIClutterRule(id: "hf-hub", toolID: "huggingface", kind: .model,
                      paths: ["~/.cache/huggingface/hub/models--*", "~/.cache/huggingface/hub/datasets--*",
                              "~/.cache/huggingface/hub/spaces--*"],
                      reason: "Cached from the Hugging Face Hub. Code that loads it downloads it again on the next run."),
        AIClutterRule(id: "hf-xet", toolID: "huggingface", kind: .cache, paths: ["~/.cache/huggingface/xet/*"],
                      rows: .combined("Download cache"), reason: "Chunk cache used while downloading from the Hub. Rebuilt as needed."),

        AIClutterRule(id: "torch-checkpoints", toolID: "pytorch", kind: .model, paths: ["~/.cache/torch/hub/checkpoints/*"],
                      reason: "Pretrained weights. torch.hub downloads them again when code asks for them."),

        AIClutterRule(id: "whisper-models", toolID: "whisper", kind: .model, paths: ["~/.cache/whisper/*.pt"],
                      reason: "Whisper model. Downloaded again the next time a script loads it."),

        AIClutterRule(id: "superwhisper-models", toolID: "superwhisper", kind: .model,
                      paths: ["~/Library/Application Support/superwhisper/models/*/*/*"],
                      reason: "Dictation model. superwhisper downloads it again if you choose it in its settings."),

        AIClutterRule(id: "gpt4all-models", toolID: "gpt4all", kind: .model,
                      paths: ["~/Library/Application Support/nomic.ai/GPT4All/*.gguf"], reason: modelReason),

        AIClutterRule(id: "claude-cache", toolID: "claude", kind: .cache,
                      paths: electronCaches("Claude", extra: ["~/Library/Caches/com.anthropic.claudefordesktop",
                                                              "~/Library/Caches/com.anthropic.claudefordesktop.ShipIt"]),
                      rows: .combined("App cache"), reason: cacheReason),
        AIClutterRule(id: "claude-logs", toolID: "claude", kind: .logs, paths: ["~/Library/Logs/Claude/*"],
                      rows: .combined("Logs"), reason: logsReason),
        AIClutterRule(id: "claude-old-versions", toolID: "claude", kind: .oldVersion,
                      paths: ["~/Library/Application Support/Claude/claude-code/*",
                              "~/Library/Application Support/Claude/claude-code-vm/*"],
                      keepNewest: true, reason: "Older Claude Code build kept after an update. The newest one stays."),
        AIClutterRule(id: "claude-vm", toolID: "claude", kind: .virtualMachine,
                      paths: ["~/Library/Application Support/Claude/vm_bundles/*"],
                      reason: "Linux system image Claude runs code and Cowork tasks in. Claude downloads it again, several GB, the next time it needs it."),

        AIClutterRule(id: "claudecode-projects", toolID: "claudecode", kind: .history, paths: ["~/.claude/projects/*"],
                      reason: "Claude Code chats started in this folder. Without them, claude --resume cannot reopen these conversations."),
        AIClutterRule(id: "claudecode-old-versions", toolID: "claudecode", kind: .oldVersion,
                      paths: ["~/.local/share/claude/versions/*"], keepNewest: true,
                      reason: "Older Claude Code version kept after an update. The newest one stays."),
        AIClutterRule(id: "claudecode-logs", toolID: "claudecode", kind: .logs, paths: ["~/Library/Caches/claude-cli-nodejs/*"],
                      rows: .combined("Logs"), reason: "MCP server and debug logs. Only useful when reporting a bug."),

        AIClutterRule(id: "chatgpt-cache", toolID: "chatgpt", kind: .cache, paths: ["~/Library/Caches/com.openai.chat"],
                      rows: .combined("App cache"), reason: cacheReason),

        AIClutterRule(id: "codex-cache", toolID: "codex", kind: .cache,
                      paths: ["~/Library/Caches/com.openai.codex", "~/Library/Caches/Codex", "~/.codex/cache",
                              "~/Library/Application Support/Codex/component_crx_cache",
                              "~/Library/Application Support/Codex/GraphiteDawnCache",
                              "~/Library/Application Support/Codex/GrShaderCache",
                              "~/Library/Application Support/Codex/ShaderCache"],
                      rows: .combined("App cache"), reason: cacheReason),
        AIClutterRule(id: "codex-logs", toolID: "codex", kind: .logs, paths: ["~/Library/Logs/com.openai.codex/*", "~/.codex/log/*"],
                      rows: .combined("Logs"), reason: logsReason),

        AIClutterRule(id: "cursor-cache", toolID: "cursor", kind: .cache,
                      paths: electronCaches("Cursor", extra: ["~/Library/Application Support/Cursor/CachedData",
                                                              "~/Library/Application Support/Cursor/CachedExtensionVSIXs",
                                                              "~/Library/Caches/com.todesktop.230313mzl4w4u92",
                                                              "~/Library/Caches/com.todesktop.230313mzl4w4u92.ShipIt"]),
                      rows: .combined("App cache"), reason: cacheReason),
        AIClutterRule(id: "cursor-logs", toolID: "cursor", kind: .logs, paths: ["~/Library/Application Support/Cursor/logs/*"],
                      rows: .combined("Logs"), reason: logsReason),

        AIClutterRule(id: "windsurf-cache", toolID: "windsurf", kind: .cache,
                      paths: electronCaches("Windsurf", extra: ["~/Library/Application Support/Windsurf/CachedData",
                                                                "~/Library/Application Support/Windsurf/CachedExtensionVSIXs",
                                                                "~/Library/Caches/com.exafunction.windsurf",
                                                                "~/Library/Caches/com.exafunction.windsurf.ShipIt"]),
                      rows: .combined("App cache"), reason: cacheReason),
        AIClutterRule(id: "windsurf-logs", toolID: "windsurf", kind: .logs, paths: ["~/Library/Application Support/Windsurf/logs/*"],
                      rows: .combined("Logs"), reason: logsReason),
    ]

    /// Names directly inside `folder` ("~/Library/Caches") that a rule of this catalog covers,
    /// whole or in part. System Junk leaves these to AI Clutter.
    public static func ownedNames(in folder: String) -> [String] {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        var names: [String] = []
        for pattern in rules.flatMap(\.paths) where pattern.hasPrefix(prefix) {
            guard let name = pattern.dropFirst(prefix.count).split(separator: "/").first.map(String.init),
                  !Glob.hasWildcard(name), !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }

    /// Removal policy: only inside the catalog's folders (and the exact cache folders it names),
    /// Trash only. A wildcard pattern allows items strictly inside its fixed prefix.
    public static func policy(home: String, exclusions: [String] = []) -> SafetyPolicy {
        let patterns = rules.flatMap(\.paths)
        let roots = patterns.filter { Glob.hasWildcard($0) }.map { SafetyPolicy.fixedPrefix(of: $0) }
            + [ollamaModelsRoot + "/manifests", ollamaModelsRoot + "/blobs"]
        let exact = patterns.filter { !Glob.hasWildcard($0) }
        return SafetyPolicy(home: home, allowedRoots: roots, allowedExactPaths: exact, allowsUserContent: false, userExclusions: exclusions)
    }
}
