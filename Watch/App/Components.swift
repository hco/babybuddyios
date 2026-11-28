import SwiftUI

/// A large tappable row: icon, title, one line of detail. Sized for a thumb in the dark.
struct ActionTile: View {
    let title: LocalizedStringKey
    let glyph: String
    let tint: Color
    var detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(glyph)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if let detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(tint.opacity(0.22), in: RoundedRectangle(cornerRadius: WatchTheme.tileRadius))
        }
        .buttonStyle(PressableStyle())
    }
}

/// A full-width button filled with `tint`, for the one action a screen is about.
struct BigButton: View {
    let title: LocalizedStringKey
    var systemImage: String?
    let tint: Color
    var prominent = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
                Text(title).lineLimit(1).minimumScaleFactor(0.7)
            }
            .font(.headline)
            .foregroundStyle(prominent ? Color.black : tint)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(prominent ? tint : tint.opacity(0.22), in: RoundedRectangle(cornerRadius: WatchTheme.buttonRadius))
        }
        .buttonStyle(PressableStyle())
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The confirmation after a save: a check, what was saved, optionally Undo. Goes back on its own.
struct SavedView: View {
    let title: String
    var detail: String?
    var undo: (() -> Void)?
    let done: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(WatchTheme.feeding)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let undo {
                Button("Undo", action: undo)
                    .buttonStyle(.bordered)
            }
        }
        .navigationBarBackButtonHidden()
        .task {
            try? await Task.sleep(for: .seconds(undo == nil ? 2 : 4))
            guard !Task.isCancelled else { return }
            done()
        }
    }
}

/// Pick a time by turning the Digital Crown, a minute per step, or with − and +.
struct TimeAdjustView: View {
    let title: LocalizedStringKey
    let original: Date
    let range: ClosedRange<Date>
    let onDone: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var offset: Double = 0

    private var lowest: Double { min(0, range.lowerBound.timeIntervalSince(original) / 60).rounded(.up) }
    private var highest: Double { max(0, range.upperBound.timeIntervalSince(original) / 60).rounded(.down) }
    private var date: Date { original.addingTimeInterval(offset * 60) }

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Button { step(-1) } label: { Image(systemName: "minus") }
                    .frame(width: 40)
                    .accessibilityLabel("One minute earlier")
                Text(date, style: .time)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
                Button { step(1) } label: { Image(systemName: "plus") }
                    .frame(width: 40)
                    .accessibilityLabel("One minute later")
            }
            Text(offsetLabel).font(.footnote).foregroundStyle(.secondary)
            BigButton(title: "Done", tint: WatchTheme.brand) {
                onDone(date)
                dismiss()
            }
        }
        .focusable()
        .digitalCrownRotation($offset, from: lowest, through: highest, by: 1,
                              sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
    }

    private var offsetLabel: String {
        let minutes = Int(offset.rounded())
        if minutes == 0 { return String(localized: "Turn the crown") }
        return minutes < 0 ? String(localized: "\(-minutes) min earlier") : String(localized: "\(minutes) min later")
    }

    private func step(_ delta: Double) {
        offset = min(highest, max(lowest, offset.rounded() + delta))
        Haptics.click()
    }
}

/// Shown when a timer this screen was for has ended elsewhere.
struct TimerEndedView: View {
    @Environment(WatchRouter.self) private var router

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("This timer has ended.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Button("Home") { router.popToRoot() }
        }
    }
}

extension View {
    /// The Apple Watch double tap (watchOS 11) triggers this button.
    @ViewBuilder
    func primaryHandGesture() -> some View {
        if #available(watchOS 11.0, *) {
            handGestureShortcut(.primaryAction)
        } else {
            self
        }
    }
}
