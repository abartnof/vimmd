import Foundation
import Darwin

public enum NvimRPCError: Error, CustomStringConvertible {
    case binaryNotFound
    case launchFailed(String)
    case closed
    case timeout(String)
    case rpcError(String)
    case protocolError(String)

    public var description: String {
        switch self {
        case .binaryNotFound:
            return "Neovim binary (nvim) not found"
        case .launchFailed(let msg):
            return "Failed to launch Neovim: \(msg)"
        case .closed:
            return "Neovim RPC connection is closed"
        case .timeout(let method):
            return "Neovim RPC request timed out: \(method)"
        case .rpcError(let msg):
            return "Neovim RPC error: \(msg)"
        case .protocolError(let msg):
            return "Neovim RPC protocol error: \(msg)"
        }
    }
}

public struct NvimNotification {
    public let method: String
    public let params: [MsgPackValue]

    public init(method: String, params: [MsgPackValue]) {
        self.method = method
        self.params = params
    }
}

public final class NvimRPCClient {
    public static func resolveNvimPath() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        if let envPath = ProcessInfo.processInfo.environment["VIMMD_NVIM_PATH"], !envPath.isEmpty {
            candidates.append(envPath)
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/nvim",
            "/usr/local/bin/nvim",
            "/usr/bin/nvim"
        ])
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                if !dir.isEmpty {
                    candidates.append(String(dir) + "/nvim")
                }
            }
        }

        for candidate in candidates {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate, isDirectory: &isDir),
               !isDir.boolValue,
               fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public var onNotification: ((NvimNotification) -> Void)?
    public var onNotificationBatch: (([NvimNotification]) -> Void)?

    public var isRunning: Bool {
        stateLock.lock()
        let closed = self.closed
        stateLock.unlock()
        return !closed && process.isRunning
    }

    private let process: Process
    private let stdinPipe: Pipe
    private let stdoutPipe: Pipe

    private let stateLock = NSLock()
    private var closed = false
    private var stdinClosed = false
    private var stdoutClosed = false
    private var nextMsgId: UInt64 = 1

    private let writeLock = NSLock()

    private let pendingCondition = NSCondition()
    private var pendingResults: [UInt64: Result<MsgPackValue, NvimRPCError>] = [:]
    private var pendingWaiters: Set<UInt64> = []

    private let notificationLock = NSLock()
    private var notificationQueue: [NvimNotification] = []

    private var readerThread: Thread?

    public init(arguments: [String] = ["--embed", "--clean", "-u", "NONE", "-i", "NONE", "--noplugin"]) throws {
        guard let nvimPath = NvimRPCClient.resolveNvimPath() else {
            throw NvimRPCError.binaryNotFound
        }

        let proc = Process()
        let inPipe = Pipe()
        let outPipe = Pipe()

        proc.executableURL = URL(fileURLWithPath: nvimPath)
        proc.arguments = arguments
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        self.process = proc
        self.stdinPipe = inPipe
        self.stdoutPipe = outPipe

        do {
            try proc.run()
        } catch {
            throw NvimRPCError.launchFailed(error.localizedDescription)
        }

        let writeFD = inPipe.fileHandleForWriting.fileDescriptor
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)

        let thread = Thread { [weak self] in
            self?.readLoop()
        }
        thread.name = "com.vimmd.nvim-rpc-reader"
        thread.qualityOfService = .userInteractive
        self.readerThread = thread
        thread.start()
    }

    deinit {
        close()
    }

    public func request(_ method: String, params: [MsgPackValue] = [], timeout: TimeInterval = 5.0) throws -> MsgPackValue {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            throw NvimRPCError.closed
        }
        let msgid = nextMsgId
        nextMsgId += 1
        stateLock.unlock()

        pendingCondition.lock()
        pendingWaiters.insert(msgid)
        pendingCondition.unlock()

        let frame: MsgPackValue = .array([
            .uint(0),
            .uint(msgid),
            .string(method),
            .array(params)
        ])

        do {
            try writeFrame(MsgPackValue.encode(frame))
        } catch {
            pendingCondition.lock()
            pendingWaiters.remove(msgid)
            pendingResults.removeValue(forKey: msgid)
            pendingCondition.unlock()
            throw error
        }

        let deadline = Date(timeIntervalSinceNow: timeout)
        pendingCondition.lock()
        defer {
            pendingWaiters.remove(msgid)
            pendingResults.removeValue(forKey: msgid)
            pendingCondition.unlock()
        }

        while pendingResults[msgid] == nil {
            stateLock.lock()
            let isClosed = closed
            stateLock.unlock()
            if isClosed {
                throw NvimRPCError.closed
            }
            if !pendingCondition.wait(until: deadline) {
                if let result = pendingResults[msgid] {
                    switch result {
                    case .success(let value): return value
                    case .failure(let err): throw err
                    }
                }
                throw NvimRPCError.timeout(method)
            }
        }

        switch pendingResults[msgid]! {
        case .success(let value):
            return value
        case .failure(let err):
            throw err
        }
    }

    public func notify(_ method: String, params: [MsgPackValue] = []) throws {
        stateLock.lock()
        let isClosed = closed
        stateLock.unlock()
        if isClosed {
            throw NvimRPCError.closed
        }

        let frame: MsgPackValue = .array([
            .uint(2),
            .string(method),
            .array(params)
        ])
        try writeFrame(MsgPackValue.encode(frame))
    }

    public func drainNotifications() {
        notificationLock.lock()
        guard !notificationQueue.isEmpty else {
            notificationLock.unlock()
            return
        }
        let batch = notificationQueue
        notificationQueue.removeAll(keepingCapacity: true)
        notificationLock.unlock()

        if let batchHandler = onNotificationBatch {
            batchHandler(batch)
            return
        }
        guard let handler = onNotification else { return }
        for note in batch {
            handler(note)
        }
    }

    public func close() {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let shouldCloseStdin = !stdinClosed
        stdinClosed = true
        let shouldCloseStdout = !stdoutClosed
        stdoutClosed = true
        stateLock.unlock()

        if shouldCloseStdin {
            writeLock.lock()
            stdinPipe.fileHandleForWriting.closeFile()
            writeLock.unlock()
        }

        if process.isRunning {
            let pid = process.processIdentifier
            if pid > 0 {
                kill(pid, SIGTERM)
            }
            let maxWaitUs = 50_000
            let stepUs: useconds_t = 2_000
            var waitedUs = 0
            while process.isRunning && waitedUs < maxWaitUs {
                usleep(stepUs)
                waitedUs += Int(stepUs)
            }
            if process.isRunning && pid > 0 {
                kill(pid, SIGKILL)
            }
        }

        process.waitUntilExit()

        if shouldCloseStdout {
            stdoutPipe.fileHandleForReading.closeFile()
        }

        failAllPendingWaiters(with: .closed)
    }

    // MARK: - Private I/O

    private func writeFrame(_ data: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }

        stateLock.lock()
        let isClosed = closed || stdinClosed
        stateLock.unlock()
        if isClosed {
            throw NvimRPCError.closed
        }

        let fd = stdinPipe.fileHandleForWriting.fileDescriptor
        if fd < 0 {
            throw NvimRPCError.closed
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return
            }
            var totalWritten = 0
            let count = rawBuffer.count
            while totalWritten < count {
                let written = Darwin.write(fd, basePtr + totalWritten, count - totalWritten)
                if written > 0 {
                    totalWritten += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    throw NvimRPCError.closed
                }
            }
        }
    }

    private func readLoop() {
        let fd = stdoutPipe.fileHandleForReading.fileDescriptor
        let chunkSize = 65_536
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var buffer = Data()
        buffer.reserveCapacity(chunkSize)

        while true {
            stateLock.lock()
            let isClosed = closed || stdoutClosed
            stateLock.unlock()
            if isClosed {
                break
            }

            let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let ptr = rawBuffer.baseAddress else { return -1 }
                return Darwin.read(fd, ptr, chunkSize)
            }

            if bytesRead > 0 {
                buffer.append(contentsOf: chunk[0..<bytesRead])
                processBuffer(&buffer)
            } else if bytesRead == -1 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        stateLock.lock()
        closed = true
        stateLock.unlock()
        failAllPendingWaiters(with: .closed)
    }

    private func processBuffer(_ buffer: inout Data) {
        var offset = 0
        while offset < buffer.count {
            do {
                guard let frame = try MsgPackValue.decodeNext(from: buffer, offset: &offset) else {
                    break
                }
                dispatchFrame(frame)
            } catch {
                // Resync is not generally possible for corrupt MsgPack framing; fail waiters and stop.
                failAllPendingWaiters(with: .protocolError(error.localizedDescription))
                buffer.removeAll(keepingCapacity: true)
                return
            }
        }

        if offset > 0 {
            if offset >= buffer.count {
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + offset))
            }
        }
    }

    private func dispatchFrame(_ frame: MsgPackValue) {
        guard let array = frame.asArray, !array.isEmpty,
              let msgType = array[0].asInt64 else {
            return
        }

        switch msgType {
        case 1:
            // Response: [1, msgid, error, result]
            guard array.count >= 4,
                  let msgid = extractMsgId(array[1]) else {
                return
            }
            let errorVal = array[2]
            let resultVal = array[3]
            let outcome: Result<MsgPackValue, NvimRPCError>
            if case .nil = errorVal {
                outcome = .success(resultVal)
            } else {
                outcome = .failure(.rpcError(describeRPCError(errorVal)))
            }
            pendingCondition.lock()
            if pendingWaiters.contains(msgid) {
                pendingResults[msgid] = outcome
                pendingCondition.broadcast()
            }
            pendingCondition.unlock()

        case 2:
            // Notification: [2, method, params]
            guard array.count >= 3,
                  let method = array[1].asString,
                  let params = array[2].asArray else {
                return
            }
            notificationLock.lock()
            notificationQueue.append(NvimNotification(method: method, params: params))
            notificationLock.unlock()

        case 0:
            // Server request: [0, msgid, method, params]
            guard array.count >= 4,
                  let msgid = extractMsgId(array[1]) else {
                return
            }
            let reply: MsgPackValue = .array([.uint(1), .uint(msgid), .nil, .nil])
            try? writeFrame(MsgPackValue.encode(reply))

        default:
            break
        }
    }

    private func extractMsgId(_ value: MsgPackValue) -> UInt64? {
        switch value {
        case .uint(let v): return v
        case .int(let v) where v >= 0: return UInt64(v)
        default: return nil
        }
    }

    private func describeRPCError(_ value: MsgPackValue) -> String {
        if let arr = value.asArray, arr.count >= 2, let msg = arr[1].asString {
            return msg
        }
        if let str = value.asString {
            return str
        }
        return String(describing: value)
    }

    private func failAllPendingWaiters(with error: NvimRPCError) {
        pendingCondition.lock()
        for msgid in pendingWaiters where pendingResults[msgid] == nil {
            pendingResults[msgid] = .failure(error)
        }
        pendingCondition.broadcast()
        pendingCondition.unlock()
    }
}
