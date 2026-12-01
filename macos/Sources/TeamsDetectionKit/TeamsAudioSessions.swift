import CoreAudio
import Foundation

/// Audio activity of the Teams process tree, read from Core Audio process objects.
public struct TeamsCallAudio: Equatable, Sendable {
    /// A Teams process is playing audio right now.
    public var renderActive: Bool
    /// A Teams process holds an input stream open; a call keeps the microphone stream running.
    public var captureActive: Bool
    /// Teams owns an audio process object at all, i.e. could play the call.
    public var renderSession: Bool
    /// `render=… capture=…` with process names and IDs only.
    public var detail: String

    public init(renderActive: Bool, captureActive: Bool, renderSession: Bool, detail: String) {
        self.renderActive = renderActive; self.captureActive = captureActive
        self.renderSession = renderSession; self.detail = detail
    }
    public var active: Bool { renderActive || captureActive }
}

public enum TeamsAudioSessions {
    public struct ProcessAudio: Equatable, Sendable {
        public var pid: Int32
        public var bundleID: String
        public var input: Bool
        public var output: Bool
        public init(pid: Int32, bundleID: String, input: Bool, output: Bool) {
            self.pid = pid; self.bundleID = bundleID; self.input = input; self.output = output
        }
    }

    /// The main app and every helper (helper, module host, notification center). The call's audio
    /// belongs to a helper, never only to the main process.
    public static func isTeams(_ bundleID: String) -> Bool {
        bundleID == TeamsStructure.bundleID || bundleID.hasPrefix(TeamsStructure.bundleID + ".")
    }

    public static func summarize(_ processes: [ProcessAudio], excluding ownPID: Int32 = getpid()) -> TeamsCallAudio {
        let teams = processes.filter { $0.pid != ownPID && isTeams($0.bundleID) }
        func describe(_ active: (ProcessAudio) -> Bool) -> String {
            guard let first = teams.first(where: active) ?? teams.first else { return "none" }
            let name = first.bundleID == TeamsStructure.bundleID ? "teams" : String(first.bundleID.dropFirst(TeamsStructure.bundleID.count + 1))
            return "\(active(first) ? "active" : "inactive")(\(name)/\(first.pid))"
        }
        return TeamsCallAudio(renderActive: teams.contains(where: \.output), captureActive: teams.contains(where: \.input),
                              renderSession: !teams.isEmpty,
                              detail: "render=\(describe(\.output)) capture=\(describe(\.input))")
    }

    /// Nil only when the process list itself cannot be read; a Teams process without an audio object is readable and inactive.
    public static func read(excluding ownPID: Int32 = getpid()) -> TeamsCallAudio? {
        guard let objects = processObjects() else { return nil }
        let processes = objects.compactMap { object -> ProcessAudio? in
            // A process that exited between the list and this read is skipped.
            guard let bundleID = string(object, kAudioProcessPropertyBundleID), isTeams(bundleID),
                  let pid: pid_t = value(object, kAudioProcessPropertyPID) else { return nil }
            let input: UInt32 = value(object, kAudioProcessPropertyIsRunningInput) ?? 0
            let output: UInt32 = value(object, kAudioProcessPropertyIsRunningOutput) ?? 0
            return ProcessAudio(pid: pid, bundleID: bundleID, input: input != 0, output: output != 0)
        }
        return summarize(processes, excluding: ownPID)
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private static func processObjects() -> [AudioObjectID]? {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return nil }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
    private static func value<T: FixedWidthInteger>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = address(selector)
        var result: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr ? result : nil
    }
    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr, let result else { return nil }
        return result.takeRetainedValue() as String
    }
}

extension DetectionPolicy {
    /// While an announced call is open, an unrecognised meeting view with live Teams audio
    /// (for example during screen sharing) is not evidence that the call ended.
    public static func effectiveSample(_ sample: TeamsCallSample, callOpen: Bool,
                                       audio: () -> TeamsCallAudio?) -> TeamsCallSample {
        guard callOpen, case .absent = sample, audio()?.active == true else { return sample }
        return .unknown
    }
    public static let callAudioStatus = "Teams call audio active · meeting view not recognised"
}
