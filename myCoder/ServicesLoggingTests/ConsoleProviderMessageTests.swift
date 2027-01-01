import Testing
import MyCoderServicesLogging

struct ConsoleProviderMessageTests {
    @Test func extractsOnlyKnownProviderMessages() {
        #expect(ChatConsoleLog.providerMessage(in: #"{"error":{"message":"busy"},"detail":"fallback"}"#) == "busy")
        #expect(ChatConsoleLog.providerMessage(in: #"{"error":"offline","detail":"fallback"}"#) == "offline")
        #expect(ChatConsoleLog.providerMessage(in: #"{"detail":"quota"}"#) == "quota")
        for body in ["", "<html>bad gateway", "[]", #"{"error":{"message":7},"detail":false}"#] {
            #expect(ChatConsoleLog.providerMessage(in: body) == nil)
        }
    }

    @Test func truncatesAtCharacterBoundaryWithExactOmissionCount() {
        let full = String(repeating: "🧑🏽‍💻", count: ChatConsoleLog.maxLineLength)
        #expect(ChatConsoleLog.sanitize(full) == full)
        #expect(ChatConsoleLog.sanitize(full + "abc") == full + " …(+3)")
    }
}
