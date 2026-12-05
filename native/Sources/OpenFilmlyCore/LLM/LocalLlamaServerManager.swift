import Foundation

/// 本地 `llama.cpp` (`llama-server`) 启动参数配置。
public struct LocalLlamaServerConfig: Equatable, Sendable {
    public let serverBinaryPath: String
    public let modelPath: String
    public let loraPath: String
    public let port: Int
    public let contextSize: Int
    public let gpuLayers: Int

    public init(
        serverBinaryPath: String = "",
        modelPath: String,
        loraPath: String = "",
        port: Int = 8080,
        contextSize: Int = 4096,
        gpuLayers: Int = 99
    ) {
        self.serverBinaryPath = serverBinaryPath
        self.modelPath = modelPath
        self.loraPath = loraPath
        self.port = port
        self.contextSize = contextSize
        self.gpuLayers = gpuLayers
    }

    public var baseUrl: String {
        "http://localhost:\(port)/v1"
    }

    public var healthUrl: URL? {
        URL(string: "http://localhost:\(port)/health")
    }
}

public enum LocalLlamaServerStatus: Equatable, Sendable {
    case stopped
    case starting
    case running(baseUrl: String)
    case failed(String)
}

/// 桌面端 `llama-server` 本地 C++ 小模型进程管理器（macOS 托管子进程，iOS 返回友好提示）。
///
/// 支持加载任意量化 `.gguf` 小模型（如 `Qwen3.5-0.8B`、`Qwen2.5-1.5B-Instruct`、`Gemma-3-1B`）
/// 以及可选的 `--lora` 特异化微调适配器，启动后直接暴露标准 OpenAI 兼容接口供 Agent 零费用调用。
public actor LocalLlamaServerManager {
    public static let shared = LocalLlamaServerManager()

    private let transport: any HTTPTransport
    private var status: LocalLlamaServerStatus = .stopped
    #if os(macOS)
    private var process: Process?
    #endif

    public init(transport: any HTTPTransport = URLSessionHTTPTransport.shared) {
        self.transport = transport
    }

    public func currentStatus() -> LocalLlamaServerStatus {
        status
    }

    /// 自动探测本机可用的 `llama-server` 可执行文件路径。
    public static func detectServerBinary(preferred: String = "") -> String? {
        let trimmed = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        if !trimmed.isEmpty, fm.isExecutableFile(atPath: trimmed) {
            return trimmed
        }
        let candidates = [
            "/opt/homebrew/bin/llama-server",
            "/usr/local/bin/llama-server",
            "/opt/homebrew/bin/llama",
            "/usr/local/bin/llama",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    /// 根据配置组装 `llama-server` 启动参数数组（便于单测与调试）。
    public static func buildArguments(for config: LocalLlamaServerConfig) -> [String] {
        var args: [String] = [
            "-m", config.modelPath.trimmingCharacters(in: .whitespacesAndNewlines),
            "--host", "localhost",
            "--port", "\(config.port)",
            "-c", "\(config.contextSize)",
            "-ngl", "\(config.gpuLayers)",
            "--flash-attn", "on",
        ]
        let lora = config.loraPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lora.isEmpty {
            args.append(contentsOf: ["--lora", lora])
        }
        return args
    }

    /// 针对 0.5B–3B 轻量本地模型精简后的高信噪比 Agent System Prompt。
    public static let compactAgentSystemPrompt: String = """
    你是 Open Filmly 本地观影助手。请用简洁中文直接作答，严格遵守以下规则：
    1. 仅基于用户媒体库与已提供的片单/字幕事实回答，不编造不存在的影片或剧情。
    2. 防剧透模式：若用户提供了当前播放时间，绝不透露该时间点之后的剧情。
    3. 回答保持 2–5 句，优先给出片名、年份与一句推荐理由。
    """

    /// 启动本地 `llama-server` 并等待 `/health` 就绪。
    @discardableResult
    public func start(config: LocalLlamaServerConfig) async -> LocalLlamaServerStatus {
        let modelPath = config.modelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelPath.isEmpty else {
            status = .failed("请先选择或填写本地 .gguf 模型文件路径")
            return status
        }
        #if os(macOS)
        guard FileManager.default.fileExists(atPath: modelPath) else {
            status = .failed("模型文件不存在：\(modelPath)")
            return status
        }
        guard let binary = Self.detectServerBinary(preferred: config.serverBinaryPath) else {
            status = .failed("未找到 llama-server，请先通过 brew install llama.cpp 安装或手动指定路径")
            return status
        }
        stop()
        status = .starting

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = Self.buildArguments(for: config)
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            self.process = proc
        } catch {
            status = .failed("启动 llama-server 失败：\(error.localizedDescription)")
            return status
        }

        // 轮询 /health 最长 20 秒等待模型加载完成
        if let healthUrl = config.healthUrl {
            for _ in 0..<40 {
                if !proc.isRunning {
                    status = .failed("llama-server 启动后异常退出（退出码 \(proc.terminationStatus)）")
                    self.process = nil
                    return status
                }
                var req = URLRequest(url: healthUrl)
                req.timeoutInterval = 1.5
                if let resp = try? await transport.send(req), (200..<300).contains(resp.statusCode) {
                    status = .running(baseUrl: config.baseUrl)
                    return status
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        status = .failed("等待 llama-server 就绪超时，请检查模型文件是否完整")
        stop()
        return status
        #else
        status = .failed("iOS 端不支持拉起本地子进程，请在局域网电脑启动 llama-server 后填入地址")
        return status
        #endif
    }

    public func stop() {
        #if os(macOS)
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        #endif
        status = .stopped
    }
}
