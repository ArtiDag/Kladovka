import AppKit

private struct AuditLockFailure: Error { let message: String }

@MainActor func runAuditLockChecks() async throws {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw AuditLockFailure(message: message) }
    }
    var creations = 0, shows = 0, adoptions: [Int] = [], hides = 0, destructions = 0
    let api = LockScreenSpace.API(connection: { 42 }, create: { _ in creations += 1; return 123 },
                                  level: { _, _, _ in 0 }, show: { _, _ in shows += 1 },
                                  adopt: { _, _, window in adoptions.append(window) },
                                  hide: { _, _ in hides += 1 }, destroy: { _, _ in destructions += 1 })
    let space = LockScreenSpace(api: api)
    try check(space.present(windowNumber: 987), "Initial lock window did not appear")
    for _ in 0..<120 {
        try check(space.present(windowNumber: 987), "An ordinary lock-window refresh failed")
    }
    try check(creations == 1 && shows == 1 && adoptions == [987],
              "Progress/model updates must not re-show or re-adopt the same window and restart native compositing")
    try check(space.present(windowNumber: 987, force: true), "Explicit wake repair failed")
    try check(creations == 1 && shows == 2 && adoptions == [987, 987],
              "An explicit wake repair must still re-show and re-adopt without leaking another Space")
    try check(space.present(windowNumber: 988), "Replacement lock window failed")
    try check(creations == 1 && shows == 3 && adoptions.last == 988,
              "A different window must be adopted even without force")
    space.hide(); space.hide()
    try check(hides == 1 && destructions == 1, "Unlock cleanup must happen exactly once")
    try check(space.present(windowNumber: 988), "Relocking did not restore presentation")
    try check(creations == 2 && shows == 4 && adoptions == [987, 987, 988, 988],
              "Unlock must invalidate presentation identity before the next lock")
    space.hide()
}
