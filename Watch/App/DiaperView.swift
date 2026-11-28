import SwiftUI

/// Three buttons, one tap each: the change is logged the moment a type is tapped. Undo stands in
/// for a confirmation step. The time defaults to now and can be set back first.
struct DiaperView: View {
    @Environment(WatchStore.self) private var store
    @Environment(WatchRouter.self) private var router
    @State private var minutesAgo = 0
    @State private var pickingTime = false
    @State private var saved: Saved?

    private struct Saved: Equatable {
        let recordID: UUID
        let title: String
        let detail: String
    }

    var body: some View {
        if let saved {
            SavedView(title: saved.title, detail: saved.detail, undo: {
                store.undo(recordID: saved.recordID)
                Haptics.click()
                router.popToRoot()
            }, done: { router.popToRoot() })
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    Button { pickingTime = true } label: {
                        Label(timeLabel, systemImage: "clock")
                            .font(.footnote)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Changes when the diaper was changed")

                    DiaperButton(title: "Wet", symbols: ["drop.fill"], tint: WatchTheme.right) {
                        log(wet: true, solid: false)
                    }
                    DiaperButton(title: "Solid", symbols: ["circle.fill"], tint: WatchTheme.change) {
                        log(wet: false, solid: true)
                    }
                    DiaperButton(title: "Wet + solid", symbols: ["drop.fill", "circle.fill"],
                                 tint: WatchTheme.tummy) {
                        log(wet: true, solid: true)
                    }
                }
            }
            .navigationTitle("Diaper")
            .sheet(isPresented: $pickingTime) {
                MinutesAgoPicker(minutesAgo: $minutesAgo)
            }
        }
    }

    private var timeLabel: String {
        minutesAgo == 0 ? String(localized: "Now") : String(localized: "\(minutesAgo) min ago")
    }

    private func log(wet: Bool, solid: Bool) {
        let time = Date.now.addingTimeInterval(TimeInterval(-minutesAgo * 60))
        guard let recordID = store.logChange(wet: wet, solid: solid, at: time) else { return }
        Haptics.success()
        saved = Saved(recordID: recordID,
                      title: WatchFormat.diaperName(wet: wet, solid: solid),
                      detail: minutesAgo == 0 ? String(localized: "Saved") : String(localized: "Logged \(minutesAgo) min ago"))
    }
}

private struct DiaperButton: View {
    let title: LocalizedStringKey
    let symbols: [String]
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(symbols, id: \.self) { Image(systemName: $0) }
                }
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 40)
                .accessibilityHidden(true)
                Text(title).font(.title3.weight(.semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(tint.opacity(0.22), in: RoundedRectangle(cornerRadius: WatchTheme.tileRadius))
        }
        .buttonStyle(PressableStyle())
    }
}

/// When the change happened, for one logged after the fact.
private struct MinutesAgoPicker: View {
    @Binding var minutesAgo: Int
    @Environment(\.dismiss) private var dismiss

    private let options = [0, 5, 10, 15, 20, 30, 45, 60, 90, 120]

    var body: some View {
        List(options, id: \.self) { minutes in
            Button {
                minutesAgo = minutes
                dismiss()
            } label: {
                HStack {
                    Text(minutes == 0 ? String(localized: "Now") : String(localized: "\(minutes) min ago"))
                    Spacer()
                    if minutes == minutesAgo {
                        Image(systemName: "checkmark").foregroundStyle(WatchTheme.brand)
                    }
                }
            }
        }
        .navigationTitle("When?")
    }
}
