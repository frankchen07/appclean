import Foundation
import Testing
@testable import AppCleanCore

@Suite struct ModelsTests {
    @Test func safetyDecisionEncodesFlat() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(SafetyDecision.approved), as: UTF8.self) == #"{"status":"approved"}"#)
        #expect(String(decoding: try encoder.encode(SafetyDecision.blocked("why")), as: UTF8.self) == #"{"reason":"why","status":"blocked"}"#)
        let decoded = try JSONDecoder().decode(SafetyDecision.self, from: Data(#"{"status":"blocked","reason":"why"}"#.utf8))
        #expect(decoded == .blocked("why"))
    }
}
