import Darwin
import Foundation
import MachO

/// 单条原生调用栈帧（支持 Sentry dSYM 符号化所需的 `instruction_addr` 与 `symbol_addr`）。
public struct FilmlyStackFrame: Sendable, Equatable {
    public let instructionAddr: UInt64
    public let symbolAddr: UInt64?
    public let symbolName: String?
    public let imageName: String?
    public let inApp: Bool

    public init(
        instructionAddr: UInt64,
        symbolAddr: UInt64? = nil,
        symbolName: String? = nil,
        imageName: String? = nil,
        inApp: Bool = false
    ) {
        self.instructionAddr = instructionAddr
        self.symbolAddr = symbolAddr
        self.symbolName = symbolName
        self.imageName = imageName
        self.inApp = inApp
    }

    public func toSentryDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "instruction_addr": Self.hexAddress(instructionAddr),
            "in_app": inApp,
        ]
        if let symbolAddr {
            dict["symbol_addr"] = Self.hexAddress(symbolAddr)
        }
        if let symbolName, !symbolName.isEmpty {
            dict["function"] = symbolName
        }
        if let imageName, !imageName.isEmpty {
            dict["package"] = imageName
        }
        return dict
    }

    static func hexAddress(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16)
    }
}

/// 已加载 Mach-O 二进制镜像描述（供 Sentry `debug_meta.images` 匹配 dSYM 进行源码行号反解）。
public struct FilmlyDebugImage: Sendable, Equatable {
    public let debugId: String
    public let imageAddr: UInt64
    public let imageSize: UInt64
    public let codeFile: String

    public init(debugId: String, imageAddr: UInt64, imageSize: UInt64, codeFile: String) {
        self.debugId = debugId
        self.imageAddr = imageAddr
        self.imageSize = imageSize
        self.codeFile = codeFile
    }

    public func toSentryDictionary() -> [String: Any] {
        [
            "type": "macho",
            "debug_id": debugId,
            "image_addr": FilmlyStackFrame.hexAddress(imageAddr),
            "image_size": imageSize,
            "code_file": codeFile,
        ]
    }
}

/// Apple 原生调用栈与 Mach-O 镜像采集器（零外部依赖，仅使用标准 Darwin/MachO/dlfcn 接口）。
public enum FilmlyBacktrace {
    /// 采集当前线程调用栈帧。
    public static func captureCurrentThread(skipFrames: Int = 1, maxFrames: Int = 64) -> [FilmlyStackFrame] {
        let raw = Thread.callStackReturnAddresses.map(\.uint64Value)
        guard raw.count > skipFrames else { return [] }
        let slice = Array(raw.dropFirst(skipFrames).prefix(max(1, maxFrames)))
        return frames(fromAddresses: slice, maxFrames: maxFrames)
    }

    /// 将指令地址数组解析为带 `dladdr` 符号信息的 Sentry 栈帧（不含任何锁，线程安全）。
    public static func frames(fromAddresses addresses: [UInt64], maxFrames: Int = 64) -> [FilmlyStackFrame] {
        addresses.prefix(max(1, maxFrames)).compactMap { rawAddr in
            let addr = stripPointerAuth(rawAddr)
            guard addr != 0 else { return nil }
            var info = Dl_info()
            let resolved = dladdr(UnsafeRawPointer(bitPattern: UInt(addr)), &info) != 0
            let symbolName = resolved ? info.dli_sname.map { String(cString: $0) } : nil
            let symbolAddr = resolved ? info.dli_saddr.map { UInt64(UInt(bitPattern: $0)) } : nil
            let imagePath = resolved ? info.dli_fname.map { String(cString: $0) } : nil
            let imageBase = imagePath.map { ($0 as NSString).lastPathComponent }
            let inApp = (imageBase?.contains("OpenFilmly") ?? false)
                || (imagePath?.contains("OpenFilmly") ?? false)
            return FilmlyStackFrame(
                instructionAddr: addr,
                symbolAddr: symbolAddr,
                symbolName: symbolName,
                imageName: imageBase ?? imagePath,
                inApp: inApp
            )
        }
    }

