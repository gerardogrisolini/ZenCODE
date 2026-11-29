//
//  ZenAppLauncherArgumentsTests.swift
//  ZenApp
//
//  The arguments the launcher hands to the runtime, and the failure a window
//  shows when one of them has no value.
//

import Foundation
import Testing
import ZenAppSession

@testable import ZenCODEApp

@Suite("Launcher arguments")
@MainActor
struct ZenAppLauncherArgumentsTests {


    @Test("the folder chosen is the working directory of the launch")
    func theChosenWorkspace() {
        let folder = URL(fileURLWithPath: "/tmp/project/../site", isDirectory: true)
        #expect(ZenAppLauncher.arguments(["ZenCODE", "--agent", "Developer"], workspace: folder) == [
            "ZenCODE", "--agent", "Developer", "--working-directory", "/tmp/site"
        ])
    }
}
