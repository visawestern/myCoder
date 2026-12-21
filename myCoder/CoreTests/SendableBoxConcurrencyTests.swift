import Testing
import MyCoderTestSupport

@Suite("Checked sendability of the test value box")
struct SendableBoxConcurrencyTests {
    @Test func concurrentUpdatesReturnEveryDistinctReservationExactlyOnce() async {
        let box = SendableBox(0)
        let recorded = await withTaskGroup(of: [Int].self) { group in
            for _ in 0..<64 {
                group.addTask {
                    (0..<16).map { _ in
                        box.update { count in
                            let previous = count
                            count += 1
                            return previous
                        }
                    }
                }
            }
            var values: [Int] = []
            for await batch in group {
                values.append(contentsOf: batch)
            }
            return values
        }
        #expect(recorded.sorted() == Array(0..<1024))
        #expect(box.value == 1024)
    }

    @Test func replacementAndMutationKeepPreviousValueSnapshotsIndependent() {
        let box = SendableBox([1])
        let previous = box.value
        box.mutate { $0.append(2) }
        #expect(box.value == [1, 2])
        #expect(previous == [1])
        box.set([3])
        #expect(box.value == [3])
    }
}
