import Foundation
#if canImport(llama)
import llama
#endif

// MARK: - 内置端侧模型规格与下载管理（零外部服务、App 进程内直接推理）

/// 内置端侧 GGUF 模型规格描述。
public struct EmbeddedModelSpec: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let fileName: String
    public let estimatedBytes: Int64
    public let primaryDownloadUrl: String
    public let fallbackDownloadUrl: String

    public init(
        id: String,
        displayName: String,
        fileName: String,
        estimatedBytes: Int64,
        primaryDownloadUrl: String,
        fallbackDownloadUrl: String
    ) {
        self.id = id
        self.displayName = displayName
        self.fileName = fileName
        self.estimatedBytes = estimatedBytes
        self.primaryDownloadUrl = primaryDownloadUrl
        self.fallbackDownloadUrl = fallbackDownloadUrl
    }

    /// 默认内置小模型：Qwen3.5-0.8B Q4_K_M（约 530MB，中英文与工具调用均衡）。
    public static let qwen35_0_8b = EmbeddedModelSpec(
        id: "qwen3.5-0.8b-instruct",
        displayName: "Qwen3.5-0.8B (Q4_K_M · 约 530MB)",
        fileName: "Qwen3.5-0.8B-Q4_K_M.gguf",
        estimatedBytes: 556_000_000,
        primaryDownloadUrl: "https://hf-mirror.com/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf",
        fallbackDownloadUrl: "https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf"
    )
}

/// 模型下载进度快照。
public struct EmbeddedModelDownloadProgress: Equatable, Sendable {
    public let downloadedBytes: Int64
    public let totalBytes: Int64

    public init(downloadedBytes: Int64, totalBytes: Int64) {
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
    }

    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
    }
}

/// 端侧模型文件存储与一键下载管理器（优先国内镜像 `hf-mirror.com`，失败自动回退官方源）。
public enum EmbeddedModelManager {
    /// 应用内模型存储目录：`<Application Support>/OpenFilmlyNative/models`。
    public static func modelsDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base
            .appendingPathComponent("OpenFilmlyNative", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func modelFileURL(for spec: EmbeddedModelSpec = .qwen35_0_8b) -> URL {
        modelsDirectory().appendingPathComponent(spec.fileName, isDirectory: false)
    }

    /// 检查模型是否已完整下载（大于 10MB 视为有效 GGUF，避免空文件误判）。
    public static func isDownloaded(_ spec: EmbeddedModelSpec = .qwen35_0_8b) -> Bool {
        installedFileSize(spec) >= 10_000_000
    }

    public static func installedFileSize(_ spec: EmbeddedModelSpec = .qwen35_0_8b) -> Int64 {
        let path = modelFileURL(for: spec).path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }

    /// 删除已下载的模型文件及残留临时文件以释放设备存储空间。
    public static func delete(_ spec: EmbeddedModelSpec = .qwen35_0_8b) throws {
        let target = modelFileURL(for: spec)
        let part = target.appendingPathExtension("part")
        let fm = FileManager.default
        if fm.fileExists(atPath: part.path) {
            try fm.removeItem(at: part)
        }
        if fm.fileExists(atPath: target.path) {
            try fm.removeItem(at: target)
        }
    }

    /// 下载指定 GGUF 模型到本地沙盒（原子落盘：先写 `.part`，完成后改名为 `.gguf`）。
    public static func download(
        _ spec: EmbeddedModelSpec = .qwen35_0_8b,
        onProgress: @escaping @Sendable (EmbeddedModelDownloadProgress) -> Void
    ) async throws -> URL {
        let target = modelFileURL(for: spec)
        let part = target.appendingPathExtension("part")
        let urls = [spec.primaryDownloadUrl, spec.fallbackDownloadUrl].compactMap(URL.init(string:))
        var lastError: Error?

        for url in urls {
            do {
                try await streamDownload(from: url, toPart: part, estimatedBytes: spec.estimatedBytes, onProgress: onProgress)
                let fm = FileManager.default
                if fm.fileExists(atPath: target.path) {
                    try fm.removeItem(at: target)
                }
                try fm.moveItem(at: part, to: target)
                let finalSize = installedFileSize(spec)
                onProgress(EmbeddedModelDownloadProgress(downloadedBytes: finalSize, totalBytes: max(finalSize, 1)))
                return target
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: part)
                throw CancellationError()
            } catch {
                try? FileManager.default.removeItem(at: part)
                lastError = error
            }
        }
        throw lastError ?? LlmException(kind: .network, message: "模型下载失败，请检查网络连接后重试")
    }

