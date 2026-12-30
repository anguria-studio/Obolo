import CoreGraphics
import CoreImage
import CoreML
import Foundation
import ImageIO
import PDFKit
import Vision

/// On-device Apple Vision OCR for scanned (image-only) PDFs and standalone receipt/statement
/// images (PNG, JPEG, HEIC, TIFF, WebP).
///
/// Strictly intended as a fallback when PDFKit extracts no usable text layer, so digital PDFs
/// incur zero OCR cost. Outputs both reading-order text (for single-bill extraction) and
/// coordinate-mapped `StatementPDFParser.PositionedRow` rows (so scanned bank statements reuse
/// the exact same fail-closed table parser as digital PDF statements).
enum DocumentOCR {
    /// Maximum pages OCR'd when a scanned PDF is recognized as a bank statement.
    static let maxOCRStatementPages = 40
    /// Target rasterization resolution for PDF pages (~220 DPI balances fine-print accuracy vs speed).
    static let pdfRenderDPI: CGFloat = 220
    /// Upper bound on rendered bitmap width/height so memory stays bounded per page.
    static let maxRenderDimension: CGFloat = 2800
    /// Upper bound on decoded standalone image width/height (e.g. 48 MP phone photos).
    static let maxImageDimension: CGFloat = 3200
    /// Minimum Vision confidence to keep a recognized text observation (Vision `.accurate` uses
    /// discrete confidence tiers including 0.3 for unusual brand names or standalone numbers).
    static let minimumConfidence: VNConfidence = 0.25
    /// Minimum alphanumeric characters required to consider PDFKit text usable without OCR
    /// (skips blank scans and pages carrying only a stray page number like "1" or "1/4").
    static let minimumUsableCharacters = 6

    struct PageResult: Sendable, Equatable {
        /// 1-based page number (1 for standalone images).
        let page: Int
        /// Lines in reading order (top-to-bottom, left-to-right).
        let text: String
        /// Coordinate-aware visual rows compatible with `StatementPDFParser.parse(rows:)`.
        let rows: [StatementPDFParser.PositionedRow]
    }

    // MARK: - Detection & Usability

