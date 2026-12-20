import Foundation

/// Pure, deterministic estimator mapping a slice's `WordSpan`s and synthesized PCM
/// duration to monotonic, non-overlapping `WordTiming` intervals.
enum WordTimingEstimator {
    /// Minimum character-weight floor so short words ("a", "I", "in", "zu") stay visible.
    private static let minimumWordWeight: Double = 2.5

    /// Estimates word timings across `[0, totalDuration]` for the provided `words`.
    /// Preserves each word's original `wordIndex` so mid-chunk slices map straight back
    /// to their highlight positions.
    static func estimate(
        words: [WordSpan],
        totalDuration: TimeInterval
    ) -> [WordTiming] {
        guard !words.isEmpty, totalDuration > 0 else {
            return []
        }

        if words.count == 1 {
            return [
                WordTiming(
                    wordIndex: words[0].wordIndex,
                    startTime: 0,
                    endTime: totalDuration
                )
            ]
        }

        var weights: [Double] = []
        weights.reserveCapacity(words.count)

        for (offset, word) in words.enumerated() {
            let isLast = (offset == words.count - 1)
            weights.append(weight(for: word, isLastWord: isLast))
        }

        let totalWeight = weights.reduce(0, +)
        guard totalWeight > 0 else {
            let step = totalDuration / Double(words.count)
            return words.enumerated().map { offset, word in
                let start = Double(offset) * step
                let end = (offset == words.count - 1) ? totalDuration : Double(offset + 1) * step
                return WordTiming(wordIndex: word.wordIndex, startTime: start, endTime: end)
            }
        }

        var timings: [WordTiming] = []
        timings.reserveCapacity(words.count)

        var accumulatedWeight: Double = 0
        var previousEnd: TimeInterval = 0

        for (offset, word) in words.enumerated() {
            let isLast = (offset == words.count - 1)
            let startTime = previousEnd
            accumulatedWeight += weights[offset]
            let rawEnd = isLast
                ? totalDuration
                : min(totalDuration, (accumulatedWeight / totalWeight) * totalDuration)
            let endTime = max(startTime, rawEnd)

            timings.append(
                WordTiming(
                    wordIndex: word.wordIndex,
                    startTime: startTime,
                    endTime: endTime
                )
            )
            previousEnd = endTime
        }

        return timings
    }

    /// Computes relative speaking + trailing-pause weight for a single word.
    static func weight(for word: WordSpan, isLastWord: Bool) -> Double {
        let alphanumericCount = word.text.unicodeScalars.reduce(0) { count, scalar in
            let isWordChar = CharacterSet.alphanumerics.contains(scalar)
            return count + (isWordChar ? 1 : 0)
        }
        let baseWeight = max(Double(alphanumericCount), minimumWordWeight)
        let pauseWeight = punctuationPauseWeight(word.trailingPunctuation, isLastWord: isLastWord)
        return baseWeight + pauseWeight
    }

    private static func punctuationPauseWeight(_ punctuation: String, isLastWord: Bool) -> Double {
        guard !punctuation.isEmpty else { return 0 }

        var maxPause: Double = 0
        for char in punctuation {
            switch char {
            case ".", "?", "!", "…":
                let pause = isLastWord ? 3.5 : 5.5
                maxPause = max(maxPause, pause)
            case ";", ":":
                maxPause = max(maxPause, 3.5)
            case ",", "—", "–":
                maxPause = max(maxPause, 2.8)
            default:
                break
            }
        }
        return maxPause
    }

    /// Finds the active `wordIndex` at `playbackTime` via binary search.
    static func activeWordIndex(
        at playbackTime: TimeInterval,
        in timings: [WordTiming]
    ) -> Int? {
        guard !timings.isEmpty else { return nil }
        if playbackTime <= timings[0].startTime {
            return timings[0].wordIndex
        }
        if let last = timings.last, playbackTime >= last.endTime {
            return last.wordIndex
        }

        var low = 0
        var high = timings.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let timing = timings[mid]
            if playbackTime < timing.startTime {
                high = mid - 1
            } else if playbackTime >= timing.endTime {
                low = mid + 1
            } else {
                return timing.wordIndex
            }
        }

        let clamped = max(0, min(low, timings.count - 1))
        return timings[clamped].wordIndex
    }
}