    private static func streamDownload(
        from url: URL,
        toPart partUrl: URL,
        estimatedBytes: Int64,
        onProgress: @escaping @Sendable (EmbeddedModelDownloadProgress) -> Void
    ) async throws {
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw LlmException(kind: .network, message: "模型下载源返回 HTTP \(code)")
        }

        let expected = http.expectedContentLength > 0 ? http.expectedContentLength : estimatedBytes
        let fm = FileManager.default
        if fm.fileExists(atPath: partUrl.path) {
            try fm.removeItem(at: partUrl)
        }
        fm.createFile(atPath: partUrl.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partUrl)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(256 * 1024)
        var downloaded: Int64 = 0
        var lastReport: Int64 = 0

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 256 * 1024 {
                try handle.write(contentsOf: buffer)
                downloaded += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if downloaded - lastReport >= 512 * 1024 {
                    lastReport = downloaded
                    onProgress(EmbeddedModelDownloadProgress(downloadedBytes: downloaded, totalBytes: max(expected, downloaded)))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            downloaded += Int64(buffer.count)
        }
        onProgress(EmbeddedModelDownloadProgress(downloadedBytes: downloaded, totalBytes: max(expected, downloaded)))
    }
}

// MARK: - 进程内 llama.cpp 推理引擎（iOS / macOS Metal 加速）

