import SwiftUI

/// Colours and wording shared by the watch app and its complications. The activity colours are
/// the iPhone app's dark-mode ones from `ActivityPalette`, so a feeding is the same green on both;
/// the watch is always dark. Only the two breast sides are the watch's own.
enum WatchTheme {
    static let feeding = Color(watchHex: ActivityPalette.feeding.dark)
    static let change = Color(watchHex: ActivityPalette.change.dark)
    static let sleep = Color(watchHex: ActivityPalette.sleep.dark)
    static let tummy = Color(watchHex: ActivityPalette.tummy.dark)
    static let pumping = Color(watchHex: ActivityPalette.pumping.dark)
    static let brand = Color(watchHex: ActivityPalette.brand.dark)
    static let danger = Color(watchHex: ActivityPalette.danger.dark)
    static let left = Color(watchHex: "E89AC7")
    static let right = Color(watchHex: "8FB8F0")

    /// Corner radii, the iPhone's `BBRadius.tile` and `BBRadius.control`.
    static let tileRadius: CGFloat = 16
    static let buttonRadius: CGFloat = 13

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

    /// When a feeding in the history started: "14:20" today, "Sat 23:10" before.
    static func historyTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(.dateTime.hour().minute()) }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// The sides of a feeding in the history: "L 10 · R 8 min", "Left", "Both sides", "Bottle".
    static func historySides(_ feeding: FeedingSummary) -> String {
        if let left = feeding.leftMinutes, let right = feeding.rightMinutes {
            return String(localized: "\(sideLetter(.left)) \(left) · \(sideLetter(.right)) \(right) min")
        }
        return methodName(feeding.feedingMethod) ?? ""
    }

    /// "2 hours, 30 minutes after the previous feeding", for VoiceOver.
    static func gapDescription(from previous: Date, to date: Date) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute]
        let text = formatter.string(from: max(0, date.timeIntervalSince(previous))) ?? ""
        return String(localized: "\(text) after the previous feeding")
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

extension Color {
    /// A colour from `RRGGBB`.
    init(watchHex hex: String) {
        let value = UInt64(hex, radix: 16) ?? 0
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
