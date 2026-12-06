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

// MARK: - 进程内 llama.cpp 高性能推理引擎（Metal 全层卸载 + Flash Attention + Q8_0 KV 量化 + 后台预热）

/// 进程内 `llama.cpp` 运行时单例：支持 App 启动与下载完成后后台静默预热，大幅消除首次提问冷启动延迟。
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

    /// 后台静默预热默认端侧模型与 Metal 管线，使首次「测试连接」和首次对话秒回。
    public func preloadIfReady(spec: EmbeddedModelSpec = .qwen35_0_8b) {
        #if canImport(llama)
        guard EmbeddedModelManager.isDownloaded(spec) else { return }
        let path = EmbeddedModelManager.modelFileURL(for: spec).path
        try? ensureLoaded(modelPath: path)
        #endif
    }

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

    /// 执行一次进程内推理，支持逐 Token 流式回调（自动保障 4 字节 Emoji / 多字节中文 UTF-8 完整不乱码）。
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

        if let memory = llama_get_memory(context) {
            llama_memory_clear(memory, true)
        }

        // 1. Prompt 分词（正确处理返回负值时的二次扩容，防止长提示词分词失败）
        let utf8Count = prompt.utf8.count
        var cap = max(128, utf8Count + 32)
        var promptTokens = [llama_token](repeating: 0, count: cap)
        var nPromptTokens = prompt.withCString { cStr in
            llama_tokenize(vocab, cStr, Int32(utf8Count), &promptTokens, Int32(cap), true, true)
        }
        if nPromptTokens < 0 {
            cap = Int(-nPromptTokens) + 16
            promptTokens = [llama_token](repeating: 0, count: cap)
            nPromptTokens = prompt.withCString { cStr in
                llama_tokenize(vocab, cStr, Int32(utf8Count), &promptTokens, Int32(cap), true, true)
            }
        }
        guard nPromptTokens > 0 else {
            throw LlmException(kind: .unknown, message: "内置模型分词失败")
        }
        let nCtx = Int(llama_n_ctx(context))
        let maxAllowedPrompt = max(64, nCtx - 128)
        let tokens = Array(promptTokens.prefix(min(Int(nPromptTokens), maxAllowedPrompt)))

        // 2. 分块预填充 Prompt（严格 <= n_batch=512，彻底杜绝超长工具 Prompt 触发 GGML_ASSERT 闪退）
        let batchLimit = max(1, Int(llama_n_batch(context)))
        let safeMaxGen = max(8, min(maxTokens, max(64, nCtx - tokens.count - 8)))
        var batch = llama_batch_init(Int32(batchLimit), 0, 1)
        defer { llama_batch_free(batch) }

        var offset = 0
        while offset < tokens.count {
            if Task.isCancelled { break }
            let chunkCount = min(batchLimit, tokens.count - offset)
            batch.n_tokens = Int32(chunkCount)
            for i in 0..<chunkCount {
                let globalPos = offset + i
                batch.token[i] = tokens[globalPos]
                batch.pos[i] = Int32(globalPos)
                batch.n_seq_id[i] = 1
                if let seqIds = batch.seq_id[i] {
                    seqIds[0] = 0
                }
                batch.logits[i] = (globalPos == tokens.count - 1) ? 1 : 0
            }
            if llama_decode(context, batch) != 0 {
                throw LlmException(kind: .unknown, message: "内置模型 Prompt 解码失败")
            }
            offset += chunkCount
        }

        // 3. 初始化采样链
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
        var utf8Pending: [UInt8] = []
        var curPos = Int32(tokens.count)
        let stopMarkers = ["<|im_end|>", "<|endoftext|>"]

        for _ in 0..<safeMaxGen {
            if Task.isCancelled { break }
            let nextToken = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, nextToken) { break }

            let pieceBytes = tokenToBytes(vocab: vocab, token: nextToken)
            utf8Pending.append(contentsOf: pieceBytes)
            if let decoded = Self.drainValidUtf8Prefix(&utf8Pending), !decoded.isEmpty {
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

        if !utf8Pending.isEmpty {
            let tail = String(decoding: utf8Pending, as: UTF8.self)
            output += tail
            onDelta?(tail)
        }

        return output.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        throw LlmException(
            kind: .notConfigured,
            message: "当前编译产物未链接 llama.xcframework，请先拉取 Vendor/Llama/llama.xcframework 并用 Xcode 编译。"
        )
        #endif
    }

    /// 严格按 UTF-8 字节边界提取所有完整字符，仅保留尾部 1~3 字节未拼齐的多字节前缀（彻底杜绝 4 字节 Emoji 变 ``）。
    public nonisolated static func drainValidUtf8Prefix(_ pending: inout [UInt8]) -> String? {
        guard !pending.isEmpty else { return nil }
        var validEnd = 0
        var i = 0
        let count = pending.count
        while i < count {
            let b0 = pending[i]
            let seqLen: Int
            if b0 & 0x80 == 0 {
                seqLen = 1
            } else if b0 & 0xE0 == 0xC0 {
                seqLen = 2
            } else if b0 & 0xF0 == 0xE0 {
                seqLen = 3
            } else if b0 & 0xF8 == 0xF0 {
                seqLen = 4
            } else {
                // 非法续字节：跳过防止死锁
                i += 1
                validEnd = i
                continue
            }
            if i + seqLen > count {
                // 尾部尚未凑齐完整字符，留待下一个 Token
                break
            }
            i += seqLen
            validEnd = i
        }
        guard validEnd > 0 else { return nil }
        let slice = Array(pending[0..<validEnd])
        pending.removeFirst(validEnd)
        return String(decoding: slice, as: UTF8.self)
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

        let threads = max(2, min(6, ProcessInfo.processInfo.processorCount - 2))
        var ctxParams = llama_context_default_params()
        #if os(iOS)
        // 3072 上下文配合 Q8_0 KV 量化仅增约 18MB 内存，足以容纳完整工具定义 + 检索结果 + 回复
        ctxParams.n_ctx = 3072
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

    private func tokenToBytes(vocab: OpaquePointer, token: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 16)
        let n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        if n < 0 {
            let needed = Int(-n)
            var bigger = [CChar](repeating: 0, count: needed)
            let n2 = llama_token_to_piece(vocab, token, &bigger, Int32(bigger.count), 0, false)
            return n2 > 0 ? bigger.prefix(Int(n2)).map { UInt8(bitPattern: $0) } : []
        }
        return n > 0 ? buf.prefix(Int(n)).map { UInt8(bitPattern: $0) } : []
    }
    #endif
}

