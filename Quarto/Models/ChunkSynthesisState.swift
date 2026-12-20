import Foundation

/// Lifecycle state of an individual text chunk in the lookahead synthesis pipeline.
enum ChunkSynthesisState: String, Sendable, Equatable, Hashable {
    case idle
    case synthesizing
    case ready
    case playing
    case played
}
