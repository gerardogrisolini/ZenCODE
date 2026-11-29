//
//  ZenCronScheduleTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Cron schedule")
struct ZenCronScheduleTests {

    @Test
    func validatedFieldsContainOnlyCrontabSafeCharacters() throws {
        let schedule = try ZenCronSchedule(parsing: " 1,2-4/2 \t 5 * 2\t 0 ")
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789*/,- ")
        #expect(schedule.rawValue.allSatisfy { allowed.contains($0) })
        #expect(!schedule.rawValue.contains("\n"))
        #expect(!schedule.rawValue.contains("\t"))
    }
}
