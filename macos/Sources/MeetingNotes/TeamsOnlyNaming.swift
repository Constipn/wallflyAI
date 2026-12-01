import Foundation

/// Start values of the "Teams first" decision; still to be confirmed with real calls.
struct TeamsNamingOptions: Equatable {
    var minNamedShare = 0.85
    var maxAmbiguousShare = 0.02
    var maxUnreadableSeconds: TimeInterval = 30
    var flowGap: TimeInterval = 2.0
    var maxUnresolvedShare = 0.02
}

/// Decides whether the Teams names alone label the remote track well enough, so that no acoustic run is needed.
/// One Teams tile is one speaker named like the tile. Pure data logic on the meeting JSON, no audio.
enum TeamsOnlyNaming {
    enum Reason: String {
        case sufficient, singleTile, noOthersWords, noTeamsEvidence, tooFewNamedWords, tooMuchAmbiguity, teamsUnreadable, unresolvedWords
        var isSufficient: Bool { self == .sufficient || self == .singleTile }
    }
    enum Source: Equatable { case manual, teams, inherited, unresolved }
    struct WordRef: Hashable { var segment: Int; var word: Int }
    struct Assignment: Equatable { var participantID: UUID?; var source: Source }

    struct Decision {
        var reason: Reason
        var words = 0
        var namedShare = 0.0
        var ambiguousShare = 0.0
        var longestUnreadable: TimeInterval = 0
        var unresolvedShare = 0.0
        var remoteTiles = 0
        /// Filled only for a sufficient decision.
        var assignment: [WordRef: Assignment] = [:]
        var isSufficient: Bool { reason.isSufficient }

        /// Numbers only, never names.
        func describe() -> String {
            func f(_ value: Double) -> String { String(format: "%.3f", value) }
            return "teamsOnly=\(isSufficient ? "yes" : "no") reason=\(reason.rawValue) words=\(words) named=\(f(namedShare)) "
                + "ambiguous=\(f(ambiguousShare)) longestUnreadable=\(String(format: "%.1f", longestUnreadable))s unresolved=\(f(unresolvedShare)) tiles=\(remoteTiles)"
        }
    }

    private struct Item {
        var ref: WordRef
        var start: TimeInterval
        var end: TimeInterval
        var label: UUID?
        var manual: Bool
    }
    private static let tolerance = 1e-6

    static func decide(_ meeting: Meeting, options: TeamsNamingOptions = .init()) -> Decision {
        let tiles = (meeting.participants ?? []).filter { !($0.sourceKey ?? "").isEmpty && !($0.sourceKey ?? "").hasPrefix(Meeting.acousticSourceKeyPrefix) }
        let tileIDs = Set(tiles.map(\.id))
        let remoteTiles = Set(tiles.map { TeamsAttributionSession.normalized($0.name) }).count
        var items: [Item] = []
        for (segmentIndex, segment) in meeting.transcript.enumerated() where segment.speaker == .others {
            for (wordIndex, word) in (segment.words ?? []).enumerated() where word.start.isFinite && word.end.isFinite {
                let manual = word.attribution == .manual
                var label = manual ? word.participantID : (word.utteranceParticipantID ?? (word.acousticSpeaker == nil ? word.participantID : nil))
                if !manual, let candidate = label, !tileIDs.contains(candidate) { label = nil }
                items.append(Item(ref: WordRef(segment: segmentIndex, word: wordIndex), start: segment.offset + word.start,
                                  end: segment.offset + max(word.start, word.end), label: label, manual: manual))
            }
        }
        items.sort { ($0.start, $0.end, $0.ref.segment, $0.ref.word) < ($1.start, $1.end, $1.ref.segment, $1.ref.word) }
        var decision = Decision(reason: .noOthersWords, words: items.count, remoteTiles: remoteTiles)
        guard !items.isEmpty else { return decision }
        let timeline = meeting.speakerTimeline ?? []
        let count = Double(items.count)
        decision.namedShare = Double(items.filter { $0.label != nil }.count) / count
        decision.ambiguousShare = ambiguousShare(items, timeline: timeline)
        decision.longestUnreadable = longestUnreadable(items, timeline: timeline)

        if remoteTiles == 1, let first = tiles.first {
            decision.reason = .singleTile
            for item in items {
                decision.assignment[item.ref] = item.manual ? Assignment(participantID: item.label, source: .manual) : Assignment(participantID: first.id, source: .teams)
            }
            return decision
        }
        let inherited = inherit(items, flowGap: options.flowGap)
        decision.unresolvedShare = Double(inherited.values.filter { $0.source == .unresolved }.count) / count
        if remoteTiles == 0 || timeline.isEmpty { decision.reason = .noTeamsEvidence }
        else if decision.namedShare < options.minNamedShare - 1e-9 { decision.reason = .tooFewNamedWords }
        else if decision.ambiguousShare >= options.maxAmbiguousShare - 1e-9 { decision.reason = .tooMuchAmbiguity }
        else if decision.longestUnreadable > options.maxUnreadableSeconds + 1e-9 { decision.reason = .teamsUnreadable }
        else if decision.unresolvedShare > options.maxUnresolvedShare + 1e-9 { decision.reason = .unresolvedWords }
        else { decision.reason = .sufficient; decision.assignment = inherited }
        return decision
    }

