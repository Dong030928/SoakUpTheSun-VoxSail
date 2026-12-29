/// With local timekeeping the user can choose zero for no app-imposed deadline.
struct LocalCallClock: Sendable {
    let seconds: Int
    let local: Bool
    var unlimited: Bool { local && seconds == 0 }
    static func valid(_ seconds: Int) -> Bool { [0, 30, 60, 120, 180, 300].contains(seconds) }
    func display(elapsed: Duration) -> Int? {
        let elapsedSeconds = max(0, Int(elapsed.components.seconds))
        if unlimited { return elapsedSeconds }
        return elapsedSeconds < seconds ? seconds - elapsedSeconds : nil
    }
}
