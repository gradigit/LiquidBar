import Testing
@testable import LiquidBar

@Suite("Display Reconfiguration Gate")
struct DisplayReconfigurationGateTests {
    @Test func beginEventImmediatelySuppressesWindowAdjustment() {
        let gate = DisplayReconfigurationGate()

        gate.noteDisplayChange(now: 100, duration: 30)

        #expect(gate.isSuppressed(now: 100))
        #expect(gate.isSuppressed(now: 129.999))
        #expect(!gate.isSuppressed(now: 130))
    }

    @Test func repeatedBeginEventExtendsSuppression() {
        let gate = DisplayReconfigurationGate()

        gate.noteDisplayChange(now: 100, duration: 30)
        gate.noteDisplayChange(now: 120, duration: 30)

        #expect(gate.isSuppressed(now: 149.999))
        #expect(!gate.isSuppressed(now: 150))
    }
}
