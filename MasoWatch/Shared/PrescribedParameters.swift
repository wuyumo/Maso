import Foundation

/// Prescribed work: weight, then reps or duration, then total sets.
/// Chinese joins with `、`. English joins with commas. Missing parts are omitted.
enum PrescribedParameters {
    static func text(weight: String?, work: String?, sets: Int?, languageCode: String) -> String {
        let chinese = languageCode.hasPrefix("zh")
        var parts: [String] = []
        if let weight, !weight.isEmpty { parts.append(weight) }
        if let work, !work.isEmpty { parts.append(work) }
        if let sets {
            parts.append(chinese ? "\(sets) 个 sets" : "\(sets) sets")
        }
        return parts.joined(separator: chinese ? "、" : ", ")
    }

    static func slash(_ values: [String]) -> String? {
        let kept = values.filter { !$0.isEmpty }
        guard let first = kept.first else { return nil }
        if kept.allSatisfy({ $0 == first }) { return first }
        return kept.joined(separator: "/")
    }

    static func weightSlot(numbers: [String], unit: String) -> String? {
        guard let joined = slash(numbers) else { return nil }
        return "\(joined) \(unit)"
    }

    static func repsPhrase(_ joined: String, languageCode: String) -> String {
        languageCode.hasPrefix("zh") ? "\(joined) 个 reps" : "\(joined) reps"
    }

    static func durationLabel(_ seconds: Int) -> String {
        if seconds >= 60 {
            let minutes = seconds / 60
            let remainder = seconds % 60
            return remainder == 0 ? "\(minutes)m" : "\(minutes)m \(remainder)s"
        }
        return "\(seconds)s"
    }
}
