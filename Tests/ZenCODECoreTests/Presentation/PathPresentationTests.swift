//
//  PathPresentationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Testing
import ZenCODERuntime

/// The home abbreviation of the paths the terminal and the app show: the edges
/// of what counts as below the home.
@Suite
struct PathPresentationTests {
    @Test
    func aSiblingOfTheHomeIsNotBelowIt() {
        #expect(PathPresentation.abbreviatedHome("/Users/zen2/proj", homeDirectory: "/Users/zen") == "/Users/zen2/proj")
    }

    @Test
    func aTrailingSlashOfTheHomeIsIgnoredAndARootHomeAbbreviatesNothing() {
        #expect(PathPresentation.abbreviatedHome("/Users/zen/proj", homeDirectory: "/Users/zen/") == "~/proj")
        #expect(PathPresentation.abbreviatedHome("/Users/zen", homeDirectory: "/Users/zen/") == "~")
        #expect(PathPresentation.abbreviatedHome("/", homeDirectory: "/") == "/")
        #expect(PathPresentation.abbreviatedHome("/etc", homeDirectory: "/") == "/etc")
    }
}
