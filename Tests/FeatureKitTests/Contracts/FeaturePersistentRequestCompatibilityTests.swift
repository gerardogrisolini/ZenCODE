//
//  FeaturePersistentRequestCompatibilityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Testing

@Suite
struct FeaturePersistentRequestCompatibilityTests {
    @Test
    func legacyInvokeFrameIsUnchanged() throws {
        let wire = #"{"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","operation":"invoke","toolName":"sample.run","inputData":"e30="}"#
        let bytes = Data(wire.utf8)
        let request = try JSONDecoder().decode(FeaturePersistentRequest.self, from: bytes)
        #expect(request.hostGatedToolName == nil)
        #expect(request.inputData == Data("{}".utf8))
        let reencoded = try JSONEncoder().encode(request)
        let original = try #require(JSONSerialization.jsonObject(with: bytes) as? NSDictionary)
        let roundTrip = try #require(JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
        #expect(original == roundTrip)
    }
}
