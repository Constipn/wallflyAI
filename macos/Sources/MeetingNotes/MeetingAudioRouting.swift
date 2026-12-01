import AppKit
import ApplicationServices
import TeamsDetectionKit

enum MeetingAudioChoice: Hashable {
    case automatic
    case manual(String)
}

struct RecordingAudioSelection {
    /// A session copy: never persist the resolved source over the user's choice.
    var settings: AppSettings
    var explanation = ""
    /// What the Teams detection decided for this attempt; nil when it did not look.
    var teamsCall: Bool?
    var teamsProbe: TeamsAudioDetection?

    var namesWanted: Bool { settings.teamsSpeakerNames }
    /// Names depend on the call, not on the audio source: a detected call or Teams chosen as the source.
    var namesActive: Bool { namesWanted && (teamsCall == true || settings.usesTeamsNames) }
    func openAIModel(for speaker: Speaker) -> String { settings.openAIModel(for: speaker, teamsNames: namesActive) }
    var transcriptionStatus: String { settings.transcriptionStatus(teamsNames: namesActive) }

    var displayName: String {
        let id = settings.audioSourceBundleID
        if id.isEmpty { return "All system audio" }
        if id == TeamsAccessibility.bundleID { return "Microsoft Teams" }
        return MeetingAudioSource.runningApplications().first { $0.id == id }?.name ?? id
    }

    func fallingBackToSystem() -> Self {
        var fallback = self
        fallback.settings.audioSourceBundleID = ""
        fallback.explanation = "Teams audio is no longer available · Using system audio"
        return fallback
    }
}

enum TeamsAudioDetection: Equatable {
    case active, absent, notRunning, needsAccessibility, unknown
}

/// Owns the stateful AX reader on one serial queue; no traversal on the UI thread.
final class TeamsAudioProbe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.constipn.wallfly.audio-selection", qos: .userInitiated)
    private let reader = TeamsCallReader()

    func sample() async -> TeamsAudioDetection {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let result: TeamsAudioDetection
                if NSRunningApplication.runningApplications(withBundleIdentifier: TeamsStructure.bundleID).isEmpty {
                    result = .notRunning
                } else if !AXIsProcessTrusted() {
                    result = .needsAccessibility
                } else {
                    switch reader.sample().sample {
                    case .active: result = .active
                    case .absent: result = .absent
                    case .notRunning: result = .notRunning
                    case .unknown: result = .unknown
                    }
                }
                continuation.resume(returning: result)
            }
        }
    }

    func callAudio() async -> TeamsCallAudio? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: TeamsAudioSessions.read()) }
        }
    }
}

@MainActor
final class MeetingAudioRouting {
    private let sample: () async -> TeamsAudioDetection
    private let now: () -> TimeInterval
    private let pause: () async throws -> Void
    private let timeout: TimeInterval

    init(sample: (() async -> TeamsAudioDetection)? = nil,
         timeout: TimeInterval = 2,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         pause: @escaping () async throws -> Void = { try await Task.sleep(for: .milliseconds(150)) }) {
        let probe = TeamsAudioProbe()
        self.sample = sample ?? { await probe.sample() }
        self.timeout = timeout; self.now = now; self.pause = pause
    }

    func resolve(settings: AppSettings) async throws -> RecordingAudioSelection {
        try Task.checkCancellation()
        guard settings.automaticMeetingAudioSource else {
            // A manual source stays as chosen. Chunked providers decide word times when their pipelines are built,
            // so they look for a call first; Deepgram always has word times and the recording watch finds a call later.
            guard settings.teamsSpeakerNames, !settings.usesTeamsNames, settings.transcriptionProvider != .deepgram else {
                return .init(settings: settings)
            }
            let detection = try await detectCall()
            return .init(settings: settings, teamsCall: Self.call(detection), teamsProbe: detection)
        }
        var session = settings
        session.automaticMeetingAudioSource = false
        session.audioSourceBundleID = ""
        let detection = try await detectCall()
        var selection = RecordingAudioSelection(settings: session, teamsCall: Self.call(detection), teamsProbe: detection)
        switch detection {
        case .active: selection.settings.audioSourceBundleID = TeamsAccessibility.bundleID
        case .absent, .notRunning: break
        case .needsAccessibility: selection.explanation = "Teams detection needs Accessibility access · Using system audio"
        case .unknown: selection.explanation = "Teams meeting cannot be reliably detected · Using system audio"
        }
        return selection
    }

    /// Samples until positive evidence or the deadline; unreadable samples are retried.
    private func detectCall() async throws -> TeamsAudioDetection {
        let deadline = now() + timeout
        while true {
            let detection = await sample()
            try Task.checkCancellation()
            if detection != .unknown || now() >= deadline { return detection }
            try await pause()
        }
    }
    private static func call(_ detection: TeamsAudioDetection) -> Bool? {
        switch detection {
        case .active: return true
        case .absent, .notRunning: return false
        case .unknown, .needsAccessibility: return nil
        }
    }

    /// Retry only a missing app source before its capture clock has started.
    /// The caller tears down the unstarted attempt before throwing this error.
    func start(settings: AppSettings, attempt: (RecordingAudioSelection) async throws -> Void) async throws {
        let selection = try await resolve(settings: settings)
        do { try await attempt(selection) }
        catch let error as MeetingAudioSourceUnavailable {
            try Task.checkCancellation()
            guard settings.automaticMeetingAudioSource,
                  selection.settings.audioSourceBundleID == TeamsAccessibility.bundleID else { throw error }
            try await attempt(selection.fallingBackToSystem())
        }
    }
}
