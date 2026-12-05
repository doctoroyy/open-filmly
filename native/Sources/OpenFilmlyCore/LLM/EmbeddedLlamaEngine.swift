import Foundation
#if canImport(llama)
import llama
#endif

// MARK: - 内置端侧模型规格与高速下载管理（URLSessionDownloadTask 原生满速流式落盘）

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

/// 模型下载进度快照（含实时下载速度）。
public struct EmbeddedModelDownloadProgress: Equatable, Sendable {
    public let downloadedBytes: Int64
    public let totalBytes: Int64
    public let bytesPerSecond: Double

    public init(downloadedBytes: Int64, totalBytes: Int64, bytesPerSecond: Double = 0) {
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
    }

    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
    }
}

/// 端侧模型文件存储与一键高速下载管理器。
///
/// 采用 `URLSessionDownloadTask` 原生 C 级流式直写磁盘，跑满 Wi-Fi 带宽且几乎零 CPU 占用；
/// 优先国内镜像 `hf-mirror.com`，失败自动回退 Hugging Face 官方源。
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

    /// 使用原生 `URLSessionDownloadTask` 高速下载指定 GGUF 模型并原子落盘。
    public static func download(
        _ spec: EmbeddedModelSpec = .qwen35_0_8b,
        onProgress: @escaping @Sendable (EmbeddedModelDownloadProgress) -> Void
    ) async throws -> URL {
        let target = modelFileURL(for: spec)
        let urls = [spec.primaryDownloadUrl, spec.fallbackDownloadUrl].compactMap(URL.init(string:))
        var lastError: Error?

        for url in urls {
            do {
                try await nativeDownloadFile(
                    from: url,
                    to: target,
                    estimatedBytes: spec.estimatedBytes,
                    onProgress: onProgress
                )
                let finalSize = installedFileSize(spec)
                onProgress(EmbeddedModelDownloadProgress(downloadedBytes: finalSize, totalBytes: max(finalSize, 1)))
                return target
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError ?? LlmException(kind: .network, message: "模型下载失败，请检查网络连接后重试")
    }

    private static func nativeDownloadFile(
        from url: URL,
        to destination: URL,
        estimatedBytes: Int64,
        onProgress: @escaping @Sendable (EmbeddedModelDownloadProgress) -> Void
    ) async throws {
        let delegate = NativeFileDownloadDelegate(
            destination: destination,
            estimatedBytes: estimatedBytes,
            onProgress: onProgress
        )
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        config.waitsForConnectivity = true
        config.httpAdditionalHeaders = ["User-Agent": "OpenFilmly/2.0"]

        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.downloadTask(with: url)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.attach(continuation: continuation, session: session)
                task.resume()
            }
        } onCancel: {
            task.cancel()
            session.invalidateAndCancel()
        }
    }
}

/// 原生 `URLSessionDownloadDelegate` 桥接：零逐字节拷贝，直接落盘并实时上报进度与网速。
private final class NativeFileDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let estimatedBytes: Int64
    private let onProgress: @Sendable (EmbeddedModelDownloadProgress) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var startedAt = Date()
    private var lastReportAt = Date.distantPast

    init(
        destination: URL,
        estimatedBytes: Int64,
        onProgress: @escaping @Sendable (EmbeddedModelDownloadProgress) -> Void
    ) {
        self.destination = destination
        self.estimatedBytes = estimatedBytes
        self.onProgress = onProgress
    }

    func attach(continuation: CheckedContinuation<Void, Error>, session: URLSession) {
        lock.lock()
        self.continuation = continuation
        self.session = session
        self.startedAt = Date()
        lock.unlock()
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        let cont = continuation
        let sess = session
        continuation = nil
        session = nil
        lock.unlock()
        sess?.finishTasksAndInvalidate()
        guard let cont else { return }
        switch result {
        case .success: cont.resume()
        case .failure(let error): cont.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        let shouldReport = now.timeIntervalSince(lastReportAt) >= 0.2
        if shouldReport { lastReportAt = now }
        let elapsed = max(0.2, now.timeIntervalSince(startedAt))
        lock.unlock()
        guard shouldReport else { return }

        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : max(estimatedBytes, totalBytesWritten)
        let speed = Double(totalBytesWritten) / elapsed
        onProgress(EmbeddedModelDownloadProgress(downloadedBytes: totalBytesWritten, totalBytes: total, bytesPerSecond: speed))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(LlmException(kind: .network, message: "模型下载源返回 HTTP \(http.statusCode)")))
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            finish(.success(()))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            finish(.failure(CancellationError()))
        } else {
            finish(.failure(LlmException(kind: .network, message: "模型下载中断：\(error.localizedDescription)")))
        }
    }
}

// MARK: - 进程内 llama.cpp 高性能推理引擎（Metal 全层卸载 + Flash Attention + Q8_0 KV 量化 + mmap）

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
        let nCtx = Int(llama_n_ctx(context))
        // 超长 Prompt 自动截断尾部保留空间，防止移动端上下文溢出
        let maxAllowedPrompt = max(64, nCtx - 64)
        let tokens = Array(promptTokens.prefix(min(Int(nPromptTokens), maxAllowedPrompt)))

        // 2. 构造 Prompt Batch 并解码（n_batch=512 一次送入 GPU，极大缩短首字延迟 TTFT）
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
            message: "当前编译产物未链接 llama.xcframework，请先拉取 Vendor/Llama/llama.xcframework 并用 Xcode 编译。"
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
        // Metal 全层卸载到 Apple Silicon GPU（iPhone / iPad / Mac 通用）
        modelParams.n_gpu_layers = 99
        #endif

        guard let loadedModel = llama_model_load_from_file(modelPath, modelParams) else {
            throw LlmException(kind: .unknown, message: "无法加载端侧模型文件，可能文件已损坏，请重新下载。")
        }

        let threads = max(2, min(6, ProcessInfo.processInfo.processorCount - 2))
        var ctxParams = llama_context_default_params()
        // 移动端使用 2048 上下文 + Q8_0 KV 量化 + Flash Attention：显存占用减半且吐字提速 2x+
        #if os(iOS)
        ctxParams.n_ctx = 2048
        #else
        ctxParams.n_ctx = 4096
        #endif
        ctxParams.n_batch = 512
        ctxParams.n_ubatch = 512
        ctxParams.n_threads = Int32(threads)
        ctxParams.n_threads_batch = Int32(threads)
        ctxParams.offload_kqv = true
        ctxParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        ctxParams.type_k = GGML_TYPE_Q8_0
        ctxParams.type_v = GGML_TYPE_Q8_0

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
