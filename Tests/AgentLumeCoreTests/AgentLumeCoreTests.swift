import XCTest
@testable import AgentLumeCore

/// Thin XCTest adapter over the shared `TestSpec`, so `swift test` and the
/// swiftc verification runner assert exactly the same things.
final class AgentLumeCoreTests: XCTestCase {
    func testAllSpecs() throws {
        XCTAssertFalse(TestSpec.cases.isEmpty, "no test cases registered")
        for testCase in TestSpec.cases {
            let recorder = TestRecorder()
            do {
                try testCase.body(recorder)
            } catch {
                XCTFail("\(testCase.name) threw: \(error)")
                continue
            }
            if !recorder.failures.isEmpty {
                XCTFail("\(testCase.name):\n" + recorder.failures.joined(separator: "\n"))
            }
            XCTAssertGreaterThan(recorder.checks, 0, "\(testCase.name) asserted nothing")
        }
    }

    // Explicit per-area tests keep `swift test` output readable.
    func testHexParsing() throws {
        let recorder = TestRecorder()
        try TestSpec.cases.first { $0.name == "hexColorParsing" }?.body(recorder)
        XCTAssertEqual(recorder.failures, [])
    }

    func testHookRouting() throws {
        let recorder = TestRecorder()
        for name in ["antigravityHookRouting", "hermesHookRouting", "hookSpawnArguments"] {
            try TestSpec.cases.first { $0.name == name }?.body(recorder)
        }
        XCTAssertEqual(recorder.failures, [])
    }
}
