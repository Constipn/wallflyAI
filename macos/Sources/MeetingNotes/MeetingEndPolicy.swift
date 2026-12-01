import Foundation
import TeamsDetectionKit

/// Detects the end of a Teams call during a recording. Never ends a recording that did not
/// first see an active call, so in-person meetings are left alone.
struct MeetingEndPolicy: Equatable {
    static let requiredActiveSamples = 2
    static let requiredAbsence: TimeInterval = 10

    private(set) var isArmed = false
    private(set) var hasEnded = false
    private var activeSamples = 0
    private var absentSince: TimeInterval?

    /// Returns true exactly once, when the call has been gone long enough.
    mutating func observe(_ sample: TeamsAudioDetection, at time: TimeInterval) -> Bool {
        guard !hasEnded else { return false }
        switch sample {
        case .active:
            absentSince = nil
            activeSamples = min(Self.requiredActiveSamples, activeSamples + 1)
            if activeSamples >= Self.requiredActiveSamples { isArmed = true }
        case .absent, .notRunning:
            if !isArmed { activeSamples = 0; return false }
            if absentSince == nil { absentSince = time }
            if time - (absentSince ?? time) >= Self.requiredAbsence { hasEnded = true; return true }
        case .unknown, .needsAccessibility:
            absentSince = nil
            if !isArmed { activeSamples = 0 }
        }
        return false
    }

    /// The caller found evidence that the call still runs: the absence stays remembered and the policy
    /// fires again at the next absent sample. An active or unknown sample forgets it as usual.
    mutating func veto() {
        if hasEnded && absentSince != nil { hasEnded = false }
    }

    func absence(at time: TimeInterval) -> TimeInterval? { absentSince.map { time - $0 } }
}

/// The UI reading alone never ends a recording: a missing leave control (for example while sharing
/// the screen) must be confirmed by silent Teams audio sessions and silent meeting audio.
enum MeetingEndJudge {
    static let audioWindow: TimeInterval = 10
    static let othersAudibleMinimum: TimeInterval = 1

    enum Judgement: Equatable {
        case stop(evidence: String)
        case deferred(reason: String, evidence: String)
    }

    /// `audio` is not read when Teams is not running; nil means the sessions could not be read.
    static func judge(sample: TeamsAudioDetection, absentFor: TimeInterval, audio: TeamsCallAudio?,
                      othersAudible: Double) -> Judgement {
        let seconds = Int(absentFor.rounded())
        if sample == .notRunning { return .stop(evidence: "ui=NotRunning for \(seconds)s; Teams not running") }
        let ui = "ui=Absent for \(seconds)s"
        guard let audio else { return .deferred(reason: "audio sessions unreadable", evidence: "\(ui); audio sessions unreadable") }
        let evidence = "\(ui); \(audio.detail); others=\(String(format: "%.1f", othersAudible))s audible in \(Int(audioWindow))s"
        var reasons: [String] = []
        if audio.renderActive { reasons.append("render") }
        if audio.captureActive { reasons.append("capture") }
        if audio.renderSession && othersAudible >= othersAudibleMinimum { reasons.append("others audible") }
        return reasons.isEmpty ? .stop(evidence: evidence) : .deferred(reason: reasons.joined(separator: "/"), evidence: evidence)
    }
}

/// Sampling hooks of the end-of-meeting watch; replaced in tests.
struct MeetingEndWatch {
    var sample: () async -> TeamsAudioDetection
    /// Audio sessions of the Teams process tree; nil when they cannot be read.
    var audio: () async -> TeamsCallAudio?
    var pause: () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Seconds of audible meeting audio in the given window; nil reads the store's own counter.
    var othersAudibleSeconds: ((TimeInterval) -> Double)? = nil
}