// MARK: - 端侧 LlmClient 适配器（支持 Qwen3.5 原生工具调用 + 隐藏 <think> + 流式输出）

/// 进程内端侧 AI 客户端：支持 Qwen3.5 `<tools>` / `<tool_call>` 协议，让 Filmly Agent 真实查询本地片库。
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
        // 首轮优先走零延迟本地意图路由，避免 0.8B 小模型复读 <tools> 或编造工具名
        if let routed = Self.routeLocalToolCall(messages: request.messages, tools: request.tools) {
            return LlmResponse(text: "", toolCalls: [routed], model: modelName, finishReason: "tool_calls")
        }
        let path = resolvedModelPath()
        guard FileManager.default.fileExists(atPath: path) else {
            throw LlmException(kind: .notConfigured, message: "内置端侧模型尚未下载，请先在「AI 服务 → 本地 llama.cpp」点击一键下载。")
        }
        let prompt = Self.formatChatML(messages: request.messages, tools: [], jsonMode: request.jsonMode)
        let raw = try await EmbeddedLlamaRuntime.shared.generate(
            modelPath: path,
            prompt: prompt,
            maxTokens: min(request.maxOutputTokens, 1024),
            temperature: request.temperature
        )
        let parsed = Self.parseQwenOutput(raw)
        return LlmResponse(
            text: parsed.visibleText,
            toolCalls: parsed.toolCalls,
            model: modelName,
            finishReason: parsed.toolCalls.isEmpty ? "stop" : "tool_calls"
        )
    }

    public func streamComplete(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamDelta, Error> {
        let path = resolvedModelPath()
        guard FileManager.default.fileExists(atPath: path) else {
            throw LlmException(kind: .notConfigured, message: "内置端侧模型尚未下载，请先在「AI 服务 → 本地 llama.cpp」点击一键下载。")
        }
        let prompt = Self.formatChatML(messages: request.messages, tools: [], jsonMode: request.jsonMode)
        return AsyncThrowingStream { continuation in
            let task = Task {
                let filter = QwenStreamTagFilter()
                do {
                    _ = try await EmbeddedLlamaRuntime.shared.generate(
                        modelPath: path,
                        prompt: prompt,
                        maxTokens: min(request.maxOutputTokens, 1024),
                        temperature: request.temperature,
                        onDelta: { piece in
                            let visible = filter.push(piece)
                            if !visible.isEmpty {
                                continuation.yield(LlmStreamDelta(textDelta: visible, finished: false))
                            }
                        }
                    )
                    let tail = filter.flush()
                    if !tail.isEmpty {
                        continuation.yield(LlmStreamDelta(textDelta: tail, finished: false))
                    }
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
        let model = modelName
        // 首轮优先走零延迟本地意图路由：0ms 精准触发真实片库工具，次轮再由 Qwen 基于真实结果生成中文回答
        if let routed = Self.routeLocalToolCall(messages: request.messages, tools: request.tools) {
            return AsyncThrowingStream { continuation in
                continuation.yield(.toolCall(routed))
                continuation.yield(
                    .done(LlmResponse(text: "", toolCalls: [routed], model: model, finishReason: "tool_calls"))
                )
                continuation.finish()
            }
        }
        let path = resolvedModelPath()
        guard FileManager.default.fileExists(atPath: path) else {
            throw LlmException(kind: .notConfigured, message: "内置端侧模型尚未下载，请先在「AI 服务 → 本地 llama.cpp」点击一键下载。")
        }
        let prompt = Self.formatChatML(messages: request.messages, tools: [], jsonMode: request.jsonMode)
        return AsyncThrowingStream { continuation in
            let task = Task {
                let filter = QwenStreamTagFilter()
                do {
                    let raw = try await EmbeddedLlamaRuntime.shared.generate(
                        modelPath: path,
                        prompt: prompt,
                        maxTokens: min(request.maxOutputTokens, 1024),
                        temperature: request.temperature,
                        onDelta: { piece in
                            let visible = filter.push(piece)
                            if !visible.isEmpty {
                                continuation.yield(.textDelta(visible))
                            }
                        }
                    )
                    let tail = filter.flush()
                    if !tail.isEmpty {
                        continuation.yield(.textDelta(tail))
                    }
                    let parsed = Self.parseQwenOutput(raw)
                    for call in parsed.toolCalls {
                        continuation.yield(.toolCall(call))
                    }
                    continuation.yield(
                        .done(
                            LlmResponse(
                                text: parsed.visibleText,
                                toolCalls: parsed.toolCalls,
                                model: model,
                                finishReason: parsed.toolCalls.isEmpty ? "stop" : "tool_calls"
                            )
                        )
                    )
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
                messages: [LlmMessage(role: .user, text: "hi")],
                temperature: 0.1,
                maxOutputTokens: 4
            )
        )
    }

    public static let compactSystemPrompt =
        "你是 Open Filmly 内置端侧私人影库助手。请用自然简洁的简体中文回答；当对话里已提供本地片库查询结果时，严格只基于这些真实影片作答，绝不编造不存在的影片或导演。"

    /// 零延迟本地意图路由：针对 0.8B 端侧小模型在首轮直接命中精准的片库只读/规划工具，
    /// 避免向小模型塞入冗长 `<tools>` JSON 导致复读标签、编造工具名或预填充过慢。
    public static func routeLocalToolCall(
        messages: [LlmMessage],
        tools: [LlmToolDeclaration]
    ) -> LlmToolCall? {
        guard !tools.isEmpty else { return nil }
        // 只在最新一条用户消息之后尚未执行过工具时触发路由，防止死循环
        guard let lastUserIdx = messages.lastIndex(where: { $0.role == .user }) else { return nil }
        let hasToolAfterLastUser = messages[(lastUserIdx + 1)...].contains { $0.role == .tool }
        guard !hasToolAfterLastUser else { return nil }

        let available = Set(tools.map(\.name))
        let text = messages[lastUserIdx].text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()

        func makeCall(_ name: String, _ args: [String: Any]) -> LlmToolCall? {
            guard available.contains(name) else { return nil }
            let data = (try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])) ?? Data("{}".utf8)
            let json = String(data: data, encoding: .utf8) ?? "{}"
            return LlmToolCall(id: "local_\(UUID().uuidString.prefix(8))", name: name, argumentsJson: json)
        }

        // 1. 显式斜杠指令与高频意图精准映射
        if lower.hasPrefix("/audit") || text.contains("体检") || text.contains("统计") || text.contains("多少部") || text.contains("健康") {
            return makeCall("library_overview", ["scope": "all"])
        }
        if text.contains("数据源") || text.contains("片源") || text.contains("文件源") || text.contains("网盘") || text.contains("openlist") {
            return makeCall("list_sources", [:])
        }
        if (text.contains("取消收藏") || text.contains("移出收藏") || text.contains("收藏"))
            && !text.contains("我的收藏") && !text.contains("有哪些收藏") {
            let wantFav = !(text.contains("取消收藏") || text.contains("移出收藏"))
            let cleanTitle = Self.cleanExtractedQuery(
                text,
                prefixes: ["帮我", "请", "把", "将", "取消收藏", "移出收藏", "加入收藏", "收藏", "一下", "吧"]
            )
            var args: [String: Any] = ["favorite": wantFav]
            if !cleanTitle.isEmpty { args["query"] = cleanTitle }
            return makeCall("toggle_favorite", args)
        }
        if lower.hasPrefix("播放") || lower.hasPrefix("帮我播") || lower.hasPrefix("打开") || lower.hasPrefix("接着看") || lower.hasPrefix("继续看") || lower.hasPrefix("继续播放") {
            let cleanTitle = Self.cleanExtractedQuery(
                text,
                prefixes: ["帮我", "请", "继续播放", "从头播放", "接着看", "继续看", "播放", "打开", "一下", "吧"]
            )
            var args: [String: Any] = [:]
            if !cleanTitle.isEmpty { args["query"] = cleanTitle }
            if text.contains("从头") { args["fromStart"] = true }
            return makeCall("play_media", args)
        }
        if lower.hasPrefix("/history") || text.contains("最近看") || text.contains("观看历史") || text.contains("看过什么") {
            return makeCall("get_watch_memory", [:])
        }
        if text.contains("创建合集") || text.contains("建一个合集") || text.contains("建个合集") || text.contains("新建片单") || lower.hasPrefix("/collect") ||
            ((text.contains("创建") || text.contains("建一个") || text.contains("建个") || text.contains("新建") || text.contains("生成")) && (text.contains("合集") || text.contains("片单"))) {
            let clean = Self.cleanExtractedQuery(
                text,
                prefixes: ["帮我", "请", "创建合集", "建一个合集", "建个合集", "新建片单", "新建合集", "生成合集", "创建", "建一个", "建个", "新建", "生成", "/collect", "合集", "片单", "把", "按", "一下"]
            )
            let name = clean.isEmpty ? "精选智能合集" : (clean.contains("合集") || clean.contains("片单") ? clean : "\(clean)合集")
            return makeCall("propose_smart_collection", ["collectionName": name, "query": clean.isEmpty ? text : clean])
        }
        if text.contains("合集") || text.contains("片单") {
            return makeCall("list_collections", [:])
        }
        if text.contains("修复元数据") || text.contains("重新刮削") || text.contains("缺海报") || lower.hasPrefix("/fix") {
            return makeCall("propose_fix_metadata", ["query": text])
        }
        if text.contains("规范化") || text.contains("重命名") || text.contains("补字幕") || text.contains("维护") {
            let action = text.contains("字幕") ? "subtitles" : "naming"
            return makeCall("propose_library_maintenance", ["action": action, "query": text])
        }
        if text.contains("台词") || text.contains("对白") || text.contains("哪一集") {
            return makeCall("search_dialogue", ["query": text, "limit": 6])
        }
        // 2. 推荐片单
        if text.contains("推荐") || text.contains("看什么") || text.contains("片荒") || lower.hasPrefix("/recommend") {
            return makeCall("recommend_media", ["preference": text, "limit": 5])
        }
        // 3. 按关键词/类型/评分/未看检索片库
        let searchKeywords = ["找", "搜", "查", "有没有", "未看", "高分", "科幻", "悬疑", "动作", "喜剧", "动画", "纪录片", "电影", "剧集", "美剧", "日剧", "韩剧", "国产", "收藏"]
        if lower.hasPrefix("/find") || searchKeywords.contains(where: { text.contains($0) }) {
            var args: [String: Any] = ["limit": 8]
            let knownGenres = ["科幻", "悬疑", "动作", "喜剧", "动画", "纪录片", "剧情", "爱情", "惊悚", "犯罪", "奇幻", "冒险", "战争", "恐怖"]
            if let g = knownGenres.first(where: { text.contains($0) }) {
                args["genre"] = g
            }
            if text.contains("未看") || text.contains("没看") {
                args["unwatchedOnly"] = true
            }
            if text.contains("收藏") {
                args["favoritesOnly"] = true
            }
            if text.contains("电影") && !text.contains("剧") {
                args["mediaType"] = "movie"
            } else if text.contains("剧集") || text.contains("电视剧") || text.contains("美剧") || text.contains("日剧") || text.contains("韩剧") {
                args["mediaType"] = "tv"
            }
            if text.contains("高分") {
                args["minRating"] = 7.5
                args["sortBy"] = "rating"
            }
            if args["genre"] == nil && args["favoritesOnly"] == nil {
                let clean = Self.cleanExtractedQuery(text, prefixes: ["/find", "帮我", "找一下", "找", "搜一下", "搜索", "查一下", "有没有", "电影", "剧集", "一下"])
                args["query"] = clean.isEmpty ? text : clean
            }
            return makeCall("search_library", args)
        }
        return nil
    }

    private static func cleanExtractedQuery(_ text: String, prefixes: [String]) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for token in prefixes {
            result = result.replacingOccurrences(of: token, with: "", options: [.caseInsensitive])
        }
        for quote in ["「", "」", "《", "》", "\"", "“", "”"] {
            result = result.replacingOccurrences(of: quote, with: "")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 将多轮对话格式化为精简 Qwen3.5 ChatML（不注入易被 0.8B 复读的 `<tools>` XML，直接把真实工具结果喂给模型整理回答）。
    public static func formatChatML(
        messages: [LlmMessage],
        tools: [LlmToolDeclaration] = [],
        jsonMode: Bool = false
    ) -> String {
        var out = ""
        let baseSystem = jsonMode
            ? "你是 Open Filmly 内置端侧影库助手。只输出合法 JSON，不要输出多余解释。"
            : Self.compactSystemPrompt
        out += "<|im_start|>system\n\(baseSystem)<|im_end|>\n"

        // 端侧小模型仅保留最近 6 条消息，确保推理飞快且不超上下文
        let recent = messages.filter { $0.role != .system }.suffix(6)
        for msg in recent {
            switch msg.role {
            case .system:
                break
            case .user:
                out += "<|im_start|>user\n\(msg.text)<|im_end|>\n"
            case .assistant:
                let body = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    out += "<|im_start|>assistant\n\(body)<|im_end|>\n"
                }
            case .tool:
                let snippet = msg.text.count > 2400 ? String(msg.text.prefix(2400)) + "…" : msg.text
                let label = msg.toolName ?? "library"
                out += "<|im_start|>user\n以下是本地片库工具（\(label)）返回的真实数据，请直接据此用简体中文向用户整理回复（不要输出 JSON 或 XML 标签）：\n\(snippet)<|im_end|>\n"
            }
        }
        // 官方 Qwen3/3.5 非思考模式预填：跳过 <think> 吐字，提速且不向界面泄漏标签。
        out += "<|im_start|>assistant\n<think>\n\n</think>\n"
        return out
    }

    /// 从 Qwen3.5 原始输出中剥离 `<think>...</think>` 与 `<tool_call>...</tool_call>` 并解析出真实工具调用列表。
    public static func parseQwenOutput(_ raw: String) -> (visibleText: String, toolCalls: [LlmToolCall]) {
        var text = raw
        // 1. 剥离任意残留的 <think>...</think>
        if let thinkRegex = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>"#, options: [.caseInsensitive]) {
            text = thinkRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: ""
            )
        }
        text = text.replacingOccurrences(of: "<think>", with: "").replacingOccurrences(of: "</think>", with: "")

        // 2. 提取所有 <tool_call>...</tool_call>
        var calls: [LlmToolCall] = []
        if let toolRegex = try? NSRegularExpression(pattern: #"<tool_call>\s*([\s\S]*?)\s*</tool_call>"#, options: [.caseInsensitive]) {
            let matches = toolRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches {
                guard match.numberOfRanges >= 2,
                      let innerRange = Range(match.range(at: 1), in: text) else { continue }
                let payload = String(text[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = decodeToolCallJson(payload) {
                    calls.append(parsed)
                }
            }
            text = toolRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: ""
            )
        }

        return (text.trimmingCharacters(in: .whitespacesAndNewlines), calls)
    }

    private static func decodeToolCallJson(_ rawJson: String) -> LlmToolCall? {
        guard let data = rawJson.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return nil
        }
        let argsAny = obj["arguments"] ?? [:]
        let argsJson: String
        if let str = argsAny as? String {
            argsJson = str
        } else if let argsData = try? JSONSerialization.data(withJSONObject: argsAny, options: [.sortedKeys]),
                  let encoded = String(data: argsData, encoding: .utf8) {
            argsJson = encoded
        } else {
            argsJson = "{}"
        }
        return LlmToolCall(id: "local_\(UUID().uuidString.prefix(8))", name: name, argumentsJson: argsJson)
    }
}