    /// Whether extracted PDFKit text pages carry enough real characters to skip OCR.
    /// Rejects blank pages and scanned PDFs containing only a page number or tiny stamp.
    static func hasUsableText(_ pages: [String]) -> Bool {
        var alnumCount = 0
        for page in pages {
            for scalar in page.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
                alnumCount += 1
                if alnumCount >= minimumUsableCharacters { return true }
            }
        }
        return false
    }

    /// Sniffs supported raster image formats (PNG, JPEG, HEIC/HEIF, TIFF, WebP, BMP, GIF) from
    /// magic bytes via ImageIO so arbitrary non-image files are rejected without full decoding.
    static func looksLikeImage(_ data: Data) -> Bool {
        guard data.count >= 12, !MailReader.looksLikePDF(data) else { return false }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source) as String? else {
            return false
        }
        let supported: Set<String> = [
            "public.png", "public.jpeg", "public.heic", "public.heif",
            "public.tiff", "org.webmproject.webp", "com.compuserve.gif", "com.microsoft.bmp",
        ]
        return supported.contains(uti.lowercased())
    }

    // MARK: - High-Level Entry Points

    /// Runs Vision OCR on `pages` (0-based indices) of a PDF, releasing each rendered page bitmap
    /// immediately via `autoreleasepool` and honouring cooperative cancellation.
    static func recognizePDF(
        _ data: Data,
        pages pageRange: Range<Int>,
        maxCharacters: Int = ImportFileReader.maxPDFCharacters,
        modes: [RecognitionMode] = RecognitionMode.allCases
    ) -> [PageResult] {
        guard let document = PDFDocument(data: data), !document.isLocked else { return [] }
        let clampedEnd = min(pageRange.upperBound, document.pageCount)
        guard pageRange.lowerBound < clampedEnd else { return [] }

        var results: [PageResult] = []
        results.reserveCapacity(clampedEnd - pageRange.lowerBound)
        var totalChars = 0

        for index in pageRange.lowerBound..<clampedEnd {
            if Task.isCancelled { return [] }
            guard totalChars < maxCharacters else { break }

            let pageResult: PageResult? = autoreleasepool {
                guard let page = document.page(at: index),
                      let rendered = renderPage(page) else { return nil }
                return recognize(
                    cgImage: rendered.cgImage,
                    orientation: .up,
                    pageNumber: index + 1,
                    pageSize: rendered.pageSize,
                    modes: modes,
                    source: .scannedPDF
                )
            }
            if let pageResult {
                results.append(pageResult)
                totalChars += pageResult.text.count
            }
        }
        return results
    }

    /// Shared CoreImage context for fast dark-mode screenshot inversion.
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    /// Mean perceptual luminance threshold below which an image is treated as dark mode.
    private static let darkModeLuminanceThreshold = 0.35

    /// Runs Vision OCR on a standalone image file (PNG, JPEG, HEIC, TIFF, WebP, etc.), respecting
    /// EXIF orientation, auto-inverting dark-mode UI screenshots for Vision accuracy, and capping
    /// oversized photos to `maxImageDimension`.
    static func recognizeImage(_ data: Data, modes: [RecognitionMode] = RecognitionMode.allCases) -> PageResult? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            guard let decoded = decodeImage(data) else { return nil }
            let inverted = invertedDarkImage(decoded.cgImage)
            let prepared = inverted ?? decoded.cgImage
            // Map image coordinates onto an A4-like logical width (~600pt) so StatementPDFParser's
            // point-based column and vertical-gap heuristics work identically on screenshots/photos.
            let width = CGFloat(prepared.width)
            let height = CGFloat(prepared.height)
            guard width > 0, height > 0 else { return nil }
            let logicalWidth: CGFloat = 600
            let logicalHeight = logicalWidth * (height / width)
            let size = CGSize(width: logicalWidth, height: logicalHeight)

            // Inversion can erase the dim plan and renewal lines on dark subscription
            // screens. Read the original with fast Vision first. Only a complete list
            // can bypass the usual recognition order for statements and receipts.
            var originalList: (page: PageResult, screen: SubscriptionListParser.ActiveScreen)?
            if inverted != nil, decoded.orientation == .up, modes.contains(.cpuFast) {
                let original = recognize(cgImage: decoded.cgImage, pageNumber: 1, pageSize: size,
                                         modes: [.cpuFast], source: .originalDarkImage)
                guard !Task.isCancelled else { return nil }
                if let list = SubscriptionListParser.activeScreen(rows: original.rows) {
                    if list.complete { return original }
                    originalList = (original, list)
                }
            }
            let page = recognize(cgImage: prepared, orientation: decoded.orientation, pageNumber: 1,
                                 pageSize: size, modes: modes, source: inverted == nil ? .image : .darkImage)
            // Inversion can also erase section headings. Never replace active
            // renewals with a promo or a smaller list just to recover a price.
            if let originalList {
                guard let list = SubscriptionListParser.activeScreen(rows: page.rows),
                      list.canReplace(originalList.screen) else { return originalList.page }
            }
            return page
        }
    }

    /// Vision's neural text detector is trained primarily on dark text over light backgrounds and
    /// frequently misses or drops low-contrast light text on dark-mode screenshots. When the image's
    /// mean perceptual luminance is below `darkModeLuminanceThreshold`, invert RGB channels first.
    private static func invertedDarkImage(_ cgImage: CGImage) -> CGImage? {
        let sampleSize = 64
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
        var lumaSum = 0.0
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0
            lumaSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        let meanLuma = lumaSum / Double(sampleSize * sampleSize)
        guard meanLuma < darkModeLuminanceThreshold else { return nil }

        let ciImage = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIColorInvert") else { return nil }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        guard let output = filter.outputImage else { return nil }
        return ciContext.createCGImage(output, from: output.extent)
    }

    // MARK: - Core Vision Recognition

    /// Ordered fallbacks for machines without the preferred compute device or recognition model.
    enum RecognitionMode: CaseIterable, Sendable {
        case accurate, cpuAccurate, cpuFast
    }

    private enum Source {
        case scannedPDF, image, darkImage, originalDarkImage
    }

    /// Recognizes text in `cgImage` and clusters Vision word/line bounding boxes into
    /// `StatementPDFParser.PositionedRow` visual lines.
    private static func recognize(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        pageNumber: Int = 1,
        pageSize: CGSize? = nil,
        modes: [RecognitionMode] = RecognitionMode.allCases,
        source: Source
    ) -> PageResult {
        let logicalSize = pageSize ?? CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        func makeRequest(for mode: RecognitionMode) -> VNRecognizeTextRequest {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = mode == .cpuFast ? .fast : .accurate
            req.usesLanguageCorrection = mode != .cpuFast
            req.automaticallyDetectsLanguage = mode != .cpuFast
            req.minimumTextHeight = 0.008
            if mode != .accurate, let stages = try? req.supportedComputeStageDevices {
                for (stage, devices) in stages {
                    if let cpu = devices.first(where: {
                        if case .cpu = $0 { return true }
                        return false
                    }) {
                        req.setComputeDevice(cpu, for: stage)
                    }
                }
            }
            return req
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        guard let request = modes.lazy.map(makeRequest).first(where: {
            (try? handler.perform([$0])) != nil && $0.results?.isEmpty == false
        }) else {
            return PageResult(page: pageNumber, text: "", rows: [])
        }
        let checkSlashes = source == .darkImage && orientation == .up && request.recognitionLevel == .fast

        struct RawWord {
            let text: String
            let tiedAlternative: String?
            let hasVerifiedMinus: Bool
            let minX: Double
            let maxX: Double
            let midY: Double
            let height: Double
        }

        let observations = request.results ?? []
        var rawWords: [RawWord] = []
        rawWords.reserveCapacity(observations.count * 4)

        let pageW = Double(logicalSize.width)
        let pageH = Double(logicalSize.height)

        for observation in observations {
            let candidates = observation.topCandidates(source == .scannedPDF ? 3 : 1)
            guard let candidate = candidates.first, candidate.confidence >= minimumConfidence else { continue }
            let full = candidate.string
            let euro = source == .originalDarkImage ? verifiedEuro(in: candidate, image: cgImage) : nil
            let words = splitWordRanges(in: full)
            if words.isEmpty { continue }
            let obsBox = observation.boundingBox
            let readings = candidates.count > 1 ? candidates.map { ($0.string, $0.confidence) } : []
            let alternative = tiedWordAlternative(readings)
            let verifiedMinus = hasVerifiedMinus(readings, in: cgImage, box: obsBox)

            for (word, swiftRange) in words {
                var wordText = checkSlashes ? restoringDateSlashes(in: word) { offset in
                    let index = full.index(swiftRange.lowerBound, offsetBy: offset)
                    let range = index..<full.index(after: index)
                    guard let box = try? candidate.boundingBox(for: range)?.boundingBox else { return false }
                    return isSlash(in: cgImage, box: box)
                } : word
                // Keep Vision's word boxes indexed into the unmodified string.
                if let euro, swiftRange.contains(euro.lowerBound) {
                    var corrected = full[swiftRange]
                    corrected.replaceSubrange(euro, with: "€")
                    wordText = String(corrected)
                }
                let rect: CGRect
                if let box = try? candidate.boundingBox(for: swiftRange)?.boundingBox {
                    rect = box
                } else {
                    rect = obsBox
                }
                let minX = Double(rect.minX) * pageW
                let maxX = Double(rect.maxX) * pageW
                let midY = Double(rect.midY) * pageH
                let h = max(1.0, Double(rect.height) * pageH)
                rawWords.append(RawWord(
                    text: wordText, tiedAlternative: alternative,
                    hasVerifiedMinus: verifiedMinus && swiftRange.upperBound == full.endIndex,
                    minX: minX, maxX: maxX, midY: midY, height: h
                ))
            }
        }
        guard !rawWords.isEmpty else {
            return PageResult(page: pageNumber, text: "", rows: [])
        }

        // Compute adaptive Y-band tolerance from median word height to tolerate slight scan skew.
        let sortedHeights = rawWords.map(\.height).sorted()
        let medianHeight = sortedHeights[sortedHeights.count / 2]
        let yTolerance = max(4.0, min(14.0, medianHeight * 0.55))

        // Sort top-to-bottom (descending Y in Vision's bottom-left coordinate space).
        let sortedByY = rawWords.sorted {
            if abs($0.midY - $1.midY) > yTolerance { return $0.midY > $1.midY }
            return $0.minX < $1.minX
        }

        // Cluster into visual rows.
        var clusters: [(meanY: Double, words: [RawWord])] = []
        for word in sortedByY {
            if let lastIdx = clusters.indices.last,
               abs(clusters[lastIdx].meanY - word.midY) <= yTolerance {
                let count = Double(clusters[lastIdx].words.count)
                clusters[lastIdx].meanY = (clusters[lastIdx].meanY * count + word.midY) / (count + 1.0)
                clusters[lastIdx].words.append(word)
            } else {
                clusters.append((word.midY, [word]))
            }
        }

        func positionedRow(_ cluster: (meanY: Double, words: [RawWord])) -> StatementPDFParser.PositionedRow {
            let ordered = cluster.words.sorted { $0.minX < $1.minX }
            var lineText = ""
            var tokens: [StatementPDFParser.PositionedToken] = []
            tokens.reserveCapacity(ordered.count)
            var utf16Offset = 0

            for word in ordered {
                if !lineText.isEmpty {
                    lineText.append(" ")
                    utf16Offset += 1
                }
                let wordLen = (word.text as NSString).length
                let range = NSRange(location: utf16Offset, length: wordLen)
                lineText.append(word.text)
                utf16Offset += wordLen
                tokens.append(StatementPDFParser.PositionedToken(
                    text: word.text,
                    minX: word.minX,
                    maxX: word.maxX,
                    range: range,
                    tiedAlternative: word.tiedAlternative,
                    hasVerifiedMinus: word.hasVerifiedMinus
                ))
            }

            return StatementPDFParser.PositionedRow(
                page: pageNumber,
                y: cluster.meanY,
                minX: ordered.first?.minX ?? 0,
                maxX: ordered.map(\.maxX).max() ?? 0,
                text: lineText,
                tokens: tokens
            )
        }

        var rows = clusters.map(positionedRow)
        if source == .scannedPDF, request.recognitionLevel == .fast, !Task.isCancelled,
           let gaps = StatementPDFParser.missingAmountCells(in: rows, lineHeight: medianHeight) {
            let readings = readSignedAmounts(in: gaps.region, image: cgImage, pageSize: logicalSize,
                                            request: makeRequest(for: .cpuFast))
            for index in gaps.indices {
                let matches = readings.filter { abs($0.box.midY - rows[index].y) <= yTolerance }
                // One reading must belong to exactly one row, even on a tightly spaced scan.
                guard matches.count == 1, let match = matches.first,
                      index == 0 || abs(match.box.midY - rows[index - 1].y) > yTolerance,
                      index + 1 == rows.count || abs(match.box.midY - rows[index + 1].y) > yTolerance else { continue }
                let word = RawWord(
                    text: match.text, tiedAlternative: nil, hasVerifiedMinus: false,
                    minX: match.box.minX, maxX: match.box.maxX, midY: match.box.midY, height: match.box.height
                )
                clusters[index].words.append(word)
                rows[index] = positionedRow(clusters[index])
            }
        }

        let joinedText = rows.map(\.text).joined(separator: "\n")
        return PageResult(page: pageNumber, text: joinedText, rows: rows)
    }

    /// Retry only the missing part of the amount column, once per page. Keep the
    /// original row coordinates and require an explicit sign and both decimal places.
    private static func readSignedAmounts(
        in region: CGRect, image: CGImage, pageSize: CGSize, request: VNRecognizeTextRequest
    ) -> [(text: String, box: CGRect)] {
        guard CGRect(origin: .zero, size: pageSize).contains(region) else { return [] }
        let normalized = region.applying(CGAffineTransform(scaleX: 1 / pageSize.width, y: 1 / pageSize.height))
        let rect = pixelRect(for: normalized, in: image)
        guard let crop = image.cropping(to: rect),
              let context = CGContext(data: nil, width: crop.width * 2, height: crop.height * 2,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let enlarged = context.makeImage() else { return [] }
        let handler = VNImageRequestHandler(cgImage: enlarged, orientation: .up)
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= minimumConfidence,
                  candidate.string.wholeMatch(of: /[-+−][0-9]+[.,][0-9]{2}/) != nil else { return nil }
            let box = observation.boundingBox
            guard box.minX > 0, box.maxX < 1 else { return nil }
            let bounds = CGRect(x: region.minX + box.minX * region.width, y: region.minY + box.minY * region.height,
                                width: box.width * region.width, height: box.height * region.height)
            return (candidate.string, bounds)
        }
    }

    /// Keep a second reading only for an entire word with one uncertain letter.
    /// The original page text and token ranges always follow Vision's first reading.
    static func tiedWordAlternative(_ readings: [(text: String, confidence: VNConfidence)]) -> String? {
        guard readings.count >= 2, readings[0].confidence == readings[1].confidence,
              readings.count == 2 || readings[2].confidence < readings[0].confidence else { return nil }
        let word = readings[0].text
        let other = readings[1].text
        guard word.count >= 5, word.count == other.count,
              word.allSatisfy(\.isLetter), other.allSatisfy(\.isLetter),
              zip(word, other).count(where: { $0 != $1 }) == 1 else { return nil }
        return other
    }

    /// Vision can drop a minus or separate it from the digits within one observation.
    /// Require both the same digits in a signed reading and a visible dash.
    static func hasVerifiedMinus(
        _ readings: [(text: String, confidence: VNConfidence)], in image: CGImage, box: CGRect
    ) -> Bool {
        guard readings.count > 1, let first = readings.first?.text,
              let match = first.wholeMatch(of: /(?:[-−]\s+)?([0-9]+[.,][0-9]{2})/),
              !readings.contains(where: { $0.text.hasPrefix("+") }),
              readings.dropFirst().contains(where: {
                  $0.confidence >= minimumConfidence && ($0.text == "-\(match.1)" || $0.text == "−\(match.1)")
              }),
              let crop = image.cropping(to: pixelRect(for: box, in: image)),
              let context = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                      bytesPerRow: crop.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))

        // Blank columns separate the sign and first digit. Measure at the native
        // resolution so even a one-pixel gap survives.
        var x = 0
        func nextGlyph() -> CGRect {
            var bounds = CGRect.null
            while x < crop.width {
                var blank = true
                for y in 0..<crop.height where pixels[y * crop.width + x] < 128 {
                    bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                    blank = false
                }
                x += 1
                if blank && !bounds.isNull { break }
            }
            return bounds
        }
        return withExtendedLifetime(context) {
            let dash = nextGlyph()
            let digit = nextGlyph()
            guard !dash.isNull, !digit.isNull, digit.height >= 8 else { return false }
            // A short, flat stroke near the digit's middle excludes a plus, a
            // decimal point, a baseline rule and a distant column separator.
            return dash.width >= 2 * dash.height && dash.height <= 0.22 * digit.height
                && (0.2...0.85).contains(dash.width / digit.height)
                && abs(dash.midY - digit.midY) <= 0.22 * digit.height
                && digit.minX - dash.maxX <= 0.35 * digit.height
        }
    }

    // MARK: - Fast OCR on dark billing screenshots

    /// Fast Vision can read both slashes as ones. Only change a character when its own
    /// pixels confirm a slash and the resulting date has an unambiguous month and day.
    static func restoringDateSlashes(in word: String, isSlash: (Int) -> Bool) -> String {
        guard (9...10).contains(word.utf8.count),
              word.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "/") }) else { return word }
        var characters = Array(word)
        for offset in [1, 2, characters.count - 5] where characters[offset] == "1" && isSlash(offset) {
            characters[offset] = "/"
        }
        let parts = characters.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count <= 2, parts[1].count <= 2, parts[2].count == 4,
              let a = Int(String(parts[0])), let b = Int(String(parts[1])), let year = Int(String(parts[2])),
              max(a, b) > 12,
              StatementCSVParser.makeDate(year: year, month: min(a, b), day: max(a, b)) != nil else {
            return word
        }
        return String(characters)
    }

    /// Fast Vision can mistake a euro sign for a letter or pound sign. Only
    /// consider a suffix on a decimal price, and require visual confirmation.
    private static func verifiedEuro(in candidate: VNRecognizedText, image: CGImage) -> Range<String.Index>? {
        guard let match = candidate.string.firstMatch(of: /[0-9][.,][0-9]{2}\s*([EÉ£])\s*[>›]?$/) else { return nil }
        let range = match.1.startIndex..<match.1.endIndex
        guard let box = try? candidate.boundingBox(for: range)?.boundingBox,
              isEuro(in: image, box: box) else { return nil }
        return range
    }

    /// On a dark screen the two bright crossbars of € extend left of the
    /// curved stem. E and £ lack the pair of bars separated by a dark gap.
    static func isEuro(in image: CGImage, box: CGRect) -> Bool {
        let rect = pixelRect(for: box, in: image)
        guard rect.height >= 12, (0.5...1.1).contains(rect.width / rect.height),
              let glyph = image.cropping(to: rect),
              let context = CGContext(data: nil, width: 12, height: 16, bitsPerComponent: 8, bytesPerRow: 12,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.interpolationQuality = .high
        context.draw(glyph, in: CGRect(x: 0, y: 0, width: 12, height: 16))
        return withExtendedLifetime(context) {
            func bright(_ x: Int, _ y: Int) -> Bool { pixels[y * 12 + x] >= 100 }
            func bar(_ y: Int) -> Bool { (1...8).allSatisfy { bright($0, y) } }
            guard let upper = (4...7).first(where: bar),
                  let lower = (8...11).last(where: bar), lower - upper >= 2 else { return false }
            let gap = (upper + lower) / 2
            return !bright(1, gap) && !bright(7, gap) && (2...5).contains { bright($0, gap) }
                && !bright(1, 1) && !bright(1, 14) && bright(9, 1) && bright(9, 14)
        }
    }

    private static func pixelRect(for box: CGRect, in image: CGImage) -> CGRect {
        let bounds = VNImageRectForNormalizedRect(box, image.width, image.height)
        // Round away coordinate conversion noise before cropping to avoid neighboring digits.
        return CGRect(
            x: bounds.minX.rounded(), y: (CGFloat(image.height) - bounds.maxY).rounded(),
            width: bounds.width.rounded(), height: bounds.height.rounded()
        )
    }

    /// Fast mode exposes character boxes. In an upright, inverted screenshot a slash
    /// has a dark diagonal from bottom left to top right. A vertical 1 does not.
    private static func isSlash(in image: CGImage, box: CGRect) -> Bool {
        let rect = pixelRect(for: box, in: image)
        guard rect.width >= 3, rect.height >= 6, rect.width < rect.height,
              let glyph = image.cropping(to: rect),
              let context = CGContext(data: nil, width: 3, height: 3, bitsPerComponent: 8, bytesPerRow: 3,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.interpolationQuality = .high
        context.draw(glyph, in: CGRect(x: 0, y: 0, width: 3, height: 3))
        return withExtendedLifetime(context) {
            let diagonal = max(pixels[2], pixels[4], pixels[6])
            let background = min(pixels[0], pixels[8])
            return Int(background) - Int(diagonal) >= 32
        }
    }

    // MARK: - Rendering & Decoding Helpers

    private static func renderPage(_ page: PDFPage) -> (cgImage: CGImage, pageSize: CGSize)? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }

        let targetScale = pdfRenderDPI / 72.0
        let maxSide = max(bounds.width, bounds.height)
        let clampedScale = min(targetScale, maxRenderDimension / maxSide)
        let pixelWidth = max(1, Int((bounds.width * clampedScale).rounded()))
        let pixelHeight = max(1, Int((bounds.height * clampedScale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        // Crisp white background so transparent PDFs / scans don't invert to black.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.scaleBy(x: clampedScale, y: clampedScale)
        context.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .mediaBox, to: context)

        guard let image = context.makeImage() else { return nil }
        return (image, bounds.size)
    }

    private static func decodeImage(_ data: Data) -> (cgImage: CGImage, orientation: CGImagePropertyOrientation)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawOrientation = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up

        let pixelWidth = (props?[kCGImagePropertyPixelWidth] as? CGFloat) ?? 0
        let pixelHeight = (props?[kCGImagePropertyPixelHeight] as? CGFloat) ?? 0
        let maxDim = max(pixelWidth, pixelHeight)

        if maxDim > maxImageDimension {
            // Downscale huge camera photos cleanly while preserving orientation in the thumbnail.
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maxImageDimension),
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return (thumb, .up)
        }

        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return (image, orientation)
    }

    private static func splitWordRanges(in text: String) -> [(String, Range<String.Index>)] {
        var result: [(String, Range<String.Index>)] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            while idx < text.endIndex && text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            let start = idx
            while idx < text.endIndex && !text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            if start < idx {
                result.append((String(text[start..<idx]), start..<idx))
            }
        }
        return result
    }
}
