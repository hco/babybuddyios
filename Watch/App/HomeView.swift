import SwiftUI

/// The one screen most taps start from: what's running, then Breastfeed and Diaper, each with
/// how long ago it last happened.
struct HomeView: View {
    @Environment(WatchStore.self) private var store
    @Environment(WatchRouter.self) private var router

    var body: some View {
        Group {
            if let child = store.child {
                content(child)
            } else {
                EmptyStateView()
            }
        }
        .navigationTitle(store.child?.name ?? String(localized: "Baby Buddy"))
        .toolbar {
            if store.children.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { router.path.append(.children) } label: {
                        Image(systemName: "person.2.fill")
                    }
                    .accessibilityLabel("Switch child")
                }
            }
        }
    }

    private func content(_ child: WatchChildState) -> some View {
        TimelineView(.everyMinute) { context in
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(child.timers) { timer in
                        RunningTimerCard(timer: timer, session: store.session(for: timer.id)) {
                            router.path.append(timer.activity == .feeding ? .feeding(timer.id) : .timer(timer.id))
                        }
                    }
                    if child.feedingTimer == nil {
                        ActionTile(title: "Breastfeed", glyph: "glyph_feeding", tint: WatchTheme.feeding,
                                   detail: feedingDetail(child, now: context.date)) {
                            router.path.append(.feedingStart)
                        }
                    }
                    ActionTile(title: "Diaper", glyph: "glyph_change", tint: WatchTheme.change,
                               detail: changeDetail(child, now: context.date)) {
                        router.path.append(.diaper)
                    }
                    StatusFooter(now: context.date)
                }
            }
        }
    }

    private func feedingDetail(_ child: WatchChildState, now: Date) -> String {
        guard let last = child.lastFeeding else { return String(localized: "Nothing logged yet") }
        let age = WatchFormat.age(since: last.end, now: now)
        if let side = store.lastSide { return "\(WatchFormat.sideName(side)) · \(age)" }
        if let method = WatchFormat.methodName(last.feedingMethod) { return "\(method) · \(age)" }
        return age
    }

    private func changeDetail(_ child: WatchChildState, now: Date) -> String {
        guard let last = child.lastChange else { return String(localized: "Nothing logged yet") }
        return "\(WatchFormat.diaperName(wet: last.wet, solid: last.solid)) · \(WatchFormat.age(since: last.time, now: now))"
    }
}

/// A running timer, big enough to read at arm's length.
struct RunningTimerCard: View {
    let timer: TimerSummary
    let session: BreastfeedingSession?
    let action: () -> Void

    var body: some View {
        let tint = WatchTheme.color(for: timer.activity)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: WatchTheme.symbol(for: timer.activity))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(WatchFormat.timerName(timer)).font(.headline)
                    Spacer(minLength: 0)
                    if let session {
                        Text(WatchFormat.sideLetter(session.currentSide))
                            .font(.headline.bold())
                            .foregroundStyle(Color.black)
                            .frame(width: 26, height: 26)
                            .background(WatchTheme.color(for: session.currentSide), in: Circle())
                            .accessibilityLabel(WatchFormat.sideName(session.currentSide))
                    }
                }
                Text(timer.start, style: .timer)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.22), in: RoundedRectangle(cornerRadius: WatchTheme.tileRadius))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Whether the iPhone has everything: entries still on the watch, signed out, or when it last synced.
struct StatusFooter: View {
    @Environment(WatchStore.self) private var store
    let now: Date

    var body: some View {
        Group {
            if store.pendingCount > 0 {
                Label(String(localized: "\(store.pendingCount) entries waiting for iPhone"),
                      systemImage: "arrow.triangle.2.circlepath")
            } else if !store.isSignedIn {
                Label("Not signed in on iPhone", systemImage: "exclamationmark.triangle")
            } else if let synced = store.state.snapshot?.lastServerSync {
                Label(String(localized: "Synced \(WatchFormat.age(since: synced, now: now))"),
                      systemImage: "checkmark.icloud")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }
}

struct EmptyStateView: View {
    @Environment(WatchStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "iphone")
                    .font(.system(size: 32))
                    .foregroundStyle(WatchTheme.brand)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                if !store.hasSnapshot {
                    // Right after a first install WatchConnectivity can stay silent; asking again
                    // queues a fresh request, and a restart of the watch clears what's stuck.
                    Button("Try Again") { store.connector?.flush() }
                        .buttonStyle(.bordered)
                        .tint(WatchTheme.brand)
                    Text("Still nothing? Restart your Apple Watch.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    private var message: LocalizedStringKey {
        if !store.hasSnapshot {
            return "Open Baby Buddy on your iPhone. Your children appear here once it's signed in."
        }
        if !store.isSignedIn { return "Sign in to Baby Buddy on your iPhone." }
        return "Add a child in Baby Buddy on your iPhone."
    }
}

struct ChildPickerView: View {
    @Environment(WatchStore.self) private var store
    @Environment(WatchRouter.self) private var router

    var body: some View {
        List(store.children) { child in
            Button {
                store.select(childID: child.id)
                router.pop()
            } label: {
                HStack {
                    Text(child.name)
                    Spacer()
                    if child.id == store.child?.id {
                        Image(systemName: "checkmark").foregroundStyle(WatchTheme.brand)
                    }
                }
            }
        }
        .navigationTitle("Child")
    }
}
