import Foundation
import Network

/// 基于 `Network.framework NWListener` 的零依赖本地环回 HTTP/1.1 Range 流式代理服务器。
///
/// 将任意 [RangeSource]（SMB2 / WebDAV / 内存字幕）暴露为
/// `http://127.0.0.1:<port>/stream/<token>/...`，完整支持 `HEAD`、`200 OK`、
/// `206 Partial Content` 字节范围定位，并以固定 512 KB 块流式推送，内存占用恒定极低。
public actor LocalHttpRangeProxyServer {
    /// 升级为 1 MB 块大小，显著减少 SMB / WebDAV 往返次数并配合后台预读提升起播与拖动流畅度。
    public static let streamChunkSize: Int64 = 1_048_576
    /// 48 MB 内存分块 LRU 缓存上限，兼顾移动端内存安全与连续预读进度条可视化。
    private static let maxCacheBytes: Int = 48 * 1024 * 1024
    /// 每次读取后自动在后台预读后续 16 个 1 MB 块（16 MB 连续滑动预读窗口）。
    private static let readAheadChunkCount: Int = 16
    private static let readHeadTimeoutSeconds: TimeInterval = 15
    private static let sendTimeoutSeconds: TimeInterval = 20

    public struct ProxyBufferTelemetry: Sendable, Equatable {
        public let totalBytes: Int64
        public let currentReadOffset: Int64
        public let contiguousCachedEndOffset: Int64

        public init(totalBytes: Int64, currentReadOffset: Int64, contiguousCachedEndOffset: Int64) {
            self.totalBytes = totalBytes
            self.currentReadOffset = currentReadOffset
            self.contiguousCachedEndOffset = contiguousCachedEndOffset
        }
    }

    private struct ChunkKey: Hashable, Sendable {
        let sourceId: String
        let chunkIndex: Int64
    }

    private let source: RangeSource
    private var listener: NWListener?
    private var boundPort: UInt16?
    /// 上一次成功绑定的端口。监听被系统回收（iOS 进后台后常见）再重启时优先复用，
    /// 这样已经交给播放器的 `http://127.0.0.1:<port>/stream/…` 地址仍然有效。
    private var lastBoundPort: UInt16?
    private var startTask: Task<Void, Error>?
    private var counter: Int = 0
    private var pathByToken: [String: String] = [:]
    private var tokenByPath: [String: String] = [:]
    private var memoryByToken: [String: (data: Data, contentType: String)] = [:]
    private var activeConnections: [UUID: NWConnection] = [:]
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var chunkCache: [ChunkKey: Data] = [:]
    private var chunkAccessOrder: [ChunkKey] = []
    private var cachedBytesTotal: Int = 0
    private var inFlightChunkReads: [ChunkKey: Task<Data, Error>] = [:]
    private var prefetchTasks: [Task<Void, Never>] = []
    private var cachedLengths: [String: Int64] = [:]
    private var lastRequestedOffsetBySource: [String: Int64] = [:]

    private let networkQueue = DispatchQueue(label: "com.openfilmly.rangeproxy", attributes: .concurrent)

    public init(source: RangeSource) {
        self.source = source
    }

    public var port: UInt16? { boundPort }
    public var isRunning: Bool { listener != nil && boundPort != nil }

    /// 启动本地环回监听端口（幂等）。监听若已被系统回收会自动重新绑定。
    public func start() async throws {
        if listener != nil, boundPort != nil { return }
        // 并发调用（解析片源与解析字幕同时触发）共用同一次绑定，避免起两个监听。
        if let pending = startTask {
            try await pending.value
            return
        }
        let task = Task { try await self.performStart() }
        startTask = task
        defer { startTask = nil }
        try await task.value
    }

    private func performStart() async throws {
        if listener != nil, boundPort != nil { return }
        if let preferred = lastBoundPort, let port = NWEndpoint.Port(rawValue: preferred) {
            // 旧监听刚被取消时端口可能还没释放，短暂重试几次再放弃。
            for attempt in 0..<6 {
                if let reused = try? await bind(on: port) {
                    boundPort = reused
                    return
                }
                if attempt < 5 {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                }
            }
        }
        let fresh = try await bind(on: .any)
        boundPort = fresh
        lastBoundPort = fresh
    }

    private func bind(on port: NWEndpoint.Port) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredInterfaceType = .loopback
        let nwListener = try NWListener(using: params, on: port)
        self.listener = nwListener

        do {
            return try await withCheckedThrowingContinuation { continuation in
                let gate = OnceGate(continuation)
                nwListener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        if let assigned = nwListener.port?.rawValue, assigned > 0 {
                            gate.resume(returning: assigned)
                        }
                    case .failed(let error):
                        gate.resume(throwing: error)
                        Task { await self?.listenerDidStop(nwListener) }
                    case .cancelled:
                        gate.resume(throwing: HTTPClientError.transport("代理监听已取消"))
                        Task { await self?.listenerDidStop(nwListener) }
                    case .waiting(let error):
                        // 端口被占用等情况下监听停在 waiting：直接判失败，由上层换端口重试。
                        gate.resume(throwing: error)
                    default:
                        break
                    }
                }

                nwListener.newConnectionHandler = { [weak self] connection in
                    guard let self else {
                        connection.cancel()
                        return
                    }
                    Task {
                        await self.acceptConnection(connection)
                    }
                }

                nwListener.start(queue: networkQueue)
            }
        } catch {
            nwListener.cancel()
            if listener === nwListener { listener = nil }
            throw error
        }
    }

    /// 监听在运行期失效时清掉状态，让下一次 `start()` 重新绑定。
    private func listenerDidStop(_ stopped: NWListener) {
        guard listener === stopped else { return }
        listener = nil
        boundPort = nil
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        boundPort = nil
        // 同步中止所有正在进行的客户端传输任务并关闭套接字，防止挂起或资源泄漏。
        for task in activeTasks.values {
            task.cancel()
        }
        activeTasks.removeAll()
        for task in prefetchTasks {
            task.cancel()
        }
        prefetchTasks.removeAll()
        for task in inFlightChunkReads.values {
            task.cancel()
        }
        inFlightChunkReads.removeAll()
        chunkCache.removeAll()
        chunkAccessOrder.removeAll()
        cachedBytesTotal = 0
        cachedLengths.removeAll()
        lastRequestedOffsetBySource.removeAll()
        for connection in activeConnections.values {
            connection.cancel()
        }
        activeConnections.removeAll()
    }

    /// 预热指定片源的前 N 字节（默认 4 MB）进内存缓存，供下一集预加载秒开使用。
    public func warmCache(sourceId: String, bytes: Int64 = 4 * 1_048_576) async {
        guard bytes > 0 else { return }
        guard let total = try? await cachedLength(of: sourceId), total > 0 else { return }
        let maxChunks = Int((min(bytes, total) + Self.streamChunkSize - 1) / Self.streamChunkSize)
        for idx in 0..<Int64(max(1, maxChunks)) {
            if Task.isCancelled { break }
            _ = try? await readCachedAlignedChunk(sourceId: sourceId, chunkIndex: idx, total: total)
        }
    }

    private func cachedLength(of sourceId: String) async throws -> Int64 {
        if let known = cachedLengths[sourceId] { return known }
        let len = try await source.length(of: sourceId)
        cachedLengths[sourceId] = len
        return len
    }

    /// 从 32 MB LRU 分块缓存读取对齐的 1 MB 块，未命中时合并并发请求并落入缓存。
    private func readCachedAlignedChunk(sourceId: String, chunkIndex: Int64, total: Int64) async throws -> Data {
        let key = ChunkKey(sourceId: sourceId, chunkIndex: chunkIndex)
        if let hit = chunkCache[key] {
            touchChunkKey(key)
            return hit
        }
        if let existing = inFlightChunkReads[key] {
            return try await existing.value
        }
        let chunkStart = chunkIndex * Self.streamChunkSize
        guard chunkStart < total else { return Data() }
        let chunkEnd = min(total - 1, chunkStart + Self.streamChunkSize - 1)
        let src = source
        let task = Task<Data, Error> {
            try await src.read(sourceId: sourceId, start: chunkStart, end: chunkEnd)
        }
        inFlightChunkReads[key] = task
        do {
            let data = try await task.value
            inFlightChunkReads.removeValue(forKey: key)
            if !data.isEmpty {
                storeChunk(data, for: key)
            }
            return data
        } catch {
            inFlightChunkReads.removeValue(forKey: key)
            throw error
        }
    }

    private func readRangeWithCache(sourceId: String, start: Int64, end: Int64, total: Int64) async throws -> Data {
        lastRequestedOffsetBySource[sourceId] = max(0, start)
        let chunkIndex = start / Self.streamChunkSize
        let chunkStart = chunkIndex * Self.streamChunkSize
        let block = try await readCachedAlignedChunk(sourceId: sourceId, chunkIndex: chunkIndex, total: total)
        guard !block.isEmpty else { return Data() }
        let localStart = Int(start - chunkStart)
        guard localStart < block.count else { return Data() }
        let maxAvailableEnd = chunkStart + Int64(block.count) - 1
        let clampedEnd = min(end, maxAvailableEnd)
        let localEnd = Int(clampedEnd - chunkStart)
        scheduleReadAhead(sourceId: sourceId, nextChunkIndex: chunkIndex + 1, total: total)
        if localStart == 0, localEnd == block.count - 1 {
            return block
        }
        return Data(block[localStart...localEnd])
    }

    private func scheduleReadAhead(sourceId: String, nextChunkIndex: Int64, total: Int64) {
        prefetchTasks.removeAll { $0.isCancelled }
        let totalChunks = (total + Self.streamChunkSize - 1) / Self.streamChunkSize
        for offset in 0..<Int64(Self.readAheadChunkCount) {
            let idx = nextChunkIndex + offset
            guard idx < totalChunks else { break }
            let key = ChunkKey(sourceId: sourceId, chunkIndex: idx)
            if chunkCache[key] != nil || inFlightChunkReads[key] != nil { continue }
            let task = Task {
                _ = try? await self.readCachedAlignedChunk(sourceId: sourceId, chunkIndex: idx, total: total)
            }
            prefetchTasks.append(task)
            if prefetchTasks.count > 16 {
                prefetchTasks.removeFirst()
            }
        }
    }

    private func storeChunk(_ data: Data, for key: ChunkKey) {
        if let old = chunkCache[key] {
            cachedBytesTotal -= old.count
        }
        chunkCache[key] = data
        cachedBytesTotal += data.count
        touchChunkKey(key)
        while cachedBytesTotal > Self.maxCacheBytes, let oldest = chunkAccessOrder.first {
            chunkAccessOrder.removeFirst()
            if let removed = chunkCache.removeValue(forKey: oldest) {
                cachedBytesTotal -= removed.count
            }
        }
    }

    private func touchChunkKey(_ key: ChunkKey) {
        if let idx = chunkAccessOrder.firstIndex(of: key) {
            chunkAccessOrder.remove(at: idx)
        }
        chunkAccessOrder.append(key)
    }

    /// 查询当前代理流地址对应的连续前向已缓存字节窗口，供播放器进度条展示真实缓存进度。
    public func bufferTelemetry(forStreamUrl urlString: String) -> ProxyBufferTelemetry? {
        let rawPath = URL(string: urlString)?.path ?? urlString
        let cleanPath = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath
        let segments = cleanPath.split(separator: "/").map(String.init)
        guard segments.count >= 2, segments.first == "stream",
              let sourceId = pathByToken[segments[1]],
              let total = cachedLengths[sourceId], total > 0 else {
            return nil
        }
        let cursor = min(total, max(0, lastRequestedOffsetBySource[sourceId] ?? 0))
        var idx = cursor / Self.streamChunkSize
        var lastCachedIdx: Int64?
        while chunkCache[ChunkKey(sourceId: sourceId, chunkIndex: idx)] != nil {
            lastCachedIdx = idx
            idx += 1
        }
        let endOffset: Int64
        if let lastCachedIdx {
            endOffset = min(total, (lastCachedIdx + 1) * Self.streamChunkSize)
        } else {
            endOffset = cursor
        }
        return ProxyBufferTelemetry(
            totalBytes: total,
            currentReadOffset: cursor,
            contiguousCachedEndOffset: max(cursor, endOffset)
        )
    }

    /// 为指定存储路径分配稳定访问地址。
    public func urlFor(sourceId: String, displayName: String? = nil) -> String? {
        guard let boundPort else { return nil }
        let token: String
        if let existing = tokenByPath[sourceId] {
            token = existing
        } else {
            counter += 1
            token = "\(counter)"
            tokenByPath[sourceId] = token
            pathByToken[token] = sourceId
        }
        let suffix: String
        if let displayName, !displayName.isEmpty {
            suffix = "/\(Self.encodePathComponent(displayName))"
        } else {
            suffix = ""
        }
        return "http://127.0.0.1:\(boundPort)/stream/\(token)\(suffix)"
    }

    /// 注册内存资源（主要用于转码为 UTF-8 的外挂字幕）并返回本地流式 URL。
    public func urlForBytes(
        _ data: Data,
        displayName: String,
        contentType: String? = nil
    ) -> String? {
        guard let boundPort else { return nil }
        counter += 1
        let token = "memory-\(counter)"
        let resolvedType = contentType ?? Self.guessContentType(for: displayName)
        memoryByToken[token] = (data, resolvedType)
        return "http://127.0.0.1:\(boundPort)/stream/\(token)/\(Self.encodePathComponent(displayName))"
    }

    /// 只保留 RFC 3986 unreserved 字符，其余（含中文、空格、方括号、`'` 等）全部百分号编码。
    static func encodePathComponent(_ raw: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? "file"
    }

    // MARK: HTTP 流式连接处理

    private func acceptConnection(_ connection: NWConnection) {
        let connectionId = UUID()
        activeConnections[connectionId] = connection
        connection.stateUpdateHandler = { [weak connection] state in
            switch state {
            case .failed, .cancelled:
                connection?.cancel()
            default:
                break
            }
        }
        connection.start(queue: networkQueue)
        let task = Task {
            await self.handleAcceptedConnection(id: connectionId, connection: connection)
        }
        activeTasks[connectionId] = task
    }

    private func handleAcceptedConnection(id: UUID, connection: NWConnection) async {
        defer { connection.cancel() }
        do {
            let requestHead = try await readHttpRequestHead(from: connection)
            guard !Task.isCancelled else {
                finishConnection(id: id)
                return
            }
            guard let parsed = Self.parseHttpRequestHead(requestHead) else {
                try? await sendPacket(
                    on: connection,
                    data: Self.buildHeadData(
                        statusLine: "HTTP/1.1 400 Bad Request",
                        headers: ["Content-Length": "0", "Connection": "close"]
                    ),
                    isComplete: true
                )
                finishConnection(id: id)
                return
            }
            await serveHttpRequest(parsed, on: connection)
        } catch {
            // 对端提前断开、超时或服务停止，交由下方统一清理。
        }
        finishConnection(id: id)
    }

    private func finishConnection(id: UUID) {
        activeTasks.removeValue(forKey: id)
        activeConnections.removeValue(forKey: id)
    }

    private struct ParsedHttpRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    private func serveHttpRequest(_ request: ParsedHttpRequest, on connection: NWConnection) async {
        let cleanPath = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        let segments = cleanPath.split(separator: "/").map(String.init)
        guard segments.count >= 2, segments.first == "stream" else {
            let body = Data("Not found".utf8)
            try? await sendSmallResponse(
                on: connection,
                statusLine: "HTTP/1.1 404 Not Found",
                headers: ["Content-Length": "\(body.count)", "Content-Type": "text/plain", "Connection": "close"],
                body: body
            )
            return
        }

        let token = segments[1]
        let isHead = request.method.uppercased() == "HEAD"

        if let memoryEntry = memoryByToken[token] {
            switch Self.resolveRange(header: request.headers["range"], total: Int64(memoryEntry.data.count)) {
            case .notSatisfiable(let actualTotal):
                try? await sendSmallResponse(
                    on: connection,
                    statusLine: "HTTP/1.1 416 Range Not Satisfiable",
                    headers: [
                        "Content-Range": "bytes */\(actualTotal)",
                        "Accept-Ranges": "bytes",
                        "Content-Length": "0",
                        "Connection": "close",
                    ],
                    body: Data()
                )
            case .resolved(let start, let end, let status):
                let total = Int64(memoryEntry.data.count)
                let length = total == 0 ? 0 : (end - start + 1)
                var headers = [
                    "Content-Type": memoryEntry.contentType,
                    "Accept-Ranges": "bytes",
                    "Content-Length": "\(length)",
                    "Connection": "close",
                ]
                if status == 206 {
                    headers["Content-Range"] = "bytes \(start)-\(end)/\(total)"
                }
                let statusLine = status == 206 ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK"
                let body = (isHead || length == 0) ? Data() : Data(memoryEntry.data[Int(start)...Int(end)])
                try? await sendSmallResponse(on: connection, statusLine: statusLine, headers: headers, body: body)
            }
            return
        }

        guard let sourceId = pathByToken[token] else {
            let body = Data("Unknown token".utf8)
            try? await sendSmallResponse(
                on: connection,
                statusLine: "HTTP/1.1 404 Not Found",
                headers: ["Content-Length": "\(body.count)", "Content-Type": "text/plain", "Connection": "close"],
                body: body
            )
            return
        }

        let total: Int64
        do {
            total = try await cachedLength(of: sourceId)
        } catch {
            let body = Data("Stream error: \(error.localizedDescription)".utf8)
            try? await sendSmallResponse(
                on: connection,
                statusLine: "HTTP/1.1 500 Internal Server Error",
                headers: ["Content-Length": "\(body.count)", "Content-Type": "text/plain", "Connection": "close"],
                body: body
            )
            return
        }

        switch Self.resolveRange(header: request.headers["range"], total: total) {
        case .notSatisfiable(let actualTotal):
            try? await sendSmallResponse(
                on: connection,
                statusLine: "HTTP/1.1 416 Range Not Satisfiable",
                headers: [
                    "Content-Range": "bytes */\(actualTotal)",
                    "Accept-Ranges": "bytes",
                    "Content-Length": "0",
                    "Connection": "close",
                ],
                body: Data()
            )
        case .resolved(let start, let end, let status):
            let length = total == 0 ? 0 : (end - start + 1)
            var headers = [
                "Content-Type": Self.guessContentType(for: sourceId),
                "Accept-Ranges": "bytes",
                "Content-Length": "\(length)",
                "Connection": "close",
            ]
            if status == 206 {
                headers["Content-Range"] = "bytes \(start)-\(end)/\(total)"
            }
            let statusLine = status == 206 ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK"
            let headData = Self.buildHeadData(statusLine: statusLine, headers: headers)

            do {
                if isHead || length == 0 {
                    try await sendPacket(on: connection, data: headData, isComplete: true)
                    connection.cancel()
                    return
                }

                // 先写出响应头，再经 32 MB LRU 缓存 + 后台 4 MB 顺序预读分块输送，拖动与播放零卡顿
                try await sendPacket(on: connection, data: headData, isComplete: false)
                var cursor = start
                while cursor <= end {
                    let chunkEnd = min(end, cursor + Self.streamChunkSize - 1)
                    let chunk = try await readRangeWithCache(sourceId: sourceId, start: cursor, end: chunkEnd, total: total)
                    if chunk.isEmpty { break }
                    let nextCursor = cursor + Int64(chunk.count)
                    let finished = nextCursor > end
                    try await sendPacket(on: connection, data: chunk, isComplete: finished)
                    cursor = nextCursor
                }
                connection.cancel()
            } catch {
                // 对端因 seek/暂停提前断开属于正常流控行为，立即取消释放传输句柄
                connection.cancel()
            }
        }
    }

    private enum RangeDecision {
        case resolved(start: Int64, end: Int64, status: Int)
        case notSatisfiable(total: Int64)
    }

    private static func resolveRange(header: String?, total: Int64) -> RangeDecision {
        guard let header, !header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .resolved(start: 0, end: max(0, total - 1), status: 200)
        }
        let lower = header.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.hasPrefix("bytes=") else {
            return .notSatisfiable(total: total)
        }
        let spec = lower.dropFirst("bytes=".count).split(separator: ",").first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return .notSatisfiable(total: total) }

        let startStr = parts[0].trimmingCharacters(in: .whitespaces)
        let endStr = parts[1].trimmingCharacters(in: .whitespaces)
        guard !(startStr.isEmpty && endStr.isEmpty), total > 0 else {
            return .notSatisfiable(total: total)
        }

        if startStr.isEmpty {
            guard let suffixLen = Int64(endStr), suffixLen > 0 else {
                return .notSatisfiable(total: total)
            }
            let len = min(suffixLen, total)
            return .resolved(start: total - len, end: total - 1, status: 206)
        }

        guard let start = Int64(startStr), start >= 0, start < total else {
            return .notSatisfiable(total: total)
        }
        if endStr.isEmpty {
            return .resolved(start: start, end: total - 1, status: 206)
        }
        guard let rawEnd = Int64(endStr), rawEnd >= start else {
            return .notSatisfiable(total: total)
        }
        return .resolved(start: start, end: min(rawEnd, total - 1), status: 206)
    }

    // MARK: 套接字读写辅助

    private func readHttpRequestHead(from connection: NWConnection) async throws -> String {
        var buffer = Data()
        let marker = Data("\r\n\r\n".utf8)
        while true {
            try Task.checkCancellation()
            let chunk: Data = try await runConnectionIO(
                on: connection,
                timeoutSeconds: Self.readHeadTimeoutSeconds,
                timeoutMessage: "读取本地代理请求头超时"
            ) { finish in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, error in
                    if let error {
                        finish(.failure(error))
                    } else if let data, !data.isEmpty {
                        finish(.success(data))
                    } else if isComplete {
                        finish(.success(Data()))
                    } else {
                        finish(.success(Data()))
                    }
                }
            }
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if let range = buffer.range(of: marker) {
                let headData = buffer.subdata(in: 0..<range.lowerBound)
                return String(data: headData, encoding: .utf8) ?? ""
            }
            if buffer.count > 65536 {
                break
            }
        }
        return String(data: buffer, encoding: .utf8) ?? ""
    }

    private func sendSmallResponse(
        on connection: NWConnection,
        statusLine: String,
        headers: [String: String],
        body: Data
    ) async throws {
        var packet = Self.buildHeadData(statusLine: statusLine, headers: headers)
        packet.append(body)
        try await sendPacket(on: connection, data: packet, isComplete: true)
        connection.cancel()
    }

    private func sendPacket(on connection: NWConnection, data: Data, isComplete: Bool) async throws {
        try Task.checkCancellation()
        let _: Void = try await runConnectionIO(
            on: connection,
            timeoutSeconds: Self.sendTimeoutSeconds,
            timeoutMessage: "本地代理写入响应超时"
        ) { finish in
            connection.send(content: data, isComplete: isComplete, completion: .contentProcessed { error in
                if let error {
                    finish(.failure(error))
                } else {
                    finish(.success(()))
                }
            })
        }
    }

    /// 统一为 `NWConnection` 单次读写挂载超时与 `Task` 取消看门狗，彻底杜绝半开连接挂死 Continuation。
    private func runConnectionIO<T: Sendable>(
        on connection: NWConnection,
        timeoutSeconds: TimeInterval,
        timeoutMessage: String,
        start: (@escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        let cancelBox = CancellationActionBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
                let gate = OnceGate(cont)
                let watchdog = WatchdogWorkItem {
                    connection.cancel()
                    gate.resume(throwing: HTTPClientError.transport(timeoutMessage))
                }
                cancelBox.add {
                    watchdog.cancel()
                    connection.cancel()
                    gate.resume(throwing: CancellationError())
                }
                watchdog.schedule(on: networkQueue, after: timeoutSeconds)
                start { result in
                    watchdog.cancel()
                    switch result {
                    case .success(let value):
                        gate.resume(returning: value)
                    case .failure(let error):
                        gate.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    private static func buildHeadData(statusLine: String, headers: [String: String]) -> Data {
        var text = "\(statusLine)\r\n"
        for (k, v) in headers {
            text += "\(k): \(v)\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }

    private static func parseHttpRequestHead(_ raw: String) -> ParsedHttpRequest? {
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let tokens = requestLine.split(separator: " ")
        guard tokens.count >= 2 else { return nil }
        let method = String(tokens[0])
        let path = String(tokens[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return ParsedHttpRequest(method: method, path: path, headers: headers)
    }

    private static func guessContentType(for path: String) -> String {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mkv": return "video/x-matroska"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "ts", "m2ts": return "video/mp2t"
        case "avi": return "video/x-msvideo"
        case "srt": return "application/x-subrip; charset=utf-8"
        case "vtt": return "text/vtt; charset=utf-8"
        case "ass", "ssa": return "text/x-ssa; charset=utf-8"
        case "sub": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}
