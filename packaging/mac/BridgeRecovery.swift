import Foundation

// Only the app's own Process receives a recovery request. Never signal a PID
// obtained from a port scan or an HTTP response.
struct BridgeRecovery {
    enum Action { case wait, launch, recycle }
    private var launches: [TimeInterval] = []
    private var lastRecycle: TimeInterval?
    private var misses = 0
    private var lastLaunch: TimeInterval?

    mutating func launched(at now: TimeInterval) {
        lastLaunch = now
        launches.append(now)
        misses = 0
    }

    mutating func check(now: TimeInterval, owned: Bool, online: Bool, idle: Bool,
                        blocked: Bool, activationFailures: Int) -> Action {
        launches.removeAll { now - $0 >= 120 }
        misses = online || blocked ? 0 : min(10, misses + 1)
        guard !blocked, launches.count < 4 else { return .wait }
        if !owned {
            guard !online, lastLaunch == nil || misses >= 2 else { return .wait }
            return .launch
        }
        guard lastRecycle.map({ now - $0 >= 120 }) ?? true else { return .wait }
        if (online && idle && activationFailures >= 3) ||
            (!online && misses >= 4 && now - (lastLaunch ?? now) >= 15) {
            lastRecycle = now
            return .recycle
        }
        return .wait
    }
}
