import Foundation
import Synchronization

/// Thread-safe accumulation for the independent stdout/stderr readability
/// callbacks. All locking stays in synchronous code, never across an await.
/// Output is capped (F-TRT-4): a verbose command (`yes`, a 10-minute build)
/// previously grew memory without bound for the process lifetime; the tail
/// is dropped with an honest truncation marker, and undecodable bytes
/// become replacement characters instead of losing the whole result.
package final class LockedOutputBuffer: Sendable {

    package init() {}

    /// Буфер и счётчик обрезанного под одним `Mutex` (книга, п. 4.2).
    private struct State: Sendable {
        var buffer = Data()
        var droppedBytes = 0
    }

    private let state = Mutex(State())

    /// Retention cap across both streams (mirrors BoundedProcessRunner).
    package static let maxBytes = 1_000_000

    /// - Input: one output chunk.
    /// - Output: none (mutates the buffer).
    /// - What: appends stdout/stderr bytes from readability callbacks,
    ///   keeping at most `maxBytes` and counting the dropped tail.
    /// - Dependencies: `Mutex`.
    package func append(_ data: Data) {
        state.withLock { state in
            Self.append(data, to: &state)
        }
    }

    /// - Input: none.
    /// - Output: текущий накопленный вывод (без пометки обрезки).
    /// - What: снимок буфера для живого показа в панели (T9).
    /// - Dependencies: `Mutex`.
    package func snapshotText() -> String {
        state.withLock { String(decoding: $0.buffer, as: UTF8.self) }
    }

    /// - Input: leftover stdout and stderr data.
    /// - Output: combined lossy-decoded output string, with a truncation
    ///   marker when bytes were dropped.
    /// - What: appends leftovers under the cap, decodes lossily (invalid
    ///   UTF-8 becomes U+FFFD instead of an empty result), marks truncation.
    /// - Dependencies: `Mutex`.
    package func finish(out: Data, err: Data) -> String {
        state.withLock { state in
            Self.append(out, to: &state)
            Self.append(err, to: &state)
            var text = String(decoding: state.buffer, as: UTF8.self)
            if state.droppedBytes > 0 {
                text += "\n[… вывод обрезан: пропущено \(state.droppedBytes) байт …]"
            }
            return text
        }
    }

    /// - Input: chunk байтов stdout/stderr и состояние.
    /// - Output: none (буфер под Mutex, с капом maxBytes).
    /// - What: добавляет чанк в накопитель, хвост сверх капа считает в droppedBytes.
    /// - Dependencies: `maxBytes`.
    private static func append(_ data: Data, to state: inout State) {
        let room = maxBytes - state.buffer.count
        if data.count <= room {
            state.buffer.append(data)
        } else {
            if room > 0 { state.buffer.append(data.prefix(room)) }
            state.droppedBytes += data.count - max(0, room)
        }
    }
}