    /// Writes a sufficient decision into the words: the Teams name, no acoustic identity. Manual words never change.
    /// Returns the number of changed words.
    @discardableResult
    static func apply(_ decision: Decision, to meeting: inout Meeting) -> Int {
        precondition(decision.isSufficient, "Only a sufficient decision is applied")
        var changed = 0
        for (ref, assignment) in decision.assignment where assignment.source != .manual {
            guard var word = meeting.transcript[ref.segment].words?[ref.word], word.attribution != .manual else { continue }
            // Keep the Phase-1 label before it is overwritten.
            if word.utteranceParticipantID == nil && word.acousticSpeaker == nil { word.utteranceParticipantID = word.participantID }
            let attribution: SpeakerAttribution? = assignment.participantID == nil ? nil : .teamsAX
            if word.participantID != assignment.participantID || word.attribution != attribution || word.acousticSpeaker != nil { changed += 1 }
            word.participantID = assignment.participantID
            word.attribution = attribution
            word.acousticSpeaker = nil
            meeting.transcript[ref.segment].words?[ref.word] = word
        }
        return changed
    }

    /// Words keep talking: an unnamed word takes the nearest named word of its speech flow (gap ≤ `flowGap`),
    /// the earlier one on a tie.
    private static func inherit(_ items: [Item], flowGap: TimeInterval) -> [WordRef: Assignment] {
        var result: [WordRef: Assignment] = [:]
        var groups: [[Int]] = []
        var flowEnd = -Double.infinity
        for (index, item) in items.enumerated() {
            if groups.isEmpty || item.start - flowEnd > flowGap + 1e-9 { groups.append([index]); flowEnd = item.end }
            else { groups[groups.count - 1].append(index); flowEnd = max(flowEnd, item.end) }
        }
        for group in groups {
            for (position, index) in group.enumerated() {
                let item = items[index]
                if item.manual { result[item.ref] = Assignment(participantID: item.label, source: .manual); continue }
                if item.label != nil { result[item.ref] = Assignment(participantID: item.label, source: .teams); continue }
                let left = group[..<position].last { items[$0].label != nil }
                let right = group[(position + 1)...].first { items[$0].label != nil }
                let choice: Int?
                switch (left, right) {
                case let (left?, right?):
                    choice = max(0, item.start - items[left].end) <= max(0, items[right].start - item.end) ? left : right
                case let (left?, nil): choice = left
                case let (nil, right?): choice = right
                case (nil, nil): choice = nil
                }
                result[item.ref] = choice.map { Assignment(participantID: items[$0].label, source: .inherited) }
                    ?? Assignment(participantID: nil, source: .unresolved)
            }
        }
        return result
    }

    private static func union(_ intervals: [(TimeInterval, TimeInterval)]) -> [(TimeInterval, TimeInterval)] {
        var merged: [(TimeInterval, TimeInterval)] = []
        for interval in intervals.filter({ $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
            if let last = merged.last, interval.0 <= last.1 + tolerance { merged[merged.count - 1].1 = max(last.1, interval.1) }
            else { merged.append(interval) }
        }
        return merged
    }

    private static func ambiguousShare(_ items: [Item], timeline: [TeamsTimelineEntry]) -> Double {
        let barriers = union(timeline.filter { $0.kind == .barrier && $0.barrier == TeamsAttributionFailure.ambiguous.rawValue }.map { ($0.start, $0.end) })
        guard !barriers.isEmpty else { return 0 }
        let total = items.reduce(0) { $0 + ($1.end - $1.start) }
        if total <= 0 {
            return Double(items.filter { item in barriers.contains { item.start >= $0.0 && item.start < $0.1 } }.count) / Double(items.count)
        }
        let covered = items.reduce(0.0) { sum, item in sum + barriers.reduce(0.0) { $0 + max(0, min(item.end, $1.1) - max(item.start, $1.0)) } }
        return covered / total
    }

    /// The longest stretch without readable Teams evidence that holds the midpoint of a word; silence does not count.
    private static func longestUnreadable(_ items: [Item], timeline: [TeamsTimelineEntry]) -> TimeInterval {
        let readableBarriers: Set<String> = [TeamsAttributionFailure.ambiguous.rawValue, TeamsAttributionFailure.localUserSpeaking.rawValue]
        let readable = union(timeline.filter { $0.kind == .speaker || $0.kind == .gap || ($0.kind == .barrier && readableBarriers.contains($0.barrier ?? "")) }
            .map { ($0.start, $0.end) })
        guard let from = items.map(\.start).min(), let to = items.map(\.end).max() else { return 0 }
        var stretches: [(TimeInterval, TimeInterval)] = []
        var cursor = from
        for interval in readable {
            if interval.1 <= cursor { continue }
            if interval.0 >= to { break }
            if interval.0 > cursor { stretches.append((cursor, interval.0)) }
            cursor = max(cursor, interval.1)
        }
        if cursor < to { stretches.append((cursor, to)) }
        let midpoints = items.map { ($0.start + $0.end) / 2 }
        return stretches.filter { stretch in midpoints.contains { $0 >= stretch.0 - tolerance && $0 <= stretch.1 + tolerance } }
            .map { $0.1 - $0.0 }.max() ?? 0
    }
}

extension Meeting {
    /// Removes acoustic data of the remote track so no later fusion or rename brings it back.
    /// "Speaker k" participants stay only while a word or segment still refers to them.
    mutating func purgeOthersAcoustics() {
        for segmentIndex in transcript.indices where transcript[segmentIndex].speaker == .others {
            for wordIndex in (transcript[segmentIndex].words ?? []).indices { transcript[segmentIndex].words![wordIndex].acousticSpeaker = nil }
        }
        acousticSpeakers = nil
        let referenced = Set(transcript.flatMap { [$0.participantID] + ($0.words ?? []).map(\.participantID) }.compactMap { $0 })
        participants?.removeAll { Self.acousticSpeakerID(of: $0) != nil && !referenced.contains($0.id) }
    }
}
