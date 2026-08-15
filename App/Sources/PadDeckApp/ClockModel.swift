import Foundation

@MainActor
final class ClockModel: ObservableObject {
    @Published var timeText = ""
    @Published var dateText = ""

    private let timeFormatter: DateFormatter
    private let dateFormatter: DateFormatter
    private var timer: Timer?

    init() {
        timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "ko_KR")
        timeFormatter.dateFormat = "HH:mm:ss"

        dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "ko_KR")
        dateFormatter.dateFormat = "M월 d일 EEEE"

        update()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
    }

    private func update() {
        let now = Date()
        timeText = timeFormatter.string(from: now)
        dateText = dateFormatter.string(from: now)
    }
}
