//
//  LocalFeatureToolsRegistryContractTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
import FeatureKit
import LocalToolsSupport

@Suite
struct LocalFeatureToolsRegistryContractTests {
    @Test
    func publicToolGroupsExposeTheExpectedTools() {
        #expect(LocalFeatureTools.fileTools().map(\.descriptor.name) == [
            "local.pwd", "local.ls", "local.read", "local.multiRead",
            "local.inspect", "local.write", "local.replace", "local.edit",
            "local.multiEdit", "local.append", "local.mkdir", "local.delete",
            "local.move", "local.applyPatch"
        ])
        #expect(LocalFeatureTools.searchTools().map(\.descriptor.name) == [
            "search.glob", "search.grep", "search.locate"
        ])
        #expect(LocalFeatureTools.textTools().map(\.descriptor.name) == [
            "text.head", "text.tail", "text.sort", "text.wc"
        ])
    }

    @Test
    func fileToolAccessPartitionsAreExplicitAndLossless() {
        let expectedReadOnly = [
            "local.pwd", "local.ls", "local.read", "local.multiRead", "local.inspect"
        ]
        let expectedMutating = [
            "local.write", "local.replace", "local.edit", "local.multiEdit",
            "local.append", "local.mkdir", "local.delete", "local.move", "local.applyPatch"
        ]

        #expect(LocalFeatureTools.readOnlyFileTools().map(\.descriptor.name) == expectedReadOnly)
        #expect(LocalFeatureTools.mutatingFileTools().map(\.descriptor.name) == expectedMutating)
        #expect(
            LocalFeatureTools.fileTools().map(\.descriptor.name)
                == expectedReadOnly + expectedMutating
        )
    }


}
