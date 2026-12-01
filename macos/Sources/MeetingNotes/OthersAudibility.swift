import AVFoundation
import Foundation

/// Counts the seconds in which the meeting audio was really audible. A second counts only when at least
/// half of it was above -60 dBFS, so notification chimes of a few hundred milliseconds do not count.
/// Filled from the capture callback (any thread), read by the end-of-meeting watch.
final class OthersAudibility: @unchecked Sendable {
    static let silenceThreshold: Float = 0.001
    static let audibleShare = 0.5
    static let bucketCount = 64

    private let lock = NSLock()
    private var seconds = [Int](repeating: .min, count: bucketCount)
    private var audible = [Double](repeating: 0, count: bucketCount)

    func add(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        let count = Int(buffer.frameLength)
        var energy: Float = 0
        for index in 0..<count { energy += samples[index] * samples[index] }
        add(duration: Double(count) / buffer.format.sampleRate, rms: (energy / Float(count)).squareRoot(), at: time)
    }

    func add(duration: TimeInterval, rms: Float, at time: TimeInterval) {
        guard rms.isFinite, rms >= Self.silenceThreshold, duration > 0 else { return }
        let second = Int(time.rounded(.down)), slot = ((second % Self.bucketCount) + Self.bucketCount) % Self.bucketCount
        lock.withLock {
            if seconds[slot] != second { seconds[slot] = second; audible[slot] = 0 }
            audible[slot] += duration
        }
    }

    /// Audible seconds in the last `window` seconds (1...63) up to `now`.
    func audibleSeconds(now: TimeInterval, window: TimeInterval) -> Double {
        let span = Int(min(Double(Self.bucketCount - 1), max(1, window)))
        let current = Int(now.rounded(.down))
        return lock.withLock {
            Double(zip(seconds, audible).filter { $0.0 > current - span && $0.0 <= current && $0.1 >= Self.audibleShare }.count)
        }
    }

    func reset() {
        lock.withLock {
            seconds = [Int](repeating: .min, count: Self.bucketCount)
            audible = [Double](repeating: 0, count: Self.bucketCount)
        }
    }
}
