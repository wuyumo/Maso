import SwiftUI
import WatchKit

// Masso Watch UI — 黑底 + 品牌绿, 跟 iPhone 端 DESIGN.md 同一气质.
// 只有 4 个状态页: idle / exercise / rest / done, 全部由 WatchBridge.state 驱动.

enum WatchTheme {
    static let accent = Color(
        red: WatchActionPalette.primaryAccent.red,
        green: WatchActionPalette.primaryAccent.green,
        blue: WatchActionPalette.primaryAccent.blue
    )   // #1ED760 — forward primary CTA
    static let undoTint = Color(
        red: WatchActionPalette.undoTint.red,
        green: WatchActionPalette.undoTint.green,
        blue: WatchActionPalette.undoTint.blue
    )   // white — reversible undo glass tint
    static let undoForeground = Color(
        red: WatchActionPalette.undoForeground.red,
        green: WatchActionPalette.undoForeground.green,
        blue: WatchActionPalette.undoForeground.blue
    )   // white — label and icon on OLED black
    static let undoSurface = undoTint.opacity(WatchActionPalette.undoSurfaceOpacity)
    static let undoBorder = undoTint.opacity(WatchActionPalette.undoBorderOpacity)
    static let dim = Color.white.opacity(0.55)
    static let faint = Color.white.opacity(0.35)
}

struct WatchRootView: View {
    @Environment(WatchBridge.self) private var bridge

    var body: some View {
        ZStack {
            if bridge.showUndo, bridge.state.canUndo == true, let deadline = bridge.undoDeadline {
                WatchUndoView(deadline: deadline)
                    .transition(.opacity)
            } else {
                switch bridge.state.mode {
                case .idle: WatchIdleView().transition(.opacity)
                case .exercise, .rest: WatchPlayerView().transition(.opacity)
                case .done: WatchDoneView(state: bridge.state).transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: bridge.showUndo)
        .onChange(of: bridge.state.mode, initial: true) { old, new in
            #if DEBUG
            if ProcessInfo.processInfo.environment["MASSO_WATCH_PREVIEW"] != nil { return }
            #endif
            // HKWorkoutSession 跟随训练起止
            switch new {
            case .exercise, .rest:
                WatchWorkoutManager.shared.startIfNeeded()
            case .done, .idle:
                WatchWorkoutManager.shared.end(discard: bridge.state.discarded == true)
            }
            // 关键节点触觉 — 跟 iPhone 端 Haptics 语义对齐
            guard old != new else { return }
            if old == .rest && new == .exercise {
                WKInterfaceDevice.current().play(.start)      // 休息结束, 开干
            } else if new == .rest {
                WKInterfaceDevice.current().play(.stop)       // 进入休息
            } else if new == .done && old != .done {
                WKInterfaceDevice.current().play(.success)    // 训练完成
            }
        }
    }
}

private struct WatchUndoView: View {
    @Environment(WatchBridge.self) private var bridge
    let deadline: Date
    private static let windowDuration: TimeInterval = 3

    #if DEBUG
    private var isPreviewUndo: Bool {
        ProcessInfo.processInfo.environment["MASSO_WATCH_PREVIEW"] == "undo"
    }
    #endif

    var body: some View {
        GeometryReader { geometry in
            let metrics = WatchLayoutMetrics.resolve(screenSize: geometry.size, showsNext: false)
            VStack(spacing: 0) {
                // Anchored context header matching WatchPlayerView top zone
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: metrics.metaFont, weight: .semibold))
                        .foregroundStyle(WatchTheme.accent)
                    if !bridge.state.exerciseName.isEmpty {
                        Text(bridge.state.exerciseName)
                            .font(.system(size: metrics.metaFont, weight: .medium))
                            .foregroundStyle(WatchTheme.dim)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: metrics.sectionSpacing)

                TimelineView(.periodic(from: .now, by: 0.1)) { context in
                    let remaining = remainingSeconds(at: context.date)
                    let progress = min(1, max(0, remaining / Self.windowDuration))
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.12), lineWidth: metrics.undoRingLineWidth)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(
                                WatchTheme.undoForeground,
                                style: StrokeStyle(lineWidth: metrics.undoRingLineWidth, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        Text("\(max(0, Int(ceil(remaining))))")
                            .font(.system(size: metrics.undoCountdownFont, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .contentTransition(.numericText(countsDown: true))
                            .accessibilityIdentifier("watch.undo.countdown")
                    }
                    .frame(width: metrics.undoRingSize, height: metrics.undoRingSize)
                }

                Spacer(minLength: metrics.sectionSpacing)

                Button { bridge.command(.undo) } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: metrics.undoButtonFont, weight: .semibold))
                            Text("Set logged · Undo")
                                .font(.system(size: metrics.undoButtonFont, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: max(11, metrics.undoButtonFont - 1), weight: .semibold))
                            Text("Set logged · Undo")
                                .font(.system(size: max(11, metrics.undoButtonFont - 1), weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.76)
                        }
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: max(11, metrics.undoButtonFont - 1), weight: .semibold))
                            Text("Set logged · Undo")
                                .font(.system(size: max(11, metrics.undoButtonFont - 1), weight: .semibold))
                                .lineLimit(2)
                                .minimumScaleFactor(0.75)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .foregroundStyle(WatchTheme.undoForeground)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: metrics.undoButtonHeight, maxHeight: metrics.undoButtonHeight)
                    .modifier(WatchUndoButtonSurface())
                }
                .buttonStyle(.plain)
                .contentShape(Capsule())
                .accessibilityIdentifier("watch.undo.button")
                .disabled(bridge.sending)
            }
            .padding(.top, metrics.topInset)
            .padding(.bottom, metrics.bottomInset + 4)
            .padding(.horizontal, metrics.horizontalInset)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .ignoresSafeArea()
    }

    private func remainingSeconds(at date: Date) -> TimeInterval {
        #if DEBUG
        if isPreviewUndo { return 2.2 }
        #endif
        return max(0, deadline.timeIntervalSince(date))
    }
}