    /// 在后台线程安全采样指定 Mach 线程（如卡顿中的主线程）的真实指令地址栈。
    ///
    /// 挂起窗口内仅读取寄存器并通过 `vm_read_overwrite` 拷贝帧指针链，不做任何堆分配或 `dladdr`，
    /// 恢复线程后再解析符号，避免与 `dyld` / `malloc` 锁死锁。
    public static func captureThread(_ machThread: thread_t, maxFrames: Int = 64) -> [FilmlyStackFrame] {
        guard machThread != thread_t(MACH_PORT_NULL), machThread != mach_thread_self() else {
            return []
        }
        let addresses = sampleThreadAddresses(machThread, maxFrames: max(1, min(maxFrames, 64)))
        guard !addresses.isEmpty else { return [] }
        return frames(fromAddresses: addresses, maxFrames: maxFrames)
    }

    /// 枚举当前进程已加载的 Mach-O 镜像（含 UUID 与加载基址），供 Sentry `debug_meta.images` 符号化。
    ///
    /// 若传入 `addresses`，则优先保留命中栈帧地址的镜像以及应用自身 `OpenFilmly` 镜像，保持载荷精简。
    public static func collectDebugImages(forAddresses addresses: [UInt64]? = nil) -> [FilmlyDebugImage] {
        let count = _dyld_image_count()
        guard count > 0 else { return [] }

        let filterAddrs = addresses?.map(stripPointerAuth).filter { $0 != 0 }
        var images: [FilmlyDebugImage] = []
        images.reserveCapacity(min(Int(count), 64))

        for index in 0..<count {
            guard let header = _dyld_get_image_header(index),
                  let namePtr = _dyld_get_image_name(index) else {
                continue
            }
            let codeFile = String(cString: namePtr)
            let imageAddr = UInt64(UInt(bitPattern: header))
            guard let (uuid, textSize) = inspectMachOHeader(header) else {
                continue
            }

            if let filterAddrs, !filterAddrs.isEmpty {
                let isAppBinary = codeFile.contains("OpenFilmly")
                let matchesFrame = textSize > 0 && filterAddrs.contains { addr in
                    addr >= imageAddr && addr < (imageAddr &+ textSize)
                }
                if !isAppBinary && !matchesFrame {
                    continue
                }
            }

            images.append(
                FilmlyDebugImage(
                    debugId: uuid,
                    imageAddr: imageAddr,
                    imageSize: textSize,
                    codeFile: codeFile
                )
            )
        }
        return images
    }

    // MARK: - Mach 线程栈采样

