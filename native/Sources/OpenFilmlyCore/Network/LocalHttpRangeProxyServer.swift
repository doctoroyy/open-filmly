import Foundation
import Network

/// 基于 `Network.framework NWListener` 的零依赖本地环回 HTTP/1.1 Range 代理服务器。
///
/// 将任意 [RangeSource]（SMB / WebDAV / 内存资源）与规范化后的 UTF-8 外挂字幕暴露为
/// `http://127.0.0.1:<port>/stream/<token>/...`，完整支持 `HEAD`、`200 OK` 全量流式
/// 以及 `206 Partial Content` 字节范围拖拽（包括后缀范围 `bytes=-N` 与 `416` 越界处理）。
public actor LocalHttpRangeProxyServer {
    private let source: RangeSource
    private var listener: NWListener?
    private var boundPort: UInt16?
    private var counter: Int = 0
    private var pathByToken: [String: String] = [:]
    private var tokenByPath: [String: String] = [:]
    private var memoryByToken: [String: (data: Data, contentType: String)] = [:]

    private let networkQueue = DispatchQueue(label: "com.openfilmly.rangeproxy", attributes: .concurrent)

    public init(source: RangeSource) {
        self.source = source
    }

    public var port: UInt16? { boundPort }
    public var isRunning: Bool { listener != nil && boundPort != nil }

    /// 启动本地环回监听端口（幂等）。
    public func start() async throws {
        if listener != nil, boundPort != nil { return }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredInterfaceType = .loopback
        let nwListener = try NWListener(using: params, on: .any)
        self.listener = nwListener

        let startedPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let gate = OnceGate(continuation)
            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let assigned = nwListener.port?.rawValue, assigned > 0 {
                        gate.resume(returning: assigned)
                    }
                case .failed(let error):
                    gate.resume(throwing: error)
                case .cancelled:
                    gate.resume(throwing: HTTPClientError.transport("代理监听已取消"))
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

        self.boundPort = startedPort
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        boundPort = nil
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
            let encoded = displayName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? displayName
            suffix = "/\(encoded)"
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
        let encoded = displayName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? displayName
        return "http://127.0.0.1:\(boundPort)/stream/\(token)/\(encoded)"
    }

    // MARK: HTTP 报文处理

    private func acceptConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        Task {
            do {
                let requestHead = try await readHttpRequestHead(from: connection)
                guard let parsed = Self.parseHttpRequestHead(requestHead) else {
                    await sendResponse(
                        on: connection,
                        statusLine: "HTTP/1.1 400 Bad Request",
                        headers: ["Content-Length": "0", "Connection": "close"],
                        body: Data()
                    )
                    return
                }
                let response = await handleHttpRequest(parsed)
                await sendResponse(
                    on: connection,
                    statusLine: response.statusLine,
                    headers: response.headers,
                    body: response.body
                )
            } catch {
                connection.cancel()
            }
        }
    }

    private struct ParsedHttpRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    private struct PreparedHttpResponse: Sendable {
        let statusLine: String
        let headers: [String: String]
        let body: Data
    }

    private func handleHttpRequest(_ request: ParsedHttpRequest) async -> PreparedHttpResponse {
        let cleanPath = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        let segments = cleanPath.split(separator: "/").map(String.init)
        guard segments.count == 2 || segments.count == 3, segments.first == "stream" else {
            let body = Data("Not found".utf8)
            return PreparedHttpResponse(
                statusLine: "HTTP/1.1 404 Not Found",
                headers: ["Content-Length": "\(body.count)", "Content-Type": "text/plain", "Connection": "close"],
                body: body
            )
        }

        let token = segments[1]
        let isHead = request.method.uppercased() == "HEAD"

        if let memoryEntry = memoryByToken[token] {
            return buildRangedResponse(
                total: Int64(memoryEntry.data.count),
                contentType: memoryEntry.contentType,
                rangeHeader: request.headers["range"],
                isHead: isHead
            ) { start, end in
                let lower = Int(start)
                let upper = Int(end)
                return Data(memoryEntry.data[lower...upper])
            }
        }

        guard let sourceId = pathByToken[token] else {
            let body = Data("Unknown token".utf8)
            return PreparedHttpResponse(
                statusLine: "HTTP/1.1 404 Not Found",
                headers: ["Content-Length": "\(body.count)", "Content-Type": "text/plain", "Connection": "close"],
                body: body
            )
        }

        do {
            let total = try await source.length(of: sourceId)
            return await buildAsyncRangedResponse(
                sourceId: sourceId,
                total: total,
                contentType: Self.guessContentType(for: sourceId),
                rangeHeader: request.headers["range"],
                isHead: isHead
            )
        } catch {
            let body = Data("Stream error: \(error.localizedDescription)".utf8)
            return PreparedHttpResponse(
                statusLine: "HTTP/1.1 500 Internal Server Error",
                headers: ["Content-Length": "\(body.count)", "Content-Type": "text/plain", "Connection": "close"],
                body: body
            )
        }
    }

    private func buildRangedResponse(
        total: Int64,
        contentType: String,
        rangeHeader: String?,
        isHead: Bool,
        slice: (Int64, Int64) -> Data
    ) -> PreparedHttpResponse {
        switch Self.resolveRange(header: rangeHeader, total: total) {
        case .notSatisfiable(let actualTotal):
            return PreparedHttpResponse(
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
                "Content-Type": contentType,
                "Accept-Ranges": "bytes",
                "Content-Length": "\(length)",
                "Connection": "close",
            ]
            if status == 206 {
                headers["Content-Range"] = "bytes \(start)-\(end)/\(total)"
            }
            let statusLine = status == 206 ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK"
            let body = (isHead || length == 0) ? Data() : slice(start, end)
            return PreparedHttpResponse(statusLine: statusLine, headers: headers, body: body)
        }
    }

    private func buildAsyncRangedResponse(
        sourceId: String,
        total: Int64,
        contentType: String,
        rangeHeader: String?,
        isHead: Bool
    ) async -> PreparedHttpResponse {
        switch Self.resolveRange(header: rangeHeader, total: total) {
        case .notSatisfiable(let actualTotal):
            return PreparedHttpResponse(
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
                "Content-Type": contentType,
                "Accept-Ranges": "bytes",
                "Content-Length": "\(length)",
                "Connection": "close",
            ]
            if status == 206 {
                headers["Content-Range"] = "bytes \(start)-\(end)/\(total)"
            }
            let statusLine = status == 206 ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK"
            if isHead || length == 0 {
                return PreparedHttpResponse(statusLine: statusLine, headers: headers, body: Data())
            }
            do {
                let data = try await source.read(sourceId: sourceId, start: start, end: end)
                headers["Content-Length"] = "\(data.count)"
                return PreparedHttpResponse(statusLine: statusLine, headers: headers, body: data)
            } catch {
                let body = Data("Read error: \(error.localizedDescription)".utf8)
                return PreparedHttpResponse(
                    statusLine: "HTTP/1.1 500 Internal Server Error",
                    headers: ["Content-Length": "\(body.count)", "Content-Type": "text/plain", "Connection": "close"],
                    body: body
                )
            }
        }
    }

    private enum RangeDecision {
        case resolved(start: Int64, end: Int64, status: Int)
        case notSatisfiable(total: Int64)
    }

    private static func resolveRange(header: String?, total: Int64) -> RangeDecision {
        guard let header, !header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // 未携带 Range 时返回完整 200 OK（避免强制截断引发 MKV Cues 解析失败）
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
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete {
                        cont.resume(returning: Data())
                    } else {
                        cont.resume(returning: Data())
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

    private func sendResponse(
        on connection: NWConnection,
        statusLine: String,
        headers: [String: String],
        body: Data
    ) async {
        var text = "\(statusLine)\r\n"
        for (k, v) in headers {
            text += "\(k): \(v)\r\n"
        }
        text += "\r\n"
        var packet = Data(text.utf8)
        packet.append(body)

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            connection.send(content: packet, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
                cont.resume()
            })
        }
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
        case "srt": return "application/x-subrip; charset=utf-8"
        case "vtt": return "text/vtt; charset=utf-8"
        case "ass", "ssa": return "text/x-ssa; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}
