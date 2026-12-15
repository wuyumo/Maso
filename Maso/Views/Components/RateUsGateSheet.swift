import SwiftUI

/// 关键里程碑（练满 3 个训练日、生命周期只出现一次）之后弹出的评分门。
/// 系统 `requestReview` 没有"不满意"通道，直接把负面情绪导回我们的反馈链路，
/// 而不是让用户在 App Store 留下差评：
///   - 满意 → 调系统评分（Apple 每年限 3 次，弹不弹由系统决定）
///   - 不满意 → 打开 FeedbackSheet（本地队列 → 每周摘要邮件，见 FeedbackStore）
///   - 都不是 → "Maybe later"，生命周期内不再打扰（flag 已在 shouldOfferReview 消费）。
struct RateUsGateSheet: View {
    var onRate: () -> Void
    var onFeedback: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "star.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(MasoColor.accent)
                .padding(.top, 10)
            Text("Enjoying Masso?")
                .font(.title2.weight(.semibold))
                .foregroundStyle(MasoColor.text)
            Text("If Masso is helping your training, a quick rating on the App Store helps more people find it. If something's wrong, tell us instead — we read everything.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 12) {
                PrimaryActionButton(title: "Rate on the App Store", icon: "star") {
                    Analytics.shared.track("review_gate_rate")
                    dismiss()
                    onRate()
                }
                .accessibilityIdentifier("review.gate.rate")
                Button {
                    Analytics.shared.track("review_gate_feedback")
                    dismiss()
                    onFeedback()
                } label: {
                    Text("Send feedback instead")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MasoColor.accent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("review.gate.feedback")
                Button {
                    dismiss()
                } label: {
                    Text("Maybe later")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("review.gate.later")
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, MasoMetrics.pagePaddingHorizontal)
        .padding(.bottom, 24)
        .presentationDragIndicator(.visible)
        .presentationBackground(MasoColor.background)
    }
}
