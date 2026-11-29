import SwiftUI
import SwiftData
import BackgroundTasks
import WidgetKit
import UserNotifications

@main
struct BabyBuddyApp: App {
    @State private var session: AppSession
    @State private var sync: SyncEngine
    @State private var purchases: PurchaseManager
    @State private var lock = AppLockManager()
    @State private var router: DeepLinkRouter
    @State private var liveActivity: LiveActivityManager
    @State private var icons = AppIconManager()
    @Environment(\.scenePhase) private var scenePhase
    private let container: ModelContainer
    private let timerAlerts: TimerAlertDelegate
    /// The Apple Watch link. Started in `init` so a message from the watch that launches the app
    /// in the background is received.
    private let watch: PhoneWatchConnector

    private static let refreshTaskID = "com.kurtisguy.BabyBuddy.sync"

    /// Whether this process is running the unit-test suite rather than serving a customer.
    ///
    /// `BabyBuddyTests` is hosted *in* the app (`TEST_HOST`), so this initializer runs before the
    /// tests do. Left unguarded, a plain `xcodebuild test` stamps a first launch and counts every
    /// record the persistence tests create into the real support-nudge counters — leaving any
    /// simulator that has run the suite with a pre-aged, pre-counted install that can't be used to
    /// check the day-7 / 10-entry gate by hand. ``PurchaseManagerTests`` guards its own defaults the
    /// same way, by save-and-restore; automatic wiring has no test to do that from.
    ///
    /// XCTest is never loaded into a release build, so this is always `false` in the shipped app.
    private static var isHostingTests: Bool {
        NSClassFromString("XCTestCase") != nil
    }

    init() {
        let container = LocalStore.makeContainer()
        #if DEBUG
        // `BB_UITEST`: wipe to a clean install before anything below reads defaults or the store.
        DemoData.resetForUITests(container.mainContext)
        FeedbackSession.resetForUITests()
        #endif
        if !Self.isHostingTests {
            // Stamped before any Dashboard can ask whether a support nudge is due — every time-based
            // rule in the policy hangs off it.
            SupportNudgeStore.shared.registerFirstLaunch()
            // Count records logged in the app, which is the nudge policy's usage gate. See the hook's
            // documentation for why `LocalRepository` doesn't reach for the store directly.
            LocalRepository.didLogActivity = { entity in
                SupportNudgeStore.shared.recordLoggedEntry()
                if UndoToastCenter.isEnabled { UndoToastCenter.shared.show(entity) }
            }
        }
        let router = DeepLinkRouter()
        _router = State(initialValue: router)
        OpenTimerIntent.didRequestOpen = { router.openPendingTimer() }
        timerAlerts = TimerAlertDelegate(router: router)
        UNUserNotificationCenter.current().delegate = timerAlerts
        let session = AppSession(context: container.mainContext)
        let purchases = PurchaseManager()
        self.container = container
        let sync = SyncEngine(session: session, context: container.mainContext)
        let liveActivity = LiveActivityManager()
        _session = State(initialValue: session)
        _sync = State(initialValue: sync)
        _purchases = State(initialValue: purchases)
        _liveActivity = State(initialValue: liveActivity)

        let watch = PhoneWatchConnector(container: container)
        watch.isSignedIn = { session.isAuthenticated }
        watch.credentials = {
            // Demo data has no server behind it.
            guard !session.isDemo, let config = session.config, let server = AppSession.cachedServer else { return nil }
            return WatchCredentials(server: server, baseURL: config.baseURL, token: config.token,
                                    headers: config.headers.map { .init(name: $0.name, value: $0.value) })
        }
        watch.afterChange = {
            if session.isAuthenticated { await sync.sync() }
            await liveActivity.reconcile()
            WidgetCenter.shared.reloadAllTimelines()
        }
        self.watch = watch
        if #available(iOS 18, *) {
            // Anything saved on the iPhone (an entry, a sync) reaches the watch a second later.
            NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { watch.schedulePush() }
            }
        } else {
            // iOS 17 has no save notification. An entry logged here reaches the watch at once; a
            // timer started or stopped here waits for the next sync or for the app to go to the
            // background.
            let previous = LocalRepository.didLogActivity
            LocalRepository.didLogActivity = { entity in
                previous?(entity)
                watch.schedulePush()
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(sync)
                .environment(purchases)
                .environment(lock)
                .environment(router)
                .environment(liveActivity)
                .environment(icons)
                .modelContainer(container)
                .onOpenURL { router.handle($0) }
                // Signing out clears the cache the banner is drawn from — reconcile so a timer's
                // Live Activity doesn't outlive the data behind it.
                .onChange(of: session.isAuthenticated) { _, _ in
                    Task { await liveActivity.reconcile() }
                    watch.pushSnapshot()
                }
                .onChange(of: sync.lastSyncDate) { _, _ in watch.pushSnapshot() }
        }
        // Analytics and purchases start once a scene is in the foreground, not in `init`. A
        // background-refresh launch runs `init` too, and the SDK would count it as a session.
        // Starting on `.inactive` rather than `.active` matters: the first screen appears in
        // between, and a launch-time signal such as `WhatsNew.shown` would be lost. Purchases
        // follow analytics so RevenueCat gets the TelemetryDeck identity. Repeat calls do nothing.
        // Unit tests host the app, and starting RevenueCat there registers a new anonymous sandbox
        // customer on every fresh simulator, so a test host never starts purchases.
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase != .background else { return }
            Analytics.start()
            if !Self.isHostingTests {
                purchases.start()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                lock.willEnterForeground()
                router.openPendingTimer() // a running Quick start tile's OpenTimerIntent
                if session.isAuthenticated && !lock.isLocked { Task { await sync.sync() } }
                // Sync the Live Activity to the current running timer — covers timers started or
                // stopped from the widget/Siri, whose extension-process intents can't touch it.
                Task { await liveActivity.reconcile() }
                // Opening the app is what the watch asks for while it has nothing to show.
                watch.pushSnapshot()
            case .background:
                lock.didEnterBackground()
                scheduleBackgroundSync()
                WidgetCenter.shared.reloadAllTimelines() // reflect in-app timer changes on the widgets
                watch.pushSnapshot()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(Self.refreshTaskID)) {
            await sync.sync()
            await MainActor.run { scheduleBackgroundSync() }
        }
    }

    private func scheduleBackgroundSync() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
