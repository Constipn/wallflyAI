import Foundation

/// One recording attempt (start or resume) of a meeting: sources, services, what the Teams detection saw
/// and why the attempt ended. IDs, device names and status strings only, never transcript text.
/// JSON names match the other app reading this library format.
struct RecordingSessionInfo: Codable, Equatable, Identifiable {
    struct Device: Codable, Equatable {
        var id: String
        var name: String?
    }
    struct SourceSwitch: Codable, Equatable {
        /// Meeting time in seconds.
        var at: Double
        var from: String?
        var to: String?
        var device: String?
        var deviceId: String?
        var reason: String
    }
    static let maxRecordedSwitches = 200

    /// The attempt's archive prefix (`<id>-me.caf`).
    var id: UUID
    var startedAt: Date
    /// Duration of earlier attempts: the meeting time at which this attempt starts.
    var meetingOffset: Double
    /// `teamsProcess`, `systemAudio` or `app` on this Mac.
    var audioKind: String?
    var othersMode: String?
    var automatic: Bool
    /// A Teams call was seen for this attempt, at the start or later; nil when nothing looked.
    var teamsCall: Bool?
    var teamsProbe: String?
    var explanation: String?
    var appName: String?
    var processId: Int?
    var renderDevice: Device?
    var microphone: Device?
    var transcriptionProvider: String?
    var transcriptionModel: String?
    var locale: String?
    var switches: [SourceSwitch]?
    var droppedSwitches: Int?
    /// Meeting time of the stop, rounded to milliseconds; missing while the attempt runs.
    var stoppedAt: Double?
    var stopReason: String?
    /// Only for `meeting ended`: why the automatic stop was taken.
    var stopEvidence: String?

    /// Keeps the first 200 switches and only counts the rest (a flapping device).
    mutating func addSwitch(_ change: SourceSwitch) {
        if (switches?.count ?? 0) < Self.maxRecordedSwitches { switches = (switches ?? []) + [change] }
        else { droppedSwitches = (droppedSwitches ?? 0) + 1 }
    }

    static func probeName(_ detection: TeamsAudioDetection?) -> String? {
        switch detection {
        case .active: return "Active"
        case .absent: return "Absent"
        case .notRunning: return "NotRunning"
        case .unknown: return "Unknown"
        case .needsAccessibility: return "Unavailable"
        case nil: return nil
        }
    }
    static func providerName(_ provider: TranscriptionProvider) -> String {
        switch provider {
        case .deepgram: return "Deepgram"
        case .openai: return "OpenAi"
        case .openWhispr: return "LocalWhisper"
        }
    }
}

enum RecordingStopReason: String {
    case manual
    case meetingEnded = "meeting ended"
    case sleep
    case pipelineFailed = "pipeline failed"
    case captureFailed = "capture failed"
    case quit
}

extension Meeting {
    static let resumedDiarizationMessage = "Recording was resumed; matching will follow after it stops."

    /// The line below the transcript for a run that failed or was skipped. A skip because the recording
    /// was resumed is temporary and not shown.
    var diarizationStatusLine: String? {
        guard let run = diarization else { return nil }
        let message = run.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch run.status {
        case .failed: return message.isEmpty ? nil : "Speaker matching failed · \(message)"
        case .skipped:
            if message == Self.resumedDiarizationMessage { return nil }
            return message.isEmpty ? "Speakers weren't told apart" : "Speakers weren't told apart: \(message)"
        case .running, .completed: return nil
        }
    }
}
