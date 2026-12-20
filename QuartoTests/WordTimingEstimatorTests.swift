import Foundation
import Testing
@testable import Quarto

@Suite("WordTimingEstimator")
struct WordTimingEstimatorTests {
    private let chunker = TextChunker()

    @Test("Produces monotonic, non-overlapping timings clamped cleanly to buffer duration")
    func monotonicAndClamped() {
        let chunks = chunker.chunk("The quick brown fox jumps over the lazy dog.", applyFastStart: false)
        let words = chunks[0].words
        let duration: TimeInterval = 3.25

        let timings = WordTimingEstimator.estimate(words: words, totalDuration: duration)

        #expect(timings.count == words.count)
        #expect(timings.first?.startTime == 0)
        #expect(timings.last?.endTime == duration)

        for idx in 0..<timings.count {
            #expect(timings[idx].wordIndex == words[idx].wordIndex)
            #expect(timings[idx].endTime > timings[idx].startTime)
            if idx > 0 {
                #expect(timings[idx].startTime == timings[idx - 1].endTime)
            }
        }
    }

    @Test("Punctuation pauses increase relative word slot duration compared to plain text")
    func punctuationIncreasesDuration() {
        let plainWords = chunker.chunk("alpha alpha alpha alpha", applyFastStart: false)[0].words
        let punctuatedWords = chunker.chunk("alpha, alpha; alpha: alpha.", applyFastStart: false)[0].words

        let plainTimings = WordTimingEstimator.estimate(words: plainWords, totalDuration: 4.0)
        let punctTimings = WordTimingEstimator.estimate(words: punctuatedWords, totalDuration: 4.0)

        // Compare `alpha,` against a non-punctuated peer `alpha` in the same utterance.
        let mixedWords = chunker.chunk("alpha, alpha alpha", applyFastStart: false)[0].words
        let mixedTimings = WordTimingEstimator.estimate(words: mixedWords, totalDuration: 3.0)

        #expect(mixedTimings.count == 3)
        #expect(mixedTimings[0].duration > mixedTimings[1].duration)
        #expect(WordTimingEstimator.weight(for: punctuatedWords[0], isLastWord: false) > WordTimingEstimator.weight(for: plainWords[0], isLastWord: false))
        #expect(WordTimingEstimator.weight(for: punctuatedWords[1], isLastWord: false) > WordTimingEstimator.weight(for: punctuatedWords[0], isLastWord: false))
        #expect(plainTimings.last?.endTime == 4.0)
        #expect(punctTimings.last?.endTime == 4.0)
    }

    @Test("Preserves original wordIndex values when timing a mid-chunk slice")
    func midChunkSlicedWords() {
        let chunk = chunker.chunk("First second third fourth fifth.", applyFastStart: false)[0]
        let slice = chunk.sliced(fromWordIndex: 2)!
        let timings = WordTimingEstimator.estimate(words: slice.words, totalDuration: 1.8)

        #expect(timings.map(\.wordIndex) == [2, 3, 4])
        #expect(timings.first?.startTime == 0)
        #expect(timings.last?.endTime == 1.8)
    }

    @Test("Handles single-word, empty, and zero-duration edge cases")
    func edgeCases() {
        #expect(WordTimingEstimator.estimate(words: [], totalDuration: 2.0).isEmpty)

        let singleWord = chunker.chunk("Hello!", applyFastStart: false)[0].words
        #expect(WordTimingEstimator.estimate(words: singleWord, totalDuration: 0).isEmpty)

        let timings = WordTimingEstimator.estimate(words: singleWord, totalDuration: 0.75)
        #expect(timings.count == 1)
        #expect(timings[0] == WordTiming(wordIndex: 0, startTime: 0, endTime: 0.75))

        // Binary search lookup checks.
        let multiWords = chunker.chunk("One two three.", applyFastStart: false)[0].words
        let multiTimings = WordTimingEstimator.estimate(words: multiWords, totalDuration: 3.0)
        #expect(WordTimingEstimator.activeWordIndex(at: -0.1, in: multiTimings) == 0)
        #expect(WordTimingEstimator.activeWordIndex(at: 0.0, in: multiTimings) == 0)
        #expect(WordTimingEstimator.activeWordIndex(at: multiTimings[1].startTime + 0.01, in: multiTimings) == 1)
        #expect(WordTimingEstimator.activeWordIndex(at: 10.0, in: multiTimings) == 2)
    }
}
