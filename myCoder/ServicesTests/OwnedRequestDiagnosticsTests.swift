import Foundation
import Testing
import MyCoderCore
import MyCoderTestSupport
@testable import MyCoderServices

/// Verify that request and agent channel receipts cannot borrow another
/// owner's enable switch or writer; neither sink opens process preferences.
@Suite("Explicit owner request diagnostics")
struct OwnedRequestDiagnosticsTests {
    @Test("Two captured owners use independent enable gates and exact SSE/agent writers")
    func exactIndependentChannelsAndEnable() {
        let active = SendableBox(true), secondActive = SendableBox(false)
        let firstSSE = SendableBox<[String]>([]), firstAgent = SendableBox<[String]>([])
        let secondSSE = SendableBox<[String]>([]), secondAgent = SendableBox<[String]>([])
        let a = StreamDiagnostics.Sink(isEnabled: { active.value },
            log: { line in firstSSE.mutate { $0.append(line) } },
            logAgent: { line in firstAgent.mutate { $0.append(line) } })
        let b = StreamDiagnostics.Sink(isEnabled: { secondActive.value },
            log: { line in secondSSE.mutate { $0.append(line) } },
            logAgent: { line in secondAgent.mutate { $0.append(line) } })
        a.record("[REQ] POST bodyBytes=10")
        a.record("[CTX] first", channel: .agent)
        b.record("[REQ] POST bodyBytes=20")
        b.record("[CTX] disabled", channel: .agent)
        #expect(firstSSE.value == ["[REQ] POST bodyBytes=10"])
        #expect(firstAgent.value == ["[CTX] first"])
        #expect(secondSSE.value.isEmpty && secondAgent.value.isEmpty)
        active.mutate { $0 = false }
        secondActive.mutate { $0 = true }
        a.record("[CTX] retired", channel: .agent)
        b.record("[REQ] POST bodyBytes=30")
        b.record("[CTX] second", channel: .agent)
        #expect(firstSSE.value.count == 1 && firstAgent.value.count == 1)
        #expect(secondSSE.value == ["[REQ] POST bodyBytes=30"])
        #expect(secondAgent.value == ["[CTX] second"])
    }

    @Test("A single explicit recorder remains compatible and the disabled fixture never consults global settings")
    func compatibleSingleRecorder() {
        let lines = SendableBox<[String]>([])
        let sink = StreamDiagnostics.Sink(isEnabled: { true }, log: { line in lines.mutate { $0.append(line) } })
        sink.record("SSE")
        sink.record("agent", channel: .agent)
        #expect(lines.value == ["SSE", "agent"])
        let disabled = StreamDiagnostics.Sink.disabled
        #expect(!disabled.isEnabled())
        disabled.record("no file")
        disabled.record("no file", channel: .agent)
        #expect(lines.value == ["SSE", "agent"])
    }
}
