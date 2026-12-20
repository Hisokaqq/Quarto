import CoreGraphics
import Foundation

/// Codable, Hashable, Sendable value wrapper around a 72-dpi PDF page-space `CGRect`.
struct CodableRect: Sendable, Equatable, Hashable, Codable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    var isEmpty: Bool {
        width <= 0.5 || height <= 0.5
    }
}

/// Exact character span inside a `PDFPage.string` (UTF-16 offsets) for non-destructive
/// coordinate overlay rendering and click-to-jump hit testing.
/// For Apple Vision OCR pages, `ocrPageRect` carries the exact 72-dpi PDF page-space bounding rect.
struct PDFWordSpan: Sendable, Equatable, Hashable, Codable {
    let pageIndex: Int
    let location: Int
    let length: Int
    let ocrPageRect: CodableRect?

    var utf16Range: NSRange {
        NSRange(location: location, length: length)
    }

    var endLocation: Int {
        location + length
    }

    init(pageIndex: Int, location: Int, length: Int, ocrPageRect: CodableRect? = nil) {
        self.pageIndex = pageIndex
        self.location = location
        self.length = length
        self.ocrPageRect = ocrPageRect
    }

    init(pageIndex: Int, utf16Range: NSRange, ocrPageRect: CodableRect? = nil) {
        self.pageIndex = pageIndex
        self.location = utf16Range.location
        self.length = utf16Range.length
        self.ocrPageRect = ocrPageRect
    }

    func contains(characterIndex: Int) -> Bool {
        characterIndex >= location && characterIndex < endLocation
    }
}
