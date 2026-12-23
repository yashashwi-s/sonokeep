import Foundation

public extension Calendar {
    /// The Gregorian calendar with this device's language and time zone. Release years are Gregorian, so listening years are too,
    /// also on a device set to the Buddhist calendar (the default in Thailand, year 2569) or the Japanese one (year 8).
    static var gregorianHere: Calendar {
        let current = Calendar.current
        guard current.identifier != .gregorian else { return current }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        calendar.timeZone = current.timeZone
        calendar.firstWeekday = current.firstWeekday
        return calendar
    }
}

public extension DateFormatter {
    /// Day and short month the way this device writes them: "23 Dec", "Dec 23", "23. Dez.", "12月23日".
    static func dayAndMonth(timeZone: TimeZone = .current) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = .gregorianHere
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("ddMMM")
        return formatter
    }
}
