import Foundation

/// 线程安全的一次性唤醒闸门，避免 Network.framework 多次状态回调导致 Continuation 重复 resume。
public final class OnceGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let continuation: CheckedContinuation<T, Error>

    public init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    @discardableResult
    public func tryResume(returning value: T) -> Bool {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return false
        }
        completed = true
        lock.unlock()
        continuation.resume(returning: value)
        return true
    }

    @discardableResult
    public func tryResume(throwing error: Error) -> Bool {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return false
        }
        completed = true
        lock.unlock()
        continuation.resume(throwing: error)
        return true
    }

    public func resume(returning value: T) {
        _ = tryResume(returning: value)
    }

    public func resume(throwing error: Error) {
        _ = tryResume(throwing: error)
    }
}

/// 线程安全的取消动作盒子，配合 `withTaskCancellationHandler` 安全桥接非同步回调清理。
public final class CancellationActionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var actions: [@Sendable () -> Void] = []

    public init() {}

    public func add(_ action: @escaping @Sendable () -> Void) {
        lock.lock()
        if cancelled {
            lock.unlock()
            action()
            return
        }
        actions.append(action)
        lock.unlock()
    }

    public func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let pending = actions
        actions.removeAll()
        lock.unlock()
        for action in pending {
            action()
        }
    }
}

/// 线程安全的延时看门狗包装器，满足 Swift 6 `@Sendable` 并发检查。
public final class WatchdogWorkItem: @unchecked Sendable {
    private let item: DispatchWorkItem

    public init(_ block: @escaping @Sendable () -> Void) {
        self.item = DispatchWorkItem(block: block)
    }

    public func schedule(on queue: DispatchQueue, after seconds: TimeInterval) {
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    public func cancel() {
        item.cancel()
    }
}

/// 统一 HTTP 响应载体。
public struct HTTPResponseData: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    /// 按不区分大小写的方式读取响应头。
    public func header(_ name: String) -> String? {
        let lower = name.lowercased()
        for (k, v) in headers where k.lowercased() == lower {
            return v
        }
        return nil
    }

    public var utf8Text: String {
        String(data: body, encoding: .utf8) ?? ""
    }
}

/// 统一 HTTP 错误定义。
public enum HTTPClientError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case nonHttpResponse
    case httpStatus(code: Int, body: String)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "无效的 URL：\(raw)"
        case .nonHttpResponse: return "服务器未返回标准 HTTP 响应"
        case .httpStatus(let code, let body): return "HTTP \(code): \(body.prefix(240))"
        case .transport(let message): return "网络请求失败：\(message)"
        }
    }
}

/// 可注入的异步 HTTP 传输协议，同时支持标准请求与 SSE 流式响应。
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponseData
    func stream(_ request: URLRequest) async throws -> (statusCode: Int, headers: [String: String], chunks: AsyncThrowingStream<Data, Error>)
}

public extension HTTPTransport {
    /// 默认将一次性响应包装为单帧异步字节流，简化静态 Mock 实现。
    func stream(_ request: URLRequest) async throws -> (statusCode: Int, headers: [String: String], chunks: AsyncThrowingStream<Data, Error>) {
        let response = try await send(request)
        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            if !response.body.isEmpty {
                continuation.yield(response.body)
            }
            continuation.finish()
        }
        return (response.statusCode, response.headers, chunks)
    }
}

/// 基于系统 `URLSession` 的生产级 HTTP 传输实现。
public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    public static let shared = URLSessionHTTPTransport()

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponseData {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPClientError.nonHttpResponse
        }
        return HTTPResponseData(
            statusCode: http.statusCode,
            headers: Self.normalizeHeaders(http),
            body: data
        )
    }

    public func stream(_ request: URLRequest) async throws -> (statusCode: Int, headers: [String: String], chunks: AsyncThrowingStream<Data, Error>) {
        let (byteStream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPClientError.nonHttpResponse
        }
        let headers = Self.normalizeHeaders(http)
        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                do {
                    var buffer = Data()
                    buffer.reserveCapacity(1024)
                    for try await byte in byteStream {
                        buffer.append(byte)
                        if byte == 0x0A || buffer.count >= 1024 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty {
                        continuation.yield(buffer)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http.statusCode, headers, chunks)
    }

    private static func normalizeHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var map: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            map[String(describing: k)] = String(describing: v)
        }
        return map
    }
}