/// 流式标签过滤器：在实时输出阶段屏蔽 `<think>...</think>` 与 `<tool_call>...</tool_call>` 原始 XML 标签。
private final class QwenStreamTagFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    private var insideHiddenTag: String?

    func push(_ chunk: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        buffer += chunk
        return drain(isFinal: false)
    }

    func flush() -> String {
        lock.lock()
        defer { lock.unlock() }
        return drain(isFinal: true)
    }

    private func drain(isFinal: Bool) -> String {
        var emitted = ""
        while !buffer.isEmpty {
            if let hidden = insideHiddenTag {
                let closeTag = "</\(hidden)>"
                if let range = buffer.range(of: closeTag) {
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    insideHiddenTag = nil
                } else {
                    if isFinal { buffer.removeAll() }
                    break
                }
            } else {
                guard let lt = buffer.firstIndex(of: "<") else {
                    emitted += buffer
                    buffer.removeAll()
                    break
                }
                if lt > buffer.startIndex {
                    emitted += String(buffer[..<lt])
                    buffer.removeSubrange(buffer.startIndex..<lt)
                }
                if buffer.hasPrefix("<think>") {
                    buffer.removeFirst("<think>".count)
                    insideHiddenTag = "think"
                } else if buffer.hasPrefix("</think>") {
                    buffer.removeFirst("</think>".count)
                } else if buffer.hasPrefix("<tool_call>") {
                    buffer.removeFirst("<tool_call>".count)
                    insideHiddenTag = "tool_call"
                } else if !isFinal && isPotentialTagPrefix(buffer) {
                    break
                } else {
                    emitted.append(buffer.removeFirst())
                }
            }
        }
        return emitted
    }

    private func isPotentialTagPrefix(_ text: String) -> Bool {
        let candidates = ["<think>", "</think>", "<tool_call>"]
        return candidates.contains { $0.hasPrefix(text) }
    }
}
