import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Verification verdict parsing")
struct ExpectedTaskVerificationLogicTests {

    @Test("a PASS verdict opens the gate")
    func pass() {
        #expect(ExpectedTaskVerificationLogic.verdict(from: "Checked. VERDICT: PASS") == .pass)
    }

    @Test("a FAIL verdict carries the reason")
    func fail() {
        #expect(ExpectedTaskVerificationLogic.verdict(
            from: "VERDICT: FAIL: wrong file") == .fail("wrong file"))
    }

    @Test("the last verdict wins (earlier ones may be quotes)")
    func lastVerdictWins() {
        let text = "The executor said VERDICT: PASS but that was self-reported.\nVERDICT: FAIL: not verified"
        #expect(ExpectedTaskVerificationLogic.verdict(from: text) == .fail("not verified"))
    }

    @Test("a quoted verdict inside the verdict line does not override the real one (F-ET-12/F-GO-9)")
    func quotedVerdictInSameLine() {
        #expect(ExpectedTaskVerificationLogic.verdict(
            from: "VERDICT: FAIL: the claim 'VERDICT: PASS' is unsupported")
            == .fail("the claim 'VERDICT: PASS' is unsupported"))
    }

    @Test("no verdict or garbage is a failure, never a pass")
    func neverPassOnGarbage() {
        #expect(ExpectedTaskVerificationLogic.verdict(from: "looks fine to me")
            == .fail("no verdict in the verifier answer"))
        if case .fail = ExpectedTaskVerificationLogic.verdict(from: "VERDICT: maybe") {
            // expected
        } else {
            Issue.record("an unparsed verdict must fail")
        }
    }

    @Test("expanding uppercase before the marker does not shift or trap (F-ET-11)")
    func expandingUppercaseBeforeMarker() {
        #expect(ExpectedTaskVerificationLogic.verdict(from: "ßß ﬁ VERDICT: PASS") == .pass)
        #expect(ExpectedTaskVerificationLogic.verdict(from: "İ VERDICT: FAIL: kein Test") == .fail("kein Test"))
        #expect(ExpectedTaskVerificationLogic.verdict(from: "ß VERDICT:") == .fail("unparsed verdict: "))
    }
}