/// 进程内 `llama.cpp` 运行时单例：按需加载 GGUF 到本机内存与 Metal GPU，零外部进程、完全离线运行。
public actor EmbeddedLlamaRuntime {
    public static let shared = EmbeddedLlamaRuntime()

    /// 当前构建是否已链接原生 `llama.xcframework`。
    public nonisolated static var isNativeEngineAvailable: Bool {
        #if canImport(llama)
        return true
        #else
        return false
        #endif
    }

    #if canImport(llama)
    private var loadedPath: String?
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var backendInitialized = false
    #endif

    private init() {}

    /// 卸载当前已加载的模型并释放内存 / GPU 显存。
    public func unload() {
        #if canImport(llama)
        if let context {
            llama_free(context)
            self.context = nil
        }
        if let model {
            llama_model_free(model)
            self.model = nil
        }
        loadedPath = nil
        #endif
    }

    /// 执行一次进程内推理，支持逐 Token 流式回调。
    public func generate(
        modelPath: String,
        prompt: String,
        maxTokens: Int,
        temperature: Double,
        onDelta: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        #if canImport(llama)
        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw LlmException(kind: .notConfigured, message: "未找到内置模型文件，请先在 AI 设置中一键下载模型。")
        }

        try ensureLoaded(modelPath: modelPath)
        guard let model, let context, let vocab = llama_model_get_vocab(model) else {
            throw LlmException(kind: .unknown, message: "内置模型上下文初始化失败")
        }

        // 清空上轮 KV Cache，保证每次请求独立且无残留
        if let memory = llama_get_memory(context) {
            llama_memory_clear(memory, true)
        }

        // 1. Prompt 分词
        let utf8Count = prompt.utf8.count
        let maxPromptTokens = max(64, utf8Count + 32)
        var promptTokens = [llama_token](repeating: 0, count: maxPromptTokens)
        let nPromptTokens = prompt.withCString { cStr in
            llama_tokenize(vocab, cStr, Int32(utf8Count), &promptTokens, Int32(maxPromptTokens), true, true)
        }
        guard nPromptTokens > 0 else {
            throw LlmException(kind: .unknown, message: "内置模型分词失败")
        }
        let tokens = Array(promptTokens.prefix(Int(nPromptTokens)))

        // 2. 构造 Prompt Batch 并解码
        let nCtx = Int(llama_n_ctx(context))
        let safeMaxGen = max(16, min(maxTokens, max(64, nCtx - tokens.count - 8)))
        var batch = llama_batch_init(Int32(max(tokens.count, 512)), 0, 1)
        defer { llama_batch_free(batch) }

        batch.n_tokens = Int32(tokens.count)
        for i in 0..<tokens.count {
            batch.token[i] = tokens[i]
            batch.pos[i] = Int32(i)
            batch.n_seq_id[i] = 1
            if let seqIds = batch.seq_id[i] {
                seqIds[0] = 0
            }
            batch.logits[i] = (i == tokens.count - 1) ? 1 : 0
        }

        if llama_decode(context, batch) != 0 {
            throw LlmException(kind: .unknown, message: "内置模型 Prompt 解码失败")
        }

        // 3. 初始化采样链（top-k + top-p + temperature + dist）
        var sparams = llama_sampler_chain_default_params()
        sparams.no_perf = true
        guard let sampler = llama_sampler_chain_init(sparams) else {
            throw LlmException(kind: .unknown, message: "内置模型采样器初始化失败")
        }
        defer { llama_sampler_free(sampler) }

        llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9, 1))
        let clampedTemp = Float(max(0.05, min(1.5, temperature)))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(clampedTemp))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max)))

        // 4. 自回归逐 Token 生成
        var output = ""
        var utf8Pending: [CChar] = []
        var curPos = Int32(tokens.count)
        let stopMarkers = ["<|im_end|>", "<|endoftext|>"]

        for _ in 0..<safeMaxGen {
            if Task.isCancelled { break }
            let nextToken = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, nextToken) { break }

            let pieceBytes = tokenToBytes(vocab: vocab, token: nextToken)
            utf8Pending.append(contentsOf: pieceBytes)
            if let decoded = decodeValidUtf8(&utf8Pending), !decoded.isEmpty {
                output += decoded
                if stopMarkers.contains(where: { output.hasSuffix($0) }) {
                    for marker in stopMarkers where output.hasSuffix(marker) {
                        output.removeLast(marker.count)
                    }
                    break
                }
                onDelta?(decoded)
            }

            batch.n_tokens = 1
            batch.token[0] = nextToken
            batch.pos[0] = curPos
            batch.n_seq_id[0] = 1
            if let seqIds = batch.seq_id[0] {
                seqIds[0] = 0
            }
            batch.logits[0] = 1
            curPos += 1

            if llama_decode(context, batch) != 0 {
                break
            }
        }

        return output.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        throw LlmException(
            kind: .notConfigured,
            message: "当前编译产物未链接 llama.xcframework，请使用 Xcode 编译完整 App 以启用端侧离线推理。"
        )
        #endif
    }

    #if canImport(llama)
    private func ensureLoaded(modelPath: String) throws {
        if loadedPath == modelPath, model != nil, context != nil {
            return
        }
        unload()
        if !backendInitialized {
            llama_backend_init()
            backendInitialized = true
        }

        var modelParams = llama_model_default_params()
        #if targetEnvironment(simulator)
        modelParams.n_gpu_layers = 0
        #else
        modelParams.n_gpu_layers = 99
        #endif

        guard let loadedModel = llama_model_load_from_file(modelPath, modelParams) else {
            throw LlmException(kind: .unknown, message: "无法加载端侧模型文件，可能文件已损坏，请重新下载。")
        }

        let threads = max(1, min(6, ProcessInfo.processInfo.processorCount - 2))
        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = 4096
        ctxParams.n_threads = Int32(threads)
        ctxParams.n_threads_batch = Int32(threads)

        guard let loadedCtx = llama_init_from_model(loadedModel, ctxParams) else {
            llama_model_free(loadedModel)
            throw LlmException(kind: .unknown, message: "设备内存不足，无法创建模型推理上下文。")
        }

        self.model = loadedModel
        self.context = loadedCtx
        self.loadedPath = modelPath
    }

    private func tokenToBytes(vocab: OpaquePointer, token: llama_token) -> [CChar] {
        var buf = [CChar](repeating: 0, count: 16)
        let n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        if n < 0 {
            let needed = Int(-n)
            var bigger = [CChar](repeating: 0, count: needed)
            let n2 = llama_token_to_piece(vocab, token, &bigger, Int32(bigger.count), 0, false)
            return n2 > 0 ? Array(bigger.prefix(Int(n2))) : []
        }
        return n > 0 ? Array(buf.prefix(Int(n))) : []
    }

    private func decodeValidUtf8(_ pending: inout [CChar]) -> String? {
        guard !pending.isEmpty else { return nil }
        let bytes = pending.map { UInt8(bitPattern: $0) }
        if let str = String(bytes: bytes, encoding: .utf8) {
            pending.removeAll(keepingCapacity: true)
            return str
        }
        // 多字节 UTF-8（如中文）可能跨两个 Token，等待下一个 Token 拼齐
        if pending.count >= 4 {
            let lossy = String(decoding: bytes, as: UTF8.self)
            pending.removeAll(keepingCapacity: true)
            return lossy
        }
        return nil
    }
    #endif
}

// MARK: - 端侧 LlmClient 适配器（直接接入 Filmly Agent / 伴看 / 刮削）

/// 进程内端侧 AI 客户端：直接调用本机 `EmbeddedLlamaRuntime`，无需外部 `llama-server` 或网络。
public final class EmbeddedLlamaLlmClient: LlmClient, Sendable {
    public let providerId: String
    public let modelName: String
    public let customModelPath: String?

