import Foundation

/// Estimated playback interval for a single word within a synthesized audio buffer.
struct WordTiming: Sendable, Equatable, Hashable, Codable {
    /// Original 0-based word index within the owning `TextChunk`.
    let wordIndex: Int
    /// Start offset in seconds from the start of the synthesized audio buffer.
    let startTime: TimeInterval
    /// End offset in seconds from the start of the synthesized audio buffer.
    let endTime: TimeInterval

    var duration: TimeInterval {
        max(0, endTime - startTime)
    }
}
