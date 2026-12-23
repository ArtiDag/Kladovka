import AppKit
import SwiftUI

private struct RecordingAuditFailure: Error { let message: String }

@MainActor func runAuditRecordingChecks() async throws {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw RecordingAuditFailure(message: message) }
    }
    func peek(_ style: Peek.Style, _ title: String) -> Peek {
        Peek(style: style, title: title, subtitle: "", icon: "bell", tint: .white)
    }

    var queue = DeferredPeekQueue()
    let timer = peek(.timer, "Timer ended"), mail = peek(.mail, "New mail")
    queue.append(timer); queue.append(mail); queue.append(peek(.track, "Unimportant track"))
    queue.append(peek(.screenshot, "Screenshot on shelf"))
    try check(queue.items.count == 2, "Transient music and screenshot notices should not fill the recording queue")
    try check(queue.next()?.id == timer.id && queue.next()?.id == mail.id && queue.next() == nil,
              "Deferred actionable events must be delivered in order")
    for index in 0..<12 { queue.append(peek(.warning, "Warning \(index)")) }
    try check(queue.items.count == 10 && queue.items.first?.title == "Warning 2", "Deferred queue must be bounded")
    var headphones = peek(.headphones, "AirPods Pro")
    headphones.battery = HeadphonesBattery(name: "AirPods Pro")
    queue.append(headphones)
    queue.updateHeadphones(.init(name: "AirPods Pro", left: 91, right: 92, caseLevel: 93))
    try check(queue.items.last?.battery?.caseLevel == 93 && queue.items.last?.percent == 91,
              "Battery updates must reach an AirPods card waiting behind Stop")

    let beginning = Date(timeIntervalSince1970: 1_000)
    let interval = DateInterval(start: beginning, duration: 100)
    let home = URL(fileURLWithPath: "/Users/example/Desktop/record.mov")
    let external = URL(fileURLWithPath: "/Volumes/Video/Capture/record.mov")
    try check(RecordingFileMatch.localURL(urlValue: nil, pathValue: external.path) == external,
              "Local Spotlight path without kMDItemURL must resolve to a file URL")
    try check(RecordingFileMatch.localURL(urlValue: home, pathValue: nil) == home,
              "Metadata file URLs must remain supported")
    try check(RecordingFileMatch.localURL(urlValue: URL(string: "https://example.invalid/video.mov"), pathValue: nil) == nil
              && RecordingFileMatch.localURL(urlValue: nil, pathValue: "relative.mov") == nil,
              "Metadata recovery must reject web URLs and relative paths")
    func candidate(_ url: URL, created: Date? = nil, bytes: Int64 = 1_024, regular: Bool = true) -> RecordingFileMatch.Candidate {
        .init(url: url, created: created ?? beginning, bytes: bytes, isRegularFile: regular)
    }
    try check(RecordingFileMatch.candidates([candidate(external)], during: interval) == [external],
              "A valid recording outside home must remain eligible")
    let scopes = RecordingFileMatch.scopes(destination: external.deletingLastPathComponent())
    try check(scopes.contains { ($0 as? String) == NSMetadataQueryLocalComputerScope }, "Search must include local external volumes")
    try check(scopes.contains { ($0 as? String) == "/Volumes/Video/Capture" }, "Configured native destination must be searched")
    try check(RecordingFileMatch.candidates([candidate(home, created: beginning.addingTimeInterval(-1)),
                                           candidate(home, bytes: 0), candidate(home, regular: false),
                                           candidate(home.deletingPathExtension().appendingPathExtension("png"))], during: interval).isEmpty,
              "Old, unfinished and non-video results must be rejected")
    try check(RecordingFileMatch.candidates([candidate(home), candidate(external)], during: interval).count == 2,
              "Ambiguous candidates must not be reduced to the first filename")
    try check(RecordingFileMatch.candidates([candidate(home), candidate(home)], during: interval) == [home],
              "Duplicate metadata results for the same URL must not be ambiguous")
    try check(!RecordingControlMatch.isStop(label: "Общий доступ к окну", role: kAXMenuBarItemRole, enabled: true)
              && !RecordingControlMatch.isStop(label: "Stop sharing screen", role: kAXButtonRole, enabled: true)
              && !RecordingControlMatch.isStop(label: "Record Selected Portion", role: kAXButtonRole, enabled: true),
              "Window sharing and the Screenshot toolbar must never count as a native recording")
    try check(!RecordingStopFallback.allowsShortcut(sameNativeRecorder: false, observation: .active)
              && !RecordingStopFallback.allowsShortcut(sameNativeRecorder: false, observation: .unavailable)
              && !RecordingStopFallback.allowsShortcut(sameNativeRecorder: true, observation: .absent)
              && !RecordingStopFallback.allowsShortcut(sameNativeRecorder: true, observation: .ended)
              && RecordingStopFallback.allowsShortcut(sameNativeRecorder: true, observation: .unavailable),
              "The native Stop shortcut requires the same positively identified capture, never a toolbar, ended or replaced recorder")

    let monitor = SystemRecordingMonitor(observe: false, enabled: { true }, permission: { true }, read: { true }, stop: { false })
    monitor.update(active: true, now: beginning)
    try check(monitor.isRecording, "Active recording must retain its native session")
    monitor.stopRecording()
    for _ in 0..<100 where monitor.error == nil { await Task.yield() }
    try check(monitor.error != nil && monitor.isRecording,
              "Failed stopping must retain capture and expose an explanation for Stop")
    monitor.update(active: false, finished: false)
    monitor.stop()

    var confirmedState = RecordingObservation.active
    let confirmed = SystemRecordingMonitor(observe: false, enabled: { true }, permission: { true },
                                          stop: { confirmedState = .ended; return true },
                                          observation: { confirmedState }, observeFiles: false)
    confirmed.update(active: true, now: beginning)
    confirmed.stopRecording()
    for _ in 0..<100 where confirmed.isRecording { try await Task.sleep(nanoseconds: 10_000_000) }
    try check(!confirmed.isRecording && !confirmed.isStopping && confirmed.error == nil && confirmed.resultState == .searching,
              "Stop must confirm the native recorder's exit directly even without the one-second timer")
    confirmed.stop()

    var stopObservations = 0
    var finishEvents = 0
    let slowSave = SystemRecordingMonitor(observe: false, enabled: { true }, permission: { true }, stop: { true },
                                         observation: {
                                             stopObservations += 1
                                             return stopObservations > 12 ? .ended : .active
                                         }, observeFiles: false, stopPollingInterval: .milliseconds(10))
    slowSave.onFinished = { finishEvents += 1 }
    let slowStart = Date().addingTimeInterval(-30)
    slowSave.update(active: true, now: slowStart)
    slowSave.stopRecording()
    try check(slowSave.isStopping && slowSave.elapsed(at: slowStart.addingTimeInterval(60)) == slowSave.elapsed(at: slowStart.addingTimeInterval(120)),
              "The displayed timer must pause while the system confirms Stop")
    for _ in 0..<100 where slowSave.isRecording && slowSave.error == nil {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    try check(stopObservations == 13 && !slowSave.isRecording && slowSave.error == nil && finishEvents == 1,
              "Saving a stopped recording beyond the old polling window must finish without a false Stop error")
    slowSave.stop()

    var agentActive = true
    var observedAgent = false
    let preparing = SystemRecordingMonitor(observe: false, enabled: { true }, permission: { true },
                                           read: { false }, observeFiles: false,
                                           captureAgentIsRunning: { observedAgent = true; return agentActive })
    var captureHidden: [Bool] = []
    preparing.onPreparationChange = { [weak preparing] in
        if let preparing { captureHidden.append(preparing.isPreparingCapture || preparing.isRecording) }
    }
    preparing.prepareNativeCapture()
    try check(preparing.isPreparingCapture && !preparing.isRecording && captureHidden == [true],
              "Hide windows at the system shortcut, before a native Stop control is visible")
    for _ in 0..<20 where !observedAgent { await Task.yield() }
    try check(observedAgent, "The preparation must track the native agent")
    agentActive = false
    for _ in 0..<60 where preparing.isPreparingCapture { try await Task.sleep(nanoseconds: 10_000_000) }
    try check(!preparing.isPreparingCapture && captureHidden == [true, false],
              "Cancelling the toolbar restores overlays without posting a recording result")
    agentActive = true
    preparing.prepareNativeCapture()
    preparing.update(active: true, now: beginning)
    try check(!preparing.isPreparingCapture && preparing.isRecording && captureHidden.suffix(2) == [true, true],
              "Handing off from preparation to recording must keep windows hidden")
    preparing.update(active: false, finished: false)
    preparing.stop()

    let alreadyEnded = SystemRecordingMonitor(observe: false, enabled: { true }, permission: { true },
                                             stop: { false }, observation: { .ended }, observeFiles: false)
    alreadyEnded.update(active: true, now: beginning)
    alreadyEnded.stopRecording()
    for _ in 0..<100 where alreadyEnded.isRecording { await Task.yield() }
    try check(!alreadyEnded.isRecording && alreadyEnded.error == nil && alreadyEnded.resultState == .searching,
              "A recorder that exits before AXPress must not leave a false Stop failure")
    alreadyEnded.stop()

    var finishOldStop: CheckedContinuation<Bool, Never>?
    let raced = SystemRecordingMonitor(observe: false, enabled: { true }, permission: { true }, read: { true }, stop: {
        await withCheckedContinuation { finishOldStop = $0 }
    })
    raced.update(active: true, now: beginning)
    raced.stopRecording()
    for _ in 0..<100 where finishOldStop == nil { await Task.yield() }
    try check(finishOldStop != nil, "Race fixture did not start Stop")
    raced.update(active: false, finished: false)
    raced.update(active: true, now: beginning.addingTimeInterval(10))
    finishOldStop?.resume(returning: false)
    for _ in 0..<10 { await Task.yield() }
    try check(raced.isRecording && raced.error == nil && !raced.isStopping,
              "An ended capture's Stop callback must not fail or alter the next capture")
    raced.update(active: false, finished: false)
    raced.stop()

    let continuity = SystemRecordingMonitor(observe: false, enabled: { true }, permission: { true },
                                            read: { true }, stop: { false }, observeFiles: false)
    var events: [Bool] = []
    var finishes = 0
    continuity.onChange = { events.append($0) }
    continuity.onFinished = { finishes += 1 }
    continuity.processObservation(.active, now: beginning)
    continuity.processObservation(.absent, now: beginning.addingTimeInterval(60))
    continuity.processObservation(.unavailable, now: beginning.addingTimeInterval(61))
    continuity.processObservation(.unavailable, now: beginning.addingTimeInterval(75))
    try check(continuity.isRecording && continuity.startedAt == beginning && continuity.statusUnavailable,
              "AX failure must preserve the original capture and expose uncertainty, not announce completion")
    continuity.processObservation(.active, now: beginning.addingTimeInterval(100))
    try check(continuity.startedAt == beginning && continuity.elapsed(at: beginning.addingTimeInterval(100)) == 100
              && !continuity.statusUnavailable && events == [true],
              "A recovered Stop must not restart the same recording's clock or produce another start event")
    continuity.processObservation(.absent, now: beginning.addingTimeInterval(110))
    continuity.processObservation(.active, now: beginning.addingTimeInterval(111))
    try check(events == [true] && continuity.startedAt == beginning, "Brief healthy AX absence must be debounced")
    continuity.processObservation(.absent, now: beginning.addingTimeInterval(120))
    continuity.processObservation(.absent, now: beginning.addingTimeInterval(121))
    try check(continuity.isRecording, "Actual completion needs continuous healthy absence")
    continuity.processObservation(.absent, now: beginning.addingTimeInterval(122))
    try check(!continuity.isRecording && continuity.resultState == .searching && events == [true, false] && finishes == 1,
              "A genuine ended capture must transition promptly to finding its file")
    continuity.processObservation(.active, now: beginning.addingTimeInterval(130))
    try check(continuity.startedAt == beginning.addingTimeInterval(130) && events == [true, false, true],
              "A separately confirmed next recording must get a new clock")
    continuity.processObservation(.unavailable, now: beginning.addingTimeInterval(131))
    continuity.processObservation(.unavailable, now: beginning.addingTimeInterval(145))
    continuity.dismissUnavailableStatus()
    try check(!continuity.isRecording && continuity.resultState == .idle && events == [true, false, true, false] && finishes == 1,
              "A prolonged unavailable status must be dismissible without pretending a file was saved")
    continuity.stop()
}