private struct WatchUndoButtonSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 26.0, *) {
            content
                .glassEffect(
                    .regular.tint(WatchTheme.undoTint.opacity(WatchActionPalette.undoGlassTintOpacity)).interactive(),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(WatchTheme.undoBorder, lineWidth: 0.8)
                )
        } else {
            content
                .background(Capsule().fill(WatchTheme.undoSurface))
                .overlay(
                    Capsule()
                        .strokeBorder(WatchTheme.undoBorder, lineWidth: 1)
                )
        }
    }
}

// MARK: - Idle

struct WatchIdleView: View {
    var body: some View {
        GeometryReader { geometry in
            let metrics = WatchLayoutMetrics.resolve(screenSize: geometry.size, showsNext: false)
            WatchFitsOrScrolls {
                VStack(spacing: metrics.tier == .compact ? 6 : 8) {
                    WatchBrandMark(color: WatchTheme.accent)
                        .frame(width: metrics.heroMarkSize, height: metrics.heroMarkSize)
                    Text(verbatim: "MASSO")
                        .font(.system(size: metrics.heroTitleFont, weight: .heavy))
                        .tracking(2)
                    Text("Start a workout on your iPhone")
                        .font(.system(size: metrics.heroBodyFont))
                        .foregroundStyle(WatchTheme.dim)
                        .multilineTextAlignment(.center)
                    Text("It will appear here automatically")
                        .font(.system(size: max(10.5, metrics.heroBodyFont - 1)))
                        .foregroundStyle(WatchTheme.faint)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, metrics.topInset)
                .padding(.bottom, metrics.bottomInset)
                .padding(.horizontal, metrics.horizontalInset)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Adaptive watch player

private enum WatchPage: String, Identifiable { case queue, more, reps, weight, rest
    var id: String { rawValue }
}

struct WatchPlayerView: View {
    @Environment(WatchBridge.self) private var bridge
    @State private var page: WatchPage?
    @State private var confirmEnd = false
    private var state: WatchSyncState { bridge.state }

    var body: some View {
        GeometryReader { geometry in
            let nextName = state.displayedNextExercise
            let showsNext = state.mode == .exercise && nextName != nil
            let metrics = WatchLayoutMetrics.resolve(screenSize: geometry.size, showsNext: showsNext)
            playerColumn(metrics, nextName: nextName)
                .padding(.top, metrics.topInset)
                .padding(.bottom, metrics.bottomInset)
                .padding(.horizontal, metrics.horizontalInset)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .ignoresSafeArea()
        .onAppear {
            #if DEBUG
            switch ProcessInfo.processInfo.environment["MASSO_WATCH_PREVIEW"] {
            case "queue": page = .queue
            case "edit": page = .weight
            case "more": page = .more
            default: break
            }
            #endif
        }
        .sheet(item: $page) { selected in
            NavigationStack {
                switch selected {
                case .queue: queue
                case .more: more
                case .reps, .weight, .rest: WatchValueEditor(page: selected, snapshot: state)
                }
            }
        }
        .alert("Workout", isPresented: Binding(get: { bridge.message != nil }, set: { if !$0 { bridge.message = nil } })) {
            Button("Done") { bridge.message = nil }
        } message: { Text(bridge.message ?? "") }
    }

    @ViewBuilder private func playerColumn(_ metrics: WatchLayoutMetrics, nextName: String?) -> some View {
        if metrics.fits {
            VStack(spacing: 0) {
                header(metrics, nextName: nextName)
                Spacer(minLength: metrics.sectionSpacing)
                parameterOrCountdown(metrics)
                Spacer(minLength: metrics.sectionSpacing)
                pinnedPrimary(metrics)
                Spacer(minLength: metrics.footerSpacing)
                    .frame(maxHeight: metrics.footerSpacing + 4)
                bottomControls(metrics)
            }
        } else {
            // Shorter than the smallest supported watch: scroll the top content, keep CTA and utility bar pinned.
            VStack(spacing: metrics.sectionSpacing) {
                ScrollView {
                    VStack(spacing: metrics.headerSpacing) {
                        header(metrics, nextName: nextName)
                        parameterOrCountdown(metrics)
                    }
                }
                .scrollIndicators(.hidden)
                .frame(height: metrics.headerBudget)
                pinnedPrimary(metrics)
                bottomControls(metrics)
            }
        }
    }

    private func header(_ metrics: WatchLayoutMetrics, nextName: String?) -> some View {
        VStack(alignment: .leading, spacing: metrics.headerSpacing) {
            if state.mode == .rest {
                Button { self.page = .rest } label: {
                    HStack(spacing: 4) {
                        Text("Rest")
                        Image(systemName: "chevron.right")
                            .font(.system(size: max(9, metrics.metaFont - 2), weight: .semibold))
                    }
                    .font(.system(size: metrics.titleFont, weight: .semibold))
                    .foregroundStyle(WatchTheme.accent)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(state.exerciseName)
                    .font(.system(size: metrics.titleFont, weight: .semibold))
                    .lineLimit(metrics.titleLines)
                    .minimumScaleFactor(0.72)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            metaLine(metrics, nextName: nextName)
            if state.mode == .exercise, !metrics.nextInline, let nextName {
                nextExerciseText(nextName, metrics: metrics)
                    .frame(maxWidth: .infinity, minHeight: metrics.nextLineHeight, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func parameterOrCountdown(_ metrics: WatchLayoutMetrics) -> some View {
        Group {
            if state.mode != .rest && state.manualConfirm {
                HStack(spacing: 0) {
                    if state.expectsWeight == true {
                        parameter(state.weightUnit == "lb" ? "lb" : "kg", value: weightText, page: .weight, metrics: metrics)
                            .layoutPriority(1)
                        Divider()
                            .frame(height: min(18, metrics.parameterHeight - 12))
                    }
                    parameter("Reps", value: state.reps.map { String($0) } ?? "—", page: .reps, metrics: metrics)
                        .layoutPriority(1)
                }
                .background(
                    RoundedRectangle(cornerRadius: metrics.parameterCornerRadius, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.parameterCornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
                )
                .frame(height: metrics.parameterHeight)
            } else {
                WatchCountdown(state: state, big: true, digitSize: metrics.countdownDigitFont)
                    .frame(maxWidth: .infinity)
                    .frame(height: max(metrics.parameterHeight, metrics.countdownDigitFont + 6))
            }
        }
        .clipped()
    }

    private func metaLine(_ metrics: WatchLayoutMetrics, nextName: String?) -> some View {
        HStack(spacing: 6) {
            if state.mode == .rest {
                Text(restDetail(nextName))
                    .lineLimit(2)
                    .minimumScaleFactor(0.72)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("watch.player.next")
            } else {
                Text(String(format: NSLocalizedString("SET %d/%d", comment: ""), state.setN, state.setTotal))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .layoutPriority(1)
                if metrics.nextInline, let nextName {
                    nextExerciseText(nextName, metrics: metrics)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .layoutPriority(-1)
                }
            }
        }
        .font(.system(size: metrics.metaFont, weight: .medium))
        .foregroundStyle(WatchTheme.dim)
        .frame(maxWidth: .infinity, minHeight: metrics.metaLineHeight, alignment: .leading)
    }

    private func nextExerciseText(_ name: String, metrics: WatchLayoutMetrics) -> some View {
        Text(String(format: NSLocalizedString("Next: %@", comment: "watch next exercise"), name))
            .font(.system(size: metrics.nextFont, weight: .medium))
            .foregroundStyle(WatchTheme.dim)
            .lineLimit(1).minimumScaleFactor(0.68)
            .accessibilityIdentifier("watch.player.next")
    }
    private func restDetail(_ nextName: String?) -> String {
        let detail = prescriptionText
        if let nextName {
            let titled = String(format: NSLocalizedString("Next: %@", comment: "watch next exercise"), nextName)
            return detail.isEmpty ? titled : titled + " · " + detail
        }
        guard !detail.isEmpty else { return "" }
        return NSLocalizedString("Next", comment: "") + " " + detail
    }
    private var weightText: String {
        guard let kg = state.weight else { return "—" }
        let value = state.weightUnit == "lb" ? kg * 2.2046226218 : kg
        return value.formatted(.number.precision(.fractionLength(0...1)))
    }
    private var prescriptionText: String {
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        let weight = state.weight.flatMap { $0 > 0 ? weightText + " " + (state.weightUnit ?? "kg") : nil }
        let work = state.reps.map { PrescribedParameters.repsPhrase(String($0), languageCode: language) }
        return PrescribedParameters.text(weight: weight, work: work, sets: state.setTotal > 0 ? state.setTotal : nil, languageCode: language)
    }
    @ViewBuilder private func pinnedPrimary(_ metrics: WatchLayoutMetrics) -> some View {
        Group {
            if state.mode == .rest {
                primary("Skip rest", symbol: "forward.end.fill", metrics: metrics) { bridge.command(.advance) }
            } else if state.manualConfirm {
                primary("Log set", symbol: "checkmark", metrics: metrics) { bridge.command(.advance) }
            } else {
                primary(state.paused ? "Resume" : "Pause", symbol: state.paused ? "play.fill" : "pause.fill", metrics: metrics) {
                    bridge.command(.togglePlay)
                }
            }
        }
        .layoutPriority(1)
    }

    private func bottomControls(_ metrics: WatchLayoutMetrics) -> some View {
        HStack(spacing: 0) {
            Button { page = .queue } label: {
                Image(systemName: "list.bullet").font(.system(size: metrics.footerIconFont, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("This Workout"))
            .accessibilityIdentifier("watch.player.queue")
            heart(metrics)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("watch.player.heart")
            Button { page = .more } label: {
                Image(systemName: "ellipsis").font(.system(size: metrics.footerIconFont, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("More"))
            .accessibilityIdentifier("watch.player.more")
        }
        .font(.system(size: metrics.heartFont))
        .buttonStyle(.plain)
        .foregroundStyle(WatchTheme.dim)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(height: metrics.footerHeight)
        .layoutPriority(1)
    }

    private func heart(_ metrics: WatchLayoutMetrics) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let workout = WatchWorkoutManager.shared
            let fresh = workout.heartRateDate.map { context.date.timeIntervalSince($0) <= 20 } ?? false
            HStack(spacing: 3) {
                Image(systemName: "heart.fill").foregroundStyle(.red).font(.system(size: metrics.heartIconFont))
                Text(fresh && workout.heartRate > 0 ? String(workout.heartRate) : "—").monospacedDigit()
            }.font(.system(size: metrics.heartFont, weight: .medium))
        }
    }
    private func parameter(_ label: String, value: String, page: WatchPage, metrics: WatchLayoutMetrics) -> some View {
        let digits = min(metrics.parameterDigitFont, max(15, metrics.parameterHeight - 10))
        return Button { self.page = page } label: {
            HStack(spacing: 4) {
                Text(value).font(.system(size: digits, weight: .semibold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.65)
                Text(LocalizedStringKey(label)).font(.system(size: metrics.parameterUnitFont)).foregroundStyle(WatchTheme.dim)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.buttonStyle(.plain)
            .accessibilityIdentifier(page == .reps ? "watch.player.reps" : "watch.player.weight")
    }
    private func primary(_ title: String, symbol: String, metrics: WatchLayoutMetrics, action: @escaping () -> Void) -> some View {
        // An explicit capsule keeps a full pill and deterministic vertical budget across all watch sizes.
        Button(action: action) {
            Label(LocalizedStringKey(title), systemImage: symbol).font(.system(size: metrics.primaryFont, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
                .frame(height: metrics.primaryVisualHeight)
                .background(Capsule().fill(WatchTheme.accent))
                .clipped()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity, minHeight: metrics.primaryHeight, maxHeight: metrics.primaryHeight)
        .contentShape(Rectangle())
        .accessibilityIdentifier("watch.player.primary")
        .disabled(bridge.sending)
    }
    private var queue: some View {
        List {
            ForEach(state.rows ?? []) { row in
                Button {
                    bridge.command(.jump, stepID: row.id) { ok in if ok { page = nil } }
                } label: {
                    HStack(spacing: 6) {
                        Text(row.name).font(.caption).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(row.completed)/\(row.total)").font(.caption2).monospacedDigit()
                            .foregroundStyle(row.id == state.stepID ? WatchTheme.accent : WatchTheme.dim)
                    }
                }.disabled(bridge.sending || row.completed >= row.total)
            }
        }.navigationTitle("This Workout")
    }
    private var more: some View {
        List {
            Button(LocalizedStringKey(state.paused ? "Resume" : "Pause")) { bridge.command(.togglePlay) { ok in if ok { page = nil } } }
            Button {
                bridge.command(.undo) { ok in if ok { page = nil } }
            } label: {
                Label("Undo last action", systemImage: "arrow.uturn.backward")
                    .foregroundStyle(state.canUndo == true ? WatchTheme.undoForeground : WatchTheme.dim)
            }.disabled(state.canUndo != true)
            if state.mode == .exercise && !state.manualConfirm {
                Button("Skip") { bridge.command(.advance) { ok in if ok { page = nil } } }
            }
            Button("End workout", role: .destructive) { confirmEnd = true }
        }.navigationTitle("More")
            .confirmationDialog("End workout?", isPresented: $confirmEnd, titleVisibility: .visible) {
                Button("End & save") { bridge.command(.finish) { ok in if ok { page = nil } } }
                Button("Discard workout", role: .destructive) { bridge.command(.discard) { ok in if ok { page = nil } } }
                Button("Cancel", role: .cancel) {}
            }.disabled(bridge.sending)
    }
}

private struct WatchValueEditor: View {
    let page: WatchPage
    let snapshot: WatchSyncState
    @Environment(WatchBridge.self) private var bridge
    @Environment(\.dismiss) private var dismiss
    @State private var value = 0.0
    private var pounds: Bool { snapshot.weightUnit == "lb" }
    private var title: String { page == .rest ? "Rest" : page == .reps ? "Reps" : "Weight" }
    var body: some View {
        Form {
            if page == .rest { Text("This rest only").font(.caption2).foregroundStyle(WatchTheme.dim) }
            Stepper(value: $value, in: 0...maximum, step: increment) {
                Text(value.formatted(.number.precision(.fractionLength(0...1))) + " " + unit)
                    .font(.title3).monospacedDigit()
            }
            .focusable()
            .digitalCrownRotation($value, from: page == .reps ? 1 : 0, through: maximum, by: increment,
                                  sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
            Button("Done") {
                guard snapshot.context == bridge.state.context else {
                    bridge.message = NSLocalizedString("Workout changed. Try again.", comment: ""); dismiss(); return
                }
                bridge.command(page == .rest ? .rest : page == .reps ? .reps : .weight,
                               value: page == .weight && pounds ? value / 2.2046226218 : value) { ok in
                    if ok { dismiss() }
                }
            }.disabled(bridge.sending || (page == .reps && value < 1))
        }.navigationTitle(LocalizedStringKey(title))
            .onAppear {
                if page == .rest { value = Double(snapshot.restDuration ?? 90) }
                else if page == .reps { value = Double(snapshot.reps ?? 8) }
                else { value = (snapshot.weight ?? 0) * (pounds ? 2.2046226218 : 1) }
            }
    }
    private var unit: String { page == .rest ? NSLocalizedString("seconds", comment: "") : page == .reps ? "" : pounds ? "lb" : "kg" }
    private var increment: Double { page == .rest ? 15 : page == .reps ? 1 : pounds ? 5 : 2.5 }
    private var maximum: Double { page == .rest ? 3600 : page == .reps ? 999 : pounds ? 1100 : 500 }
}

// MARK: - Done

struct WatchDoneView: View {
    let state: WatchSyncState
    @Environment(WatchBridge.self) private var bridge

    var body: some View {
        GeometryReader { geometry in
            let metrics = WatchLayoutMetrics.resolve(screenSize: geometry.size, showsNext: false)
            WatchFitsOrScrolls {
                VStack(spacing: metrics.tier == .compact ? 6 : 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: metrics.heroMarkSize))
                        .foregroundStyle(WatchTheme.accent)
                    Text("Workout complete")
                        .font(.system(size: metrics.heroTitleFont, weight: .bold))
                        .multilineTextAlignment(.center)
                    Text(String(format: NSLocalizedString("%d sets", comment: ""), state.doneSets))
                        .font(.system(size: metrics.heroBodyFont + 0.5).monospacedDigit())
                        .foregroundStyle(WatchTheme.dim)
                    if WatchWorkoutManager.shared.activeCalories > 0 {
                        Text(verbatim: "\(WatchWorkoutManager.shared.activeCalories) kcal")
                            .font(.system(size: metrics.heroBodyFont).monospacedDigit())
                            .foregroundStyle(WatchTheme.faint)
                    }
                }
                .padding(.top, metrics.topInset)
                .padding(.bottom, metrics.bottomInset)
                .padding(.horizontal, metrics.horizontalInset)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .ignoresSafeArea()
    }
}

/// Keeps a short watch screen centered in the safe area, and scrolls it when a
/// translation or a small watch would otherwise draw past the bezel.
private struct WatchFitsOrScrolls<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ViewThatFits(in: .vertical) {
            content()
            ScrollView { content() }.scrollIndicators(.hidden)
        }
    }
}

// MARK: - 倒计时 (本地 1Hz, 不依赖手机推帧)

struct WatchCountdown: View {
    let state: WatchSyncState
    var big: Bool = false
    var digitSize: CGFloat? = nil

    var body: some View {
        Group {
            if state.paused, let rem = state.pausedRemaining {
                text(rem)
            } else if let endsAt = state.endsAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    text(max(0, Int(endsAt.timeIntervalSince(ctx.date).rounded(.up))))
                }
            } else {
                text(0).hidden()
            }
        }
    }

    private func text(_ seconds: Int) -> some View {
        Text(verbatim: String(format: "%d:%02d", seconds / 60, seconds % 60))
            .font(.system(size: digitSize ?? (big ? 32 : 22), weight: .heavy).monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(state.paused ? WatchTheme.dim : .white)
            .contentTransition(.numericText(countsDown: true))
    }
}

// MARK: - 底部心率 / 卡路里 / 进度

struct WatchVitalsFooter: View {
    let state: WatchSyncState
    private var workout: WatchWorkoutManager { WatchWorkoutManager.shared }

    var body: some View {
        HStack(spacing: 8) {
            if workout.running, workout.heartRate > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.red)
                    Text(verbatim: "\(workout.heartRate)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
            }
            if workout.running, workout.activeCalories > 0 {
                Text(verbatim: "\(workout.activeCalories) kcal")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(WatchTheme.faint)
            }
            Spacer(minLength: 0)
            if state.totalSets > 0 {
                ProgressFractionText(numerator: String(state.doneSets), denominator: String(state.totalSets), separator: "/",
                                     numeratorColor: .white, denominatorColor: WatchTheme.dim)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WatchTheme.dim)
            }
        }
        .padding(.horizontal, 2)
    }
}
