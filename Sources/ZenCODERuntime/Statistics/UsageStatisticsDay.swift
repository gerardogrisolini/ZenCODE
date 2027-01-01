//
//  UsageStatisticsDay.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

/// The one place that spells the dates of the usage statistics: the local day `yyyy-MM-dd` and
/// the month `yyyy-MM` of a file name.
///
/// Built from calendar components with plain zero padding: no formatter, no locale. Pass
/// ``UsageStatisticsRecorder/dayCalendar`` so that writers and readers agree on the day of an instant.
public enum UsageStatisticsDay {
    /// `yyyy-MM-dd` of `date` in `calendar`.
    public static func string(of date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return string(year: components.year ?? 0, month: components.month ?? 0, day: components.day ?? 0)
    }

    /// `yyyy-MM-dd` of the given date components.
    public static func string(year: Int, month: Int, day: Int) -> String {
        "\(Self.month(year: year, month: month))-\(zeroPadded(day, width: 2))"
    }

    /// `yyyy-MM` of `date` in `calendar`.
    public static func month(of date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return month(year: components.year ?? 0, month: components.month ?? 0)
    }

    /// `yyyy-MM` of the given year and month.
    public static func month(year: Int, month: Int) -> String {
        "\(zeroPadded(year, width: 4))-\(zeroPadded(month, width: 2))"
    }

    /// `yyyy-MM` of a `yyyy-MM-dd` day.
    static func month(ofDay day: String) -> String { String(day.prefix(7)) }

    /// `value` with at least `width` digits; a negative value reads as 0.
    private static func zeroPadded(_ value: Int, width: Int) -> String {
        let digits = String(max(value, 0))
        return String(repeating: "0", count: max(width - digits.count, 0)) + digits
    }
}
