import SwiftUI

@main
struct BabyBuddyWatchApp: App {
    @State private var store: WatchStore
    @State private var router = WatchRouter()
    private let connector: WatchConnector
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store = WatchStore()
        _store = State(initialValue: store)
        connector = WatchConnector(store: store)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(router)
                // A complication's tap opens the screen it stands for.
                .onOpenURL { router.open($0, store: store) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { connector.flush() }
        }
        // The iPhone's snapshot can arrive while the app isn't running; take it so the
        // complications show it.
        .backgroundTask(.watchConnectivity) {
            await connector.waitForPendingContent()
        }
    }
}

enum WatchRoute: Hashable {
    case diaper
    case feedingStart
    case feeding(UUID)
    case finishFeeding(UUID)
    case timer(UUID)
    case children
    case feedingHistory
}

@MainActor
@Observable
final class WatchRouter {
    var path: [WatchRoute] = []

    /// `babybuddy-watch://diaper`, `…://feeding`, anything else opens Home.
    func open(_ url: URL, store: WatchStore) {
        switch url.host {
        case "diaper": path = [.diaper]
        case "feeding": path = [feedingRoute(store)]
        default: path = []
        }
    }

    /// The running feeding if there is one, else the side picker.
    func feedingRoute(_ store: WatchStore) -> WatchRoute {
        store.child?.feedingTimer.map { .feeding($0.id) } ?? .feedingStart
    }

    /// Swap the current screen for `route`, so Back skips the one just used.
    func replaceTop(with route: WatchRoute) {
        if path.isEmpty { path = [route] } else { path[path.count - 1] = route }
    }

    func pop() {
        if !path.isEmpty { path.removeLast() }
    }

    func popToRoot() { path = [] }
}

struct RootView: View {
    @Environment(WatchRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            HomeView()
                .navigationDestination(for: WatchRoute.self) { route in
                    switch route {
                    case .diaper: DiaperView()
                    case .feedingStart: FeedingStartView()
                    case .feeding(let id): FeedingView(timerID: id)
                    case .finishFeeding(let id): FeedingFinishView(timerID: id)
                    case .timer(let id): TimerView(timerID: id)
                    case .children: ChildPickerView()
                    case .feedingHistory: FeedingHistoryView()
                    }
                }
        }
    }
}
