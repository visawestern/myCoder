import SwiftUI
import Testing
import MyCoderUI

@MainActor
@Suite("Passive settled user-scroll phase contract")
struct PassiveUserScrollSettledSignalTests {
    @Test("Only an actual user-driven phase ending at idle wakes; no second input")
    func userSettleEdge() {
        #expect(ChatScrollSystemSignals.shouldNotifyUserScrollSettled(from: .tracking, to: .idle))
        #expect(ChatScrollSystemSignals.shouldNotifyUserScrollSettled(from: .interacting, to: .idle))
        #expect(ChatScrollSystemSignals.shouldNotifyUserScrollSettled(from: .decelerating, to: .idle))
        #expect(!ChatScrollSystemSignals.shouldNotifyUserScrollSettled(from: .idle, to: .idle))
        #expect(!ChatScrollSystemSignals.shouldNotifyUserScrollSettled(from: .animating, to: .idle))
        #expect(!ChatScrollSystemSignals.shouldNotifyUserScrollSettled(from: .interacting, to: .decelerating))
    }
}
