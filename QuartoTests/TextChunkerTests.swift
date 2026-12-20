import Foundation
import Testing
@testable import Quarto

@Suite("TextChunker & LanguageDetector")
struct TextChunkerTests {
    private let chunker = TextChunker()

    @Test("Preserves English abbreviations without mid-sentence splits")
    func englishAbbreviations() {
        let text = "Dr. Smith met Mr. Jones, Mrs. Brown, Ms. Davis, and Prof. Miller in the U.S. vs. Canada debate, e.g. energy policy, i.e. solar power. Next sentence starts here."
        let chunks = chunker.chunk(text, applyFastStart: false)

        #expect(chunks.count == 2)
        #expect(chunks[0].displayText.contains("Dr. Smith"))
        #expect(chunks[0].displayText.contains("U.S. vs. Canada"))
        #expect(chunks[0].displayText.contains("e.g. energy policy, i.e. solar power."))
        #expect(chunks[1].displayText == "Next sentence starts here.")
    }

    @Test("Preserves German abbreviations without mid-sentence splits")
    func germanAbbreviations() {
        let text = "Wir nutzen z. B. Core ML bzw. Neural Engine, d. h. lokale Modelle, u. a. Supertonic-3 mit ca. 44 kHz (vgl. Nr. 42). Danach folgt ein zweiter Satz."
        let chunks = chunker.chunk(text, applyFastStart: false)

        #expect(chunks.count == 2)
        #expect(chunks[0].displayText.contains("z. B."))
        #expect(chunks[0].displayText.contains("bzw."))
        #expect(chunks[0].displayText.contains("d. h."))
        #expect(chunks[0].displayText.contains("u. a."))
        #expect(chunks[0].displayText.contains("ca. 44 kHz"))
        #expect(chunks[0].displayText.contains("vgl. Nr. 42"))
        #expect(chunks[1].displayText == "Danach folgt ein zweiter Satz.")
    }

    @Test("Preserves decimals, German ordinal dates, and numeric dates")
    func decimalsAndGermanDates() {
        let text = "Am 20. Dezember und am 20.12.2026 lag der Wert bei 3.14 Prozent. Im 21. Jahrhundert ändert sich vieles."
        let chunks = chunker.chunk(text, applyFastStart: false)

        #expect(chunks.count == 2)
        #expect(chunks[0].displayText == "Am 20. Dezember und am 20.12.2026 lag der Wert bei 3.14 Prozent.")
        #expect(chunks[1].displayText == "Im 21. Jahrhundert ändert sich vieles.")
    }

    @Test("Handles English and German quotation marks and ellipses")
    func quotesAndEllipses() {
        let text = "„Das stimmt!“, sagte er. „Es funktioniert wirklich.“ “Wait…” she whispered. »Ein neuer Anfang.«"
        let chunks = chunker.chunk(text, applyFastStart: false)

        #expect(chunks.count == 4)
        #expect(chunks[0].displayText == "„Das stimmt!“, sagte er.")
        #expect(chunks[1].displayText == "„Es funktioniert wirklich.“")
        #expect(chunks[2].displayText == "“Wait…” she whispered.")
        #expect(chunks[3].displayText == "»Ein neuer Anfang.«")
    }

    @Test("Caps fast-start Chunk 1 at clause/word boundary within ~60–100 characters")
    func fastStartFirstChunk() {
        let longOpening = "When you open a long technical PDF on Apple Silicon, the playback engine splits the very first sentence cleanly, so audio starts almost instantly while later chunks prepare."
        let chunks = chunker.chunk(longOpening, applyFastStart: true)

        #expect(chunks.count >= 2)
        #expect(chunks[0].displayText.count <= 100)
        #expect(chunks[0].displayText.count >= 40)
        #expect(chunks[0].chunkIndex == 0)
        #expect(chunks[1].chunkIndex == 1)

        // All words across the split chunks should reconstruct the full sentence's word list.
        let combinedWords = chunks.flatMap(\.words).map(\.text)
        #expect(combinedWords.first == "When")
        #expect(combinedWords.last == "prepare")
    }

