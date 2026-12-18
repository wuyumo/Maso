import SwiftUI
import Observation

/// AI Coach and Classics share the same native confirmation and saving rules.
@MainActor
@Observable
final class WorkoutSaveFlow {
    var candidate: [Plan]?
    var confirmationAnchorID: String?

    func request(_ plans: [Plan], anchorID: String? = nil, data: DataStore, onLimit: () -> Void) {
        guard candidate == nil, !plans.isEmpty, !data.areCoachPlansSaved(plans) else { return }
        confirmationAnchorID = anchorID
        if data.plans.isEmpty {
            commit(plans, replacing: false, data: data, onLimit: onLimit)
        } else {
            candidate = plans
        }
    }

    func cancel(anchorID: String) {
        guard confirmationAnchorID == anchorID else { return }
        candidate = nil
        confirmationAnchorID = nil
    }

    func commit(_ plans: [Plan], replacing: Bool, data: DataStore, onLimit: () -> Void) {
        guard !plans.isEmpty else { return }
        // Match the store's signature deduplication before checking the whole batch.
        var seen: Set<String> = []
        let unique = plans.filter { seen.insert($0.name + "\u{1}" + $0.steps.map(\.exerciseId).joined(separator: ",")).inserted }
        let additions = replacing ? unique : unique.filter { !data.isCoachPlanSaved($0) }
        let resultingCount = (replacing ? 0 : data.plans.count) + additions.count
        guard data.settings.isPro || resultingCount <= DataStore.freeSavedPlansLimit else {
            candidate = nil
            confirmationAnchorID = nil
            onLimit()
            return
        }
        if replacing {
            data.replaceSavedPlans(withCoach: unique)
        } else {
            for plan in additions { _ = data.saveCoachPlan(plan) }
        }
        candidate = nil
        confirmationAnchorID = nil
        if !additions.isEmpty { Haptics.tap() }
    }
}

// The button owns the presentation even when nested in a carousel or pushed detail.
struct CoachSaveAnchor {
    let flow: WorkoutSaveFlow
    let id: String
    let onLimit: () -> Void
}

extension EnvironmentValues {
    @Entry var coachSaveAnchor: CoachSaveAnchor? = nil
}

struct CoachSavePopover: ViewModifier {
    @Environment(\.coachSaveAnchor) private var anchor
    @Environment(DataStore.self) private var data
    @Environment(\.isMeasuringPlanCard) private var isMeasuringPlanCard

    func body(content: Content) -> some View {
        if let anchor, !isMeasuringPlanCard {
            let flow = anchor.flow
            let isPresented = flow.confirmationAnchorID == anchor.id && flow.candidate != nil
            let presented = Binding(
                get: { isPresented },
                set: { if !$0 { flow.cancel(anchorID: anchor.id) } })
            content.popover(isPresented: presented, attachmentAnchor: .rect(.bounds)) {
                ScrollView {
                    VStack(spacing: 6) {
                        Text("Save to My Routines").font(.headline).accessibilityAddTraits(.isHeader)
                        Button("Add to existing routines") { confirm(anchor, replacing: false) }
                            .accessibilityIdentifier("routine.save.add")
                        Divider()
                        Button("Replace all routines", role: .destructive) { confirm(anchor, replacing: true) }
                            .accessibilityIdentifier("routine.save.replace")
                        Divider()
                        Button("Cancel", role: .cancel) { presented.wrappedValue = false }
                            .accessibilityIdentifier("routine.save.cancel")
                    }
                    .buttonStyle(.borderless)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding()
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(idealWidth: 290, idealHeight: 220)
                .presentationCompactAdaptation(.popover)
            }
            .onDisappear { flow.cancel(anchorID: anchor.id) }
        } else {
            content
        }
    }

    private func confirm(_ anchor: CoachSaveAnchor, replacing: Bool) {
        guard anchor.flow.confirmationAnchorID == anchor.id, let plans = anchor.flow.candidate else { return }
        anchor.flow.commit(plans, replacing: replacing, data: data, onLimit: anchor.onLimit)
    }
}

private struct WorkoutSaveConfirmation: ViewModifier {
    @Environment(DataStore.self) private var data
    @Bindable var flow: WorkoutSaveFlow
    var anchorID: String?
    let onLimit: () -> Void

    private var presented: Binding<Bool> {
        Binding(get: { flow.candidate != nil && flow.confirmationAnchorID == anchorID },
                set: { visible in
                    if !visible, flow.confirmationAnchorID == anchorID {
                        flow.candidate = nil
                        flow.confirmationAnchorID = nil
                    }
                })
    }
    func body(content: Content) -> some View {
        content.confirmationDialog("Save to My Routines", isPresented: presented, titleVisibility: .hidden) {
            let plans = flow.candidate ?? []
            Button("Add to existing routines") { commit(plans, replacing: false) }
                .accessibilityIdentifier("routine.save.add")
            Button("Replace all routines", role: .destructive) { commit(plans, replacing: true) }
                .accessibilityIdentifier("routine.save.replace")
            Button("Cancel", role: .cancel) { presented.wrappedValue = false }
                .accessibilityIdentifier("routine.save.cancel")
        }
    }

    private func commit(_ plans: [Plan], replacing: Bool) {
        flow.commit(plans, replacing: replacing, data: data, onLimit: onLimit)
    }

}

extension View {
    func workoutSaveConfirmation(flow: WorkoutSaveFlow, anchorID: String? = nil, onLimit: @escaping () -> Void) -> some View {
        modifier(WorkoutSaveConfirmation(flow: flow, anchorID: anchorID, onLimit: onLimit))
    }
}
