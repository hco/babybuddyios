import SwiftUI

/// Colours and wording shared by the watch app and its complications. The activity colours are
/// the iPhone app's dark-mode ones, so a feeding is the same green on both.
enum WatchTheme {
    static let feeding = Color(red: 0x6C / 255, green: 0xC1 / 255, blue: 0x91 / 255)
    static let change = Color(red: 0xC9 / 255, green: 0xAF / 255, blue: 0x83 / 255)
    static let sleep = Color(red: 0x9A / 255, green: 0xA8 / 255, blue: 0xE0 / 255)
    static let tummy = Color(red: 0xE3 / 255, green: 0xA5 / 255, blue: 0x5C / 255)
    static let pumping = Color(red: 0x5F / 255, green: 0xC6 / 255, blue: 0xDA / 255)
    static let brand = Color(red: 0x37 / 255, green: 0xAB / 255, blue: 0xE9 / 255)
    static let left = Color(red: 0xE8 / 255, green: 0x9A / 255, blue: 0xC7 / 255)
    static let right = Color(red: 0x8F / 255, green: 0xB8 / 255, blue: 0xF0 / 255)
    static let danger = Color(red: 0xE0 / 255, green: 0x72 / 255, blue: 0x7D / 255)

    static func color(for side: BreastSide) -> Color { side == .left ? left : right }

    static func color(for activity: WatchTimerActivity?) -> Color {
        switch activity {
        case .feeding: return feeding
        case .sleep: return sleep
        case .tummyTime: return tummy
        case .pumping: return pumping
        case nil: return brand
        }
    }

    static func symbol(for activity: WatchTimerActivity?) -> String {
        switch activity {
        case .feeding: return "drop.fill"
        case .sleep: return "moon.fill"
        case .tummyTime: return "figure.and.child.holdinghands"
        case .pumping: return "waveform.path"
        case nil: return "timer"
        }
    }
}

enum WatchFormat {
    /// "2 hr, 10 min" style, at most two units, in the watch's language. "Just now" under a minute.
    static func age(since date: Date, now: Date = .now) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return String(localized: "just now") }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
        formatter.maximumUnitCount = 2
        let text = formatter.string(from: seconds) ?? ""
        return String(localized: "\(text) ago")
    }

    /// "2:10" (hours and minutes) for the small complications. "0:05" for five minutes.
    static func compactAge(since date: Date, now: Date = .now) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes >= 100 * 60 { return String(localized: "\(minutes / 1440)d") }
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    /// "14 min", rounded to the nearest minute, "<1 min" below one.
    static func minutes(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded())
        if minutes < 1 { return String(localized: "<1 min") }
        return String(localized: "\(minutes) min")
    }

    static func sideName(_ side: BreastSide) -> String {
        side == .left ? String(localized: "Left") : String(localized: "Right")
    }

    /// "L" / "R".
    static func sideLetter(_ side: BreastSide) -> String {
        side == .left ? String(localized: "L", comment: "Left breast, one letter")
            : String(localized: "R", comment: "Right breast, one letter")
    }

    static func methodName(_ method: WatchFeedingMethod?) -> String? {
        switch method {
        case .leftBreast: return String(localized: "Left")
        case .rightBreast: return String(localized: "Right")
        case .bothBreasts: return String(localized: "Both sides")
        case .bottle: return String(localized: "Bottle")
        case nil: return nil
        }
    }

    static func diaperName(wet: Bool, solid: Bool) -> String {
        switch (wet, solid) {
        case (true, true): return String(localized: "Wet + solid")
        case (false, true): return String(localized: "Solid")
        default: return String(localized: "Wet")
        }
    }

    static func timerName(_ timer: TimerSummary) -> String {
        switch timer.activity {
        case .feeding: return String(localized: "Feeding")
        case .sleep: return String(localized: "Sleep")
        case .tummyTime: return String(localized: "Tummy time")
        case .pumping: return String(localized: "Pumping")
        case nil: return timer.name
        }
    }

    /// The feeding's notes when it used both sides: "Left 8 min, right 6 min", first side first.
    static func sideNotes(_ session: BreastfeedingSession, until end: Date) -> String? {
        guard session.method(until: end) == .bothBreasts else { return nil }
        let minutes = session.minutes(until: end)
        let first = session.side(at: session.start)
        let second = first.other
        return String(localized: "\(sideName(first)) \(minutes[first] ?? 0) min, \(sideName(second)) \(minutes[second] ?? 0) min")
    }
}