    @Test("Splits oversized sentences to respect maxChunkLength")
    func maxLengthSplits() {
        let clause = "This is a deliberately verbose technical clause with plenty of descriptive words, "
        let hugeSentence = String(repeating: clause, count: 6) + "and it finally ends here."
        let customChunker = TextChunker(fastStartMinLength: 60, fastStartMaxLength: 100, maxChunkLength: 260)
        let chunks = customChunker.chunk(hugeSentence, applyFastStart: false)

        #expect(chunks.count >= 2)
        for chunk in chunks {
            #expect(chunk.displayText.count <= 260)
            #expect(!chunk.words.isEmpty)
        }
    }

    @Test("Word-offset slicing starts speaking at exact clicked word")
    func wordOffsetSlicing() {
        let text = "One two, three four five."
        let chunks = chunker.chunk(text, applyFastStart: false)
        #expect(chunks.count == 1)

        let chunk = chunks[0]
        #expect(chunk.words.map(\.text) == ["One", "two", "three", "four", "five"])

        let midSlice = chunk.sliced(fromWordIndex: 2)
        #expect(midSlice != nil)
        #expect(midSlice?.startWordIndex == 2)
        #expect(midSlice?.spokenText == "three four five.")
        #expect(midSlice?.words.map(\.wordIndex) == [2, 3, 4])
        #expect(midSlice?.words.map(\.text) == ["three", "four", "five"])

        // Fast-start slicing on a long mid-chunk seek.
        let longSentence = "Alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon phi chi psi omega."
        let longChunks = chunker.chunk(longSentence, applyFastStart: false)
        let fullSlice = longChunks[0].sliced(fromWordIndex: 1)!
        let split = chunker.splitSliceForFastStart(fullSlice)
        #expect(split.remainder != nil)
        #expect(split.opening.spokenText.count <= 100)
        #expect(split.opening.words.first?.wordIndex == 1)
        #expect(split.remainder?.words.first?.wordIndex == (split.opening.words.last!.wordIndex + 1))
    }

    @Test("Exact UTF-16 word-range round-trip slicing across English, German umlauts, and quotes")
    func exactUTF16RoundTrip() {
        let text = "Überraschung: „Größe & Spaß“, sagte Dr. Müller!\n\nSecond paragraph with café and 3.14."
        let chunks = chunker.chunk(text, applyFastStart: false)
        let fullNS = text as NSString

        #expect(chunks.count == 2)
        #expect(chunks[0].paragraphIndex == 0)
        #expect(chunks[1].paragraphIndex == 1)

        for chunk in chunks {
            let chunkNS = chunk.displayText as NSString
            #expect(fullNS.substring(with: chunk.sourceUTF16Range) == chunk.displayText)

            for (idx, word) in chunk.words.enumerated() {
                #expect(word.wordIndex == idx)
                let slicedFromChunk = chunkNS.substring(with: word.utf16RangeInChunk)
                let slicedFromDoc = fullNS.substring(with: word.utf16RangeInDocument)
                #expect(slicedFromChunk == word.text)
                #expect(slicedFromDoc == word.text)
            }
        }
    }

    @Test("LanguageDetector distinguishes English, German, and defaults short ambiguous snippets to English")
    func languageDetection() {
        #expect(LanguageDetector.detect("The neural text-to-speech engine runs locally on Apple Silicon.") == .english)
        #expect(LanguageDetector.detect("Die lokale Sprachausgabe läuft flüssig und leise auf dem MacBook Air.") == .german)
        #expect(LanguageDetector.detect("OK") == .english)
        #expect(LanguageDetector.detect("12345") == .english)
        #expect(LanguageDetector.detect("") == .english)
    }
}
