import MeetSpaceDesignSystem

/// Возвращает число участников с подходящей формой существительного.
/// - Parameter count: Количество участников чата, встречи или записи.
func participantCountText(_ count: Int) -> String {
    let noun: String = switch (count % 100, count % 10) {
    case (11...14, _): "участников"
    case (_, 1): "участник"
    case (_, 2...4): "участника"
    default: "участников"
    }
    return "\(count) \(tr(noun))"
}