    public init(
        providerId: String = LlmProviderPresets.llamacpp.id,
        modelName: String = EmbeddedModelSpec.qwen35_0_8b.id,
        customModelPath: String? = nil
    ) {
        self.providerId = providerId
        self.modelName = modelName
        self.customModelPath = customModelPath
    }

    public func resolvedModelPath() -> String {
        if let custom = customModelPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return EmbeddedModelManager.modelFileURL(for: .qwen35_0_8b).path
    }

    public func complete(_ request: LlmRequest) async throws -> LlmResponse {
        let path = resolvedModelPath()
        guard FileManager.default.fileExists(atPath: path) else {
            throw LlmException(kind: .notConfigured, message: "内置端侧模型尚未下载，请先在「AI 服务 → 本地 llama.cpp」点击一键下载。")
        }
        let prompt = Self.formatChatML(messages: request.messages, jsonMode: request.jsonMode)
        let text = try await EmbeddedLlamaRuntime.shared.generate(
            modelPath: path,
            prompt: prompt,
            maxTokens: min(request.maxOutputTokens, 1024),
            temperature: request.temperature
        )
        return LlmResponse(text: text, toolCalls: [], model: modelName, finishReason: "stop")
    }

    public func streamComplete(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamDelta, Error> {
        let path = resolvedModelPath()
        guard FileManager.default.fileExists(atPath: path) else {
            throw LlmException(kind: .notConfigured, message: "内置端侧模型尚未下载，请先在「AI 服务 → 本地 llama.cpp」点击一键下载。")
        }
        let prompt = Self.formatChatML(messages: request.messages, jsonMode: request.jsonMode)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    _ = try await EmbeddedLlamaRuntime.shared.generate(
                        modelPath: path,
                        prompt: prompt,
                        maxTokens: min(request.maxOutputTokens, 1024),
                        temperature: request.temperature,
                        onDelta: { piece in
                            continuation.yield(LlmStreamDelta(textDelta: piece, finished: false))
                        }
                    )
                    continuation.yield(LlmStreamDelta(textDelta: "", finished: true))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func streamEvents(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let path = resolvedModelPath()
        guard FileManager.default.fileExists(atPath: path) else {
            throw LlmException(kind: .notConfigured, message: "内置端侧模型尚未下载，请先在「AI 服务 → 本地 llama.cpp」点击一键下载。")
        }
        let prompt = Self.formatChatML(messages: request.messages, jsonMode: request.jsonMode)
        let model = modelName
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let full = try await EmbeddedLlamaRuntime.shared.generate(
                        modelPath: path,
                        prompt: prompt,
                        maxTokens: min(request.maxOutputTokens, 1024),
                        temperature: request.temperature,
                        onDelta: { piece in
                            continuation.yield(.textDelta(piece))
                        }
                    )
                    continuation.yield(.done(LlmResponse(text: full, toolCalls: [], model: model, finishReason: "stop")))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func testConnection() async throws -> LlmResponse {
        try await complete(
            LlmRequest(
                messages: [LlmMessage(role: .user, text: "用两个字回复：正常")],
                temperature: 0.1,
                maxOutputTokens: 16
            )
        )
    }

    public static let compactSystemPrompt =
        "你是 Open Filmly 内置端侧私人影库助手。回答简洁准确、使用简体中文，优先依据本地媒体库信息作答。"

    /// 将多轮对话格式化为 Qwen ChatML 提示词（自动注入精简系统指令，适配 0.8B 端侧小模型）。
    public static func formatChatML(messages: [LlmMessage], jsonMode: Bool = false) -> String {
        var out = ""
        let hasSystem = messages.contains { $0.role == .system }
        if !hasSystem {
            let sys = jsonMode
                ? "你是 Open Filmly 内置端侧影库助手。只输出合法 JSON，不要输出多余解释。"
                : Self.compactSystemPrompt
            out += "<|im_start|>system\n\(sys)<|im_end|>\n"
        }
        for msg in messages {
            let roleTag: String
            switch msg.role {
            case .system: roleTag = "system"
            case .user: roleTag = "user"
            case .assistant: roleTag = "assistant"
            case .tool: roleTag = "user"
            }
            var body = msg.text
            if msg.role == .tool, let toolName = msg.toolName {
                body = "[工具 \(toolName) 返回]\n\(msg.text)"
            }
            out += "<|im_start|>\(roleTag)\n\(body)<|im_end|>\n"
        }
        out += "<|im_start|>assistant\n"
        return out
    }
}
