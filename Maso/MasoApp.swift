import SwiftUI

// Masso — 简单的健身记录 (iOS native port)
//
// 视觉语言:
//   - 深色优先, Spotify 风格
//   - 单一强调色 #1ED760 (绿)
//   - 大字号, 高对比, 单手可达
//   - 训练时优先, 营销第二
//
// 架构:
//   - SwiftUI + Observation (iOS 17+)
//   - SplashScreen → RootView, 中间用 .transition(.opacity) 平滑过渡
//   - 单根 RootView 持有系统 TabView, 切换 3 个主屏 (Today / Coach / Progress)
//   - TrainingSessionStore 是全局 ObservableObject, 训练状态独立于路由
//   - 数据层暂时用 in-memory mock (DataStore), 后续可接 SwiftData
@main
struct MasoApp: App {
    @UIApplicationDelegateAdaptor(HomeQuickActionAppDelegate.self) private var quickActionDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var session = TrainingSessionStore()
    // bootstrap() 优先从 PersistenceController (Documents/maso-data.json) 加载持久化数据.
    // 没有 → 走 mock 兜底 (seed 推荐 plan + sample sets). 同时把 mock 写一次文件, 下次有持久化.
    // 改自 .makeMock(): 之前每次启动都重置数据, 现在用户的 plans / sets / settings 都保留.
    // MASO_SHOWCASE_SEED=1 (仅截图流水线注入的 env) → 用 makeMock 演示数据 (跳过引导, 带计划+历史).
    // 生产无此 env, 永远走 bootstrap. 不持久化 mock (不调 save), 不污染真实数据文件.
    @State private var dataStore: DataStore = {
        #if DEBUG
        // Checked before bootstrap(). The test host process is created before any XCTest method.
        if ProcessInfo.processInfo.environment["MASO_COACH_CHAT_UI_TEST"] == "1"
            || ProcessInfo.processInfo.environment["MASO_COACH_SWAP_TEST"] == "1" {
            return DataStore(exercises: ExerciseLibrary.all, plans: [], sets: [], settings: UserSettings())
        }
        if ProcessInfo.processInfo.environment["MASO_FRESH_ONBOARDING_UI_TEST"] == "1" {
            var settings = UserSettings()
            settings.hasSeenWelcomePaywall = true // Exercise the real post-paywall startup without a StoreKit dependency.
            return DataStore(exercises: ExerciseLibrary.all, plans: [], sets: [], settings: settings)
        }
        #endif
        return ProcessInfo.processInfo.environment["MASO_SHOWCASE_SEED"] == "1"
            ? DataStore.makeMock() : DataStore.bootstrap()
    }()
    /// StoreKit 2 订阅管理器 — load products / listen transactions / 回写 DataStore entitlement.
    /// 在 .task 里 configure(), 注入 callback 让它把 entitlement 变化同步到 dataStore.settings.
    /// Nil only for the coach-swap test host, so this initializer does not run.
    @State private var subscriptions: SubscriptionManager? = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MASO_COACH_CHAT_UI_TEST"] == "1"
            || ProcessInfo.processInfo.environment["MASO_COACH_SWAP_TEST"] == "1" { return nil }
        #endif
        return SubscriptionManager()
    }()
    @State private var splashDone: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MASO_SCREENSHOT_CAPTURE"] == "1"
        #else
        return false
        #endif
    }()
    @State private var splashHomePrepared = false
    /// 启动时 init 一次, 让它从 UserDefaults 读上次选的语言, 立刻 apply 到 Bundle.
    /// observe 这个 manager 保证语言切换时 SwiftUI 整树 re-render.
    @State private var languageManager = LanguageManager.shared

    init() {
        #if DEBUG
        // Coach-swap tests never reach audio, health, or the network tasks below.
        if ProcessInfo.processInfo.environment["MASO_COACH_CHAT_UI_TEST"] == "1"
            || ProcessInfo.processInfo.environment["MASO_COACH_SWAP_TEST"] == "1" { return }
        #endif
        // Set mixing before any demo/speech view is built; do not activate it.
        AppAudioSession.configure()
    }

    var body: some Scene {
        WindowGroup {
            Group {
            #if DEBUG
            if CoachingCameraController.usesPreviewFixture {
                ExerciseLibraryUITestHost(scene: "stable-player")
            } else if ProcessInfo.processInfo.environment["MASO_COACH_CHAT_UI_TEST"] == "1" {
                CoachChatUITestHost()
            } else if ProcessInfo.processInfo.environment["MASO_COACH_SWAP_TEST"] == "1" {
                // Do not build RootView. Its startup reads HealthKit and refreshes AI.
                Color.clear
            } else if ProcessInfo.processInfo.environment["MASO_ONBOARDING_UI_TEST"] == "1" {
                OnboardingUITestHost()
            } else if let scene = ProcessInfo.processInfo.environment["MASO_PAYWALL_UI_TEST_SCENE"] {
                PaywallUITestHost(scene: scene)
            } else if let scene = ProcessInfo.processInfo.environment["MASO_EXERCISE_UI_TEST_SCENE"] {
                ExerciseLibraryUITestHost(scene: scene)
            } else {
                applicationRoot
            }
            #else
            applicationRoot
            #endif
            }.toggleStyle(MassoToggleStyle())
        }
    }

    private func receivePolarActivation(_ url: URL) {
        guard AppRouter.shared.pendingPolarActivation == nil,
              let activation = PolarEntitlement.activation(from: url) else { return }
        AppRouter.shared.pendingPolarActivation = activation
    }

    #if DEBUG && targetEnvironment(simulator)
    private func deliverActivationFixture(_ character: String) {
        guard ProcessInfo.processInfo.arguments.contains("--activation-link-fixture"),
              let url = URL(string: "https://\(PolarEntitlement.activationHost)/pro/activate#ticket=" + String(repeating: character, count: 64)) else { return }
        receivePolarActivation(url)
    }
    #endif

    private var applicationRoot: some View {
            ZStack {
                if splashDone || splashHomePrepared {
                    RootView(launchReady: splashDone)
                        .safeAreaInset(edge:.top,spacing:8) { DeviceAIChangeNotice() }
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(MasoColor.background.ignoresSafeArea())
                        .environment(session)
                        .environment(dataStore)
                        .environment(subscriptions!)
                        .allowsHitTesting(splashDone)
                        .accessibilityHidden(!splashDone)
                }
                if !splashDone {
                    SplashScreen(onPrepare: { splashHomePrepared = true }) { splashDone = true }
                }
            }
            .onOpenURL { url in
                #if DEBUG && targetEnvironment(simulator)
                if url.absoluteString == "maso://activation-fixture" { deliverActivationFixture("b"); return }
                #endif
                // Capture cold-launch links while the splash screen is still visible.
                if let destination = MassoWidgetDestination(url: url) {
                    AppRouter.shared.pendingHomeQuickAction = nil
                    AppRouter.shared.pendingWidgetDay = nil
                    AppRouter.shared.pendingWidgetDestination = destination
                } else if let day = MassoWidgetDayLink.day(from: url) {
                    AppRouter.shared.pendingHomeQuickAction = nil
                    AppRouter.shared.pendingWidgetDestination = nil
                    AppRouter.shared.pendingWidgetDay = day
                } else {
                    receivePolarActivation(url)
                }
            }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if let url = activity.webpageURL { receivePolarActivation(url) }
            }
            #if DEBUG && targetEnvironment(simulator)
            .onAppear { deliverActivationFixture("a") }
            #endif
            .preferredColorScheme(.dark)
            // 全局 tint 改成白色 — 让 alert Cancel / contextMenu icon / NavigationLink chevron 等
            // system 默认走 control 颜色都白. accent 绿留给 explicit 强调位 (Pro banner / 选中 chip /
            // primary 按钮), 避免到处都是绿. iOS dark theme 下白色作 default control 颜色更自然.
            .tint(MasoColor.text)
            // 跟 effectiveLanguage 绑定的 id —— 语言变了 → ZStack 整体重建 → 所有 Text 重读
            .id(languageManager.effectiveLanguage.rawValue)
            // 关键: SwiftUI Text(LocalizedStringKey) 不走被 swizzle 的 Bundle.localizedString,
            // 而是按 environment.locale 选 .lproj. 之前只 swizzle → NSLocalizedString 实时切、
            // 但 SwiftUI Text 要重启才变. 这里把 locale 也绑到所选语言 → Text 当场重解析,
            // 切换语言无需重启 app.
            .environment(\.locale, Locale(identifier: languageManager.effectiveLanguage.rawValue))
            .environment(\.layoutDirection, languageManager.effectiveLanguage == .ar ? .rightToLeft : .leftToRight)
            // App 进后台 → 强制持久化一次, 防止用户改了 settings 没 save 就被系统挂起.
            // (Settings 里 toggle 不直接调 dataStore.save(), 走默认 SwiftUI @Bindable mutate.)
            .onChange(of: languageManager.effectiveLanguage.rawValue, initial: true) { _, code in
                // Queued notification content is a snapshot: replace it immediately
                // after changing languages, not only when the app backgrounds.
                dataStore.settings.language = code
                dataStore.save() // Reschedules meal and bedtime in the effective language.
                dataStore.rescheduleWorkoutReminders()
                RestNotificationScheduler.shared.cancel() // Recreated in the chosen language if training backgrounds.
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background || newPhase == .inactive {
                    dataStore.save()
                    WidgetSnapshotPublisher.shared.schedule(dataStore, immediately: true)
                    // 进后台时以"最近一次训练"为基重排召回提醒 (开关关时只清除).
                    dataStore.rescheduleWorkoutReminders()
                    // 分析: app_background + flush 缓冲. 这是 scenePhase 的**唯一**根级站点 —
                    // RootView 也有个 scenePhase handler 但只做 feedback/HK/AI, 不报生命周期事件 (防双发).
                    Analytics.shared.handleBackground()
                }
                // 回前台 → 刷一次 entitlements (用户可能在 Settings.app 改了订阅状态 / 在 Polar 网页买了)
                if newPhase == .active {
                    Task { await ExerciseDemoService.shared.refreshAvailableCatalog() }
                    MealReminderScheduler.shared.reschedule(settings: dataStore.settings)
                    WidgetSnapshotPublisher.shared.schedule(dataStore)
                    Task { await subscriptions!.refreshEntitlements() }
                    Task { await dataStore.refreshPolarEntitlement() }
                    Analytics.shared.handleForeground()
                }
            }
            // configure SubscriptionManager — 注入 callback 让 StoreKit entitlement 变化时
            // 自动写到 dataStore.settings.proSubscription. .task 保证只跑一次.
            .task {
                // Poll the lightweight approved catalog while the app remains open.
                // The service throttles successful refreshes and keeps its offline snapshot.
                while !Task.isCancelled {
                    await ExerciseDemoService.shared.refreshAvailableCatalog()
                    do { try await Task.sleep(for: .seconds(900)) }
                    catch { break }
                }
            }
            .task {
                // 产品分析 boot — Phase 1 (2026-08-15): TelemetryDeck.
                // 之前是 NoOpSink, 事件生成完直接丢 → 我们对自己 app 里发生的一切一无所知,
                // 所有产品判断只能靠竞品的公开评论。装上才知道漏斗和留存长什么样。
                // Debug 构建自动进 Test Mode (见 TelemetryDeckSink.isTestMode), 不污染真实数据。
                // ⚠️ 用户仍可在设置里 opt-out —— context 里的 optOut 是硬门, 关了一条都不发。
                dataStore.mintAnonymousIdIfNeeded()
                Analytics.shared.configure(
                    sink: TelemetryDeckSink(appID: "C35260B1-60E3-4BB7-80B0-5B3E2D9D9445"),
                    context: { [weak dataStore] in
                        Analytics.Context(
                            anonymousId: dataStore?.settings.anonymousId ?? "",
                            optOut: dataStore?.settings.analyticsOptOut ?? false
                        )
                    }
                )
                // app_launch — is_fresh_install / onboarding_completed / days_since_install (无 PII).
                let isFresh = dataStore.sets.isEmpty && dataStore.plans.isEmpty
                    && !dataStore.settings.onboardingCompleted
                let daysSinceInstall: Int = {
                    guard let earliest = dataStore.sets.map(\.performedAt).min() else { return 0 }
                    return max(0, Int(Date().timeIntervalSince(earliest) / 86400))
                }()
                Analytics.shared.track("app_launch", [
                    "is_fresh_install": .bool(isFresh),
                    "onboarding_completed": .bool(dataStore.settings.onboardingCompleted),
                    "days_since_install": .int(daysSinceInstall),
                ])

                subscriptions!.configure { newSub in
                    // 只在变化时写 + save, 避免每次 currentEntitlements 触发都 mark dirty.
                    if dataStore.settings.proSubscription != newSub {
                        dataStore.settings.proSubscription = newSub
                        dataStore.save()
                    }
                }
                // 外部付费 (Polar): 先解析 storefront (决定这台机器是否走付费判定),
                // 再重校验已存的 license key (跨启动保持 Pro / 到期降级). 见 DataStore+Polar.
                Task {
                    await dataStore.refreshStorefrontCountry()
                    await dataStore.refreshPolarEntitlement()
                }
                // First-run weight unit. Does not block onboarding; a late result
                // cannot replace a unit the user already chose.
                Task { await dataStore.resolveWeightUnitFromIPIfNeeded() }
                // 冷启动恢复进行中的训练 — iOS 杀后台 (训练 60-90 分钟很常见) 后, 把
                // active-session.json 里的 session 接回来; 已完成 / 闲置 6h+ 的静默丢弃.
                // 必须在 pushWatchState() 之前 — 恢复出的训练帧要推给手表, 而不是 idle 帧.
                session.restorePersistedSession(
                    exById: dataStore.exById,
                    defaultRest: dataStore.settings.defaultRestSeconds,
                    defaultBetweenExerciseRest: dataStore.settings.defaultBetweenExerciseRestSeconds
                )
                AppRouter.shared.homeQuickActionsReady = true
                // Apple Watch 镜像 — 激活 WCSession + 接线手表动作:
                // ✓/Skip → advance (跟手机主按钮同语义, 含 SetRecord 落库); 暂停 → togglePlay.
                WatchSyncManager.shared.activate()
                WatchSyncManager.shared.onCommand = { command in
                    session.applyWatchCommand(command, data: dataStore)
                }
                WatchSyncManager.shared.onAdvance = {
                    session.advance { rec in dataStore.recordSet(rec) }
                }
                WatchSyncManager.shared.onTogglePlay = {
                    session.togglePlay()
                }
                // 启动即推一帧 (idle / 恢复的 session) — 防手表停留在上次训练的旧状态.
                session.pushWatchState()
            }
    }
}