    private static func sampleThreadAddresses(_ thread: thread_t, maxFrames: Int) -> [UInt64] {
        var buffer = [UInt64](repeating: 0, count: maxFrames)
        var frameCount = 0

        guard thread_suspend(thread) == KERN_SUCCESS else { return [] }
        defer { _ = thread_resume(thread) }

        #if arch(arm64)
        var state = arm_thread_state64_t()
        var stateCount = mach_msg_type_number_t(
            MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &state) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(stateCount)) { rebound in
                thread_get_state(thread, ARM_THREAD_STATE64, rebound, &stateCount)
            }
        }
        guard kr == KERN_SUCCESS else { return [] }

        let pc = stripPointerAuth(state.__pc)
        if pc != 0 && frameCount < maxFrames {
            buffer[frameCount] = pc
            frameCount += 1
        }
        let lr = stripPointerAuth(state.__lr)
        if lr != 0 && lr != pc && frameCount < maxFrames {
            buffer[frameCount] = lr
            frameCount += 1
        }

        var fp = stripPointerAuth(state.__fp)
        while fp != 0 && (fp & 0x7) == 0 && frameCount < maxFrames {
            var pair: (UInt64, UInt64) = (0, 0)
            var outSize: vm_size_t = 0
            let readKr = withUnsafeMutablePointer(to: &pair) { pairPtr in
                vm_read_overwrite(
                    mach_task_self_,
                    vm_address_t(fp),
                    vm_size_t(MemoryLayout<(UInt64, UInt64)>.size),
                    vm_address_t(UInt(bitPattern: pairPtr)),
                    &outSize
                )
            }
            guard readKr == KERN_SUCCESS, outSize == vm_size_t(MemoryLayout<(UInt64, UInt64)>.size) else {
                break
            }
            let nextFP = stripPointerAuth(pair.0)
            let retAddr = stripPointerAuth(pair.1)
            if retAddr == 0 { break }
            if frameCount == 0 || buffer[frameCount - 1] != retAddr {
                buffer[frameCount] = retAddr
                frameCount += 1
            }
            if nextFP <= fp { break }
            fp = nextFP
        }
        #elseif arch(x86_64)
        var state = x86_thread_state64_t()
        var stateCount = mach_msg_type_number_t(
            MemoryLayout<x86_thread_state64_t>.size / MemoryLayout<natural_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &state) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(stateCount)) { rebound in
                thread_get_state(thread, x86_THREAD_STATE64, rebound, &stateCount)
            }
        }
        guard kr == KERN_SUCCESS else { return [] }

        let rip = state.__rip
        if rip != 0 && frameCount < maxFrames {
            buffer[frameCount] = rip
            frameCount += 1
        }
        var rbp = state.__rbp
        while rbp != 0 && (rbp & 0x7) == 0 && frameCount < maxFrames {
            var pair: (UInt64, UInt64) = (0, 0)
            var outSize: vm_size_t = 0
            let readKr = withUnsafeMutablePointer(to: &pair) { pairPtr in
                vm_read_overwrite(
                    mach_task_self_,
                    vm_address_t(rbp),
                    vm_size_t(MemoryLayout<(UInt64, UInt64)>.size),
                    vm_address_t(UInt(bitPattern: pairPtr)),
                    &outSize
                )
            }
            guard readKr == KERN_SUCCESS, outSize == vm_size_t(MemoryLayout<(UInt64, UInt64)>.size) else {
                break
            }
            let nextRBP = pair.0
            let retAddr = pair.1
            if retAddr == 0 { break }
            buffer[frameCount] = retAddr
            frameCount += 1
            if nextRBP <= rbp { break }
            rbp = nextRBP
        }
        #endif

        return Array(buffer.prefix(frameCount))
    }

    /// 剥离 arm64e Pointer Authentication Code 高位签名位，得到规范虚拟指令地址。
    private static func stripPointerAuth(_ address: UInt64) -> UInt64 {
        #if arch(arm64)
        return address & 0x0000_007F_FFFF_FFFF
        #else
        return address
        #endif
    }

    // MARK: - Mach-O 64-bit Header 解析

    private static func inspectMachOHeader(_ header: UnsafePointer<mach_header>) -> (uuid: String, textSize: UInt64)? {
        guard header.pointee.magic == MH_MAGIC_64 else { return nil }
        let header64 = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
        let ncmds = header64.pointee.ncmds
        var cmdPtr = UnsafeRawPointer(header64).advanced(by: MemoryLayout<mach_header_64>.size)

        var uuidString: String?
        var textSize: UInt64 = 0

        for _ in 0..<ncmds {
            let cmd = cmdPtr.assumingMemoryBound(to: load_command.self).pointee
            if cmd.cmdsize == 0 { break }

            if cmd.cmd == LC_UUID {
                let uuidCmd = cmdPtr.assumingMemoryBound(to: uuid_command.self).pointee
                let u = uuidCmd.uuid
                uuidString = String(
                    format: "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
                    u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7,
                    u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15
                )
            } else if cmd.cmd == LC_SEGMENT_64 {
                let seg = cmdPtr.assumingMemoryBound(to: segment_command_64.self).pointee
                let isText = withUnsafeBytes(of: seg.segname) { rawBuf -> Bool in
                    let bytes = rawBuf.prefix { $0 != 0 }
                    return String(decoding: bytes, as: UTF8.self) == "__TEXT"
                }
                if isText {
                    textSize = seg.vmsize
                }
            }

            cmdPtr = cmdPtr.advanced(by: Int(cmd.cmdsize))
        }

        guard let uuidString else { return nil }
        return (uuidString, textSize)
    }
}
