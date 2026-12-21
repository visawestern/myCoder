import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

package struct BoundedProcessResult: Equatable, Sendable {
    package var stdout: String
    package var stderr: String
    package var exitCode: Int32
    package var timedOut: Bool
    package var truncated: Bool
    package var launchError: String?
    /// stdout, затем stderr (так раньше делал ProjectShellRunner).
    package var output: String { stdout + stderr }
}

/// Запускает процесс, читает вывод ВО ВРЕМЯ работы (иначе pipe на 64 КБ вешает процесс),
/// ограничивает размер вывода и время.
package enum BoundedProcessRunner {
    package static let maxStreamBytes = 1_000_000

    struct CapturedStreams: Sendable {
        var stdout = Data()
        var stderr = Data()
        var truncated = false

        /// - Input: output chunk, destination stream, per-stream byte limit.
        /// - Output: none; retains the prefix and records whether any bytes were omitted.
        /// - What: keeps the two stream limits independent.
        /// - Dependencies: `append(_:to:limit:)`.
        mutating func append(_ chunk: Data, standardError: Bool, limit: Int) {
            let omitted = standardError
                ? Self.append(chunk, to: &stderr, limit: limit)
                : Self.append(chunk, to: &stdout, limit: limit)
            truncated = truncated || omitted
        }

        /// - Input: output chunk, mutable stream buffer, byte limit.
        /// - Output: whether the chunk contained bytes past the limit.
        /// - What: collects only the bounded prefix without stopping the reader.
        /// - Dependencies: `Data`.
        private static func append(_ chunk: Data, to buffer: inout Data, limit: Int) -> Bool {
            let room = limit - buffer.count
            if room > 0 { buffer.append(chunk.prefix(room)) }
            return chunk.count > room
        }
    }

    /// Owns the Dispatch source without sharing its non-Sendable handle.
    private final class PipeReader: Sendable {
        private let source: Mutex<(any DispatchSourceRead)?>

        init(_ dispatchSource: sending any DispatchSourceRead) {
            source = Mutex(dispatchSource)
        }

        var isActive: Bool { source.withLock { $0 != nil } }

        /// - Input: read and cancellation handlers.
        /// - Output: none.
        /// - What: configures the owned source before activation.
        /// - Dependencies: `Mutex`, `DispatchSourceRead`.
        func start(onRead: @escaping @Sendable () -> Void, onCancel: @escaping @Sendable () -> Void) {
            source.withLock {
                $0?.setEventHandler(handler: onRead)
                $0?.setCancelHandler(handler: onCancel)
                $0?.activate()
            }
        }

        /// - Input: none.
        /// - Output: none.
        /// - What: idempotently stops delivering events and releases the source.
        /// - Dependencies: `Mutex`, `DispatchSourceRead`.
        func cancel() {
            source.withLock {
                $0?.cancel()
                $0 = nil
            }
        }
    }

    /// - Input: исполняемый файл, аргументы, каталог, таймаут, stdin.
    /// - Output: результат с выводом, кодом и флагами усечения/таймаута.
    /// - What: запускает процесс с ограничением вывода и по времени.
    /// - Dependencies: `maxStreamBytes`, `BoundedProcessResult`, `Process`, `Pipe`.
    package static func run(executable: String,
                    arguments: [String],
                    workingDirectory: String? = nil,
                    timeout: TimeInterval = 30,
                    standardInputText: String? = nil) -> BoundedProcessResult {
        let cap = maxStreamBytes
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let workingDirectory {
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = standardInputText == nil ? FileHandle.nullDevice : inPipe

        let captured = Mutex(CapturedStreams())
        // One queue per child keeps pipe updates and the final snapshot ordered.
        let readerQueue = DispatchQueue(label: "com.mycoder.bounded-process-output", qos: .utility)
        let outEOF = DispatchSemaphore(value: 0)
        let errEOF = DispatchSemaphore(value: 0)
        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        guard makeNonblocking(outHandle), makeNonblocking(errHandle) else {
            return BoundedProcessResult(stdout: "", stderr: "", exitCode: -1, timedOut: false,
                                        truncated: false, launchError: "failed to configure output pipes")
        }
        let outReader = attach(outHandle, eof: outEOF, queue: readerQueue) { chunk in
            captured.withLock { $0.append(chunk, standardError: false, limit: cap) }
        }
        let errReader = attach(errHandle, eof: errEOF, queue: readerQueue) { chunk in
            captured.withLock { $0.append(chunk, standardError: true, limit: cap) }
        }
        defer {
            outReader.cancel()
            errReader.cancel()
        }

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }   // ДО run()
        do {
            try process.run()
        } catch {
            return BoundedProcessResult(stdout: "", stderr: "", exitCode: -1, timedOut: false,
                                        truncated: false,
                                        launchError: "failed to launch: \(error.localizedDescription)")
        }
        if let text = standardInputText {
            try? inPipe.fileHandleForWriting.write(contentsOf: Data(text.utf8))
            try? inPipe.fileHandleForWriting.close()
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()                                  // SIGTERM
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)         // если игнорирует SIGTERM
                _ = exited.wait(timeout: .now() + 2)
            }
        }
        // Дочитать хвост. Ждём EOF не дольше 1 с: если внук-процесс держит pipe, не зависаем.
        _ = outEOF.wait(timeout: .now() + 1)
        _ = errEOF.wait(timeout: .now() + 1)
        outReader.cancel()
        errReader.cancel()

        let snapshot = readerQueue.sync { captured.withLock { $0 } }
        return BoundedProcessResult(
            stdout: String(decoding: snapshot.stdout, as: UTF8.self),
            stderr: String(decoding: snapshot.stderr, as: UTF8.self),
            exitCode: timedOut ? 124 : process.terminationStatus,
            timedOut: timedOut,
            truncated: snapshot.truncated,
            launchError: nil)
    }

    /// - Input: read end of a locally created output pipe.
    /// - Output: whether nonblocking reads are enabled.
    /// - What: allows draining a readiness event without blocking on a future chunk.
    /// - Dependencies: `fcntl`.
    private static func makeNonblocking(_ handle: FileHandle) -> Bool {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL, 0)
        return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
    }

    /// - Input: pipe read handle, end-of-stream signal, serial reader queue, and destination.
    /// - Output: active reader; cancellation relinquishes its handle.
    /// - What: drains currently available bytes before returning from each readiness event.
    /// - Dependencies: `DispatchSource`, nonblocking `read`.
    private static func attach(_ handle: FileHandle, eof: DispatchSemaphore, queue: DispatchQueue,
                               store: @escaping @Sendable (Data) -> Void) -> PipeReader {
        let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
        let reader = PipeReader(source)
        reader.start(onRead: {
            var bytes = [UInt8](repeating: 0, count: 16 * 1024)
            // Bound each callback even if a writer continuously fills the pipe.
            for _ in 0..<16 where reader.isActive {
                let count = bytes.withUnsafeMutableBytes { read(handle.fileDescriptor, $0.baseAddress, $0.count) }
                if count > 0 {
                    store(Data(bytes.prefix(count)))
                } else {
                    let readError = count < 0 ? errno : 0
                    if readError == EINTR { continue }
                    if readError == EAGAIN || readError == EWOULDBLOCK { return }
                    eof.signal()
                    reader.cancel()
                    return
                }
            }
        }, onCancel: { withExtendedLifetime(handle) {} })
        return reader
    }
}
