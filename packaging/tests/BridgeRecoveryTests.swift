import Foundation

@main struct Tests {
    static func main() {
        var r = BridgeRecovery()
        func check(_ t: Double, owned: Bool = true, online: Bool = true, idle: Bool = true,
                   blocked: Bool = false, failures: Int = 0) -> BridgeRecovery.Action {
            r.check(now: t, owned: owned, online: online, idle: idle, blocked: blocked, activationFailures: failures)
        }
        precondition(check(0,owned:false,online:false) == .launch)
        r.launched(at:0)
        precondition(check(3,failures:2) == .wait)
        precondition(check(6,idle:false,failures:3) == .wait)
        precondition(check(9,blocked:true,failures:3) == .wait)
        precondition(check(12,owned:false,failures:3) == .wait)
        precondition(check(15,failures:3) == .recycle)
        precondition(check(18,owned:false,online:false) == .wait)
        precondition(check(21,owned:false,online:false) == .launch)
        r.launched(at:21)
        precondition(check(24,failures:3) == .wait)
        r.launched(at:27)
        r.launched(at:33)
        precondition(check(36,owned:false,online:false) == .wait)
        precondition(check(39,owned:false,online:false) == .wait)
        precondition(check(160,owned:false,online:false) == .launch)
        r.launched(at:160)
        for t in [163.0,166,169,172] { precondition(check(t,online:false) == .wait) }
        precondition(check(175,online:false) == .recycle)
        print("Bridge recovery policy OK")
    }
}
