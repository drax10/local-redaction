import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import PDFKit
import Vision

/// On-device OCR with Apple Vision. Nothing leaves the Mac.
///
/// Quality steps, each only when the previous pass was weak:
/// 1. Render the page at ~400 DPI (small print and stamps survive).
/// 2. If confidence is low, retry on a cleaned-up copy (grayscale, document
///    enhancer, sharpening) and keep whichever reads better.
/// 3. If it still reads poorly, try the page rotated 90°/180°/270°
///    (sideways or upside-down scans).
/// Photos of paper are also flattened to the page outline before OCR.
enum VisionOCRService {
    private static let targetDPI: CGFloat = 400
    private static let maxLongestEdge: CGFloat = 4800
    private static let goodConfidence: Float = 0.82
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    struct Result {
        var text: String
        var confidence: Float
        var characterCount: Int

        /// Rewards both confidence and the amount of text actually read.
        var score: Float {
            confidence * Float(min(characterCount, 4_000)).squareRoot()
        }

        static let empty = Result(text: "", confidence: 0, characterCount: 0)
    }

    static func recognizeText(in page: PDFPage) throws -> String {
        try Task.checkCancellation()
        guard let image = rasterize(page) else {
            return ""
        }
        return try bestRecognition(in: image).text
    }

    static func recognizeText(in image: CGImage) throws -> String {
        try bestRecognition(in: image).text
    }

    /// Image files (photos or scans). Honors EXIF rotation and straightens
    /// a photographed page before reading it.
    static func recognizeText(inImageAt url: URL) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return "" }
        let frameCount = max(CGImageSourceGetCount(source), 1)
        var pages: [String] = []
        for index in 0..<frameCount {
            try Task.checkCancellation()
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxLongestEdge
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                continue
            }
            let flattened = (try? flattenDocument(in: image)) ?? image
            let result = try bestRecognition(in: flattened)
            if !result.text.isEmpty {
                pages.append(result.text)
            }
        }
        return pages.joined(separator: "\n\n")
    }

    // MARK: - Passes

    private static func bestRecognition(in image: CGImage) throws -> Result {
        try Task.checkCancellation()
        var best = try recognize(image, orientation: .up)
        if best.confidence >= goodConfidence { return best }

        if let enhanced = enhance(image) {
            let retry = try recognize(enhanced, orientation: .up)
            if retry.score > best.score { best = retry }
            if best.confidence >= goodConfidence { return best }
        }

        // Sideways or upside-down scans read as little, low-confidence text.
        if best.characterCount < 200 || best.confidence < 0.5 {
            for orientation in [CGImagePropertyOrientation.right, .left, .down] {
                try Task.checkCancellation()
                let rotated = try recognize(image, orientation: orientation)
                if rotated.score > best.score * 1.25 { best = rotated }
            }
        }
        return best
    }

    private static func recognize(_ image: CGImage, orientation: CGImagePropertyOrientation) throws -> Result {
        try Task.checkCancellation()

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = recognitionLanguages()
        request.automaticallyDetectsLanguage = false
        // Catch footnotes, notary stamps and small print.
        request.minimumTextHeight = 0.006
        request.customWords = customWords

        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        try handler.perform([request])

        let observations = (request.results ?? []).compactMap { observation -> Line? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            return Line(box: observation.boundingBox, text: text, confidence: candidate.confidence)
        }
        guard !observations.isEmpty else { return .empty }

        let text = repairSplitIdentifiers(layout(observations))
        let characters = observations.reduce(0) { $0 + $1.text.count }
        let weighted = observations.reduce(Float(0)) { $0 + $1.confidence * Float($1.text.count) }
        return Result(
            text: text,
            confidence: characters > 0 ? weighted / Float(characters) : 0,
            characterCount: characters
        )
    }

    // MARK: - Layout

    private struct Line {
        var box: CGRect
        var text: String
        var confidence: Float
    }

    /// Joins boxes on the same visual line with spaces ("Nombre:" + "Juan
    /// Pérez" stay together) and keeps blank lines between paragraphs.
    private static func layout(_ boxes: [Line]) -> String {
        // Vision origin is bottom-left; read top to bottom.
        let sorted = boxes.sorted { $0.box.midY > $1.box.midY }
        var rows: [[Line]] = []
        for box in sorted {
            if let lastIndex = rows.indices.last,
               let anchor = rows[lastIndex].first,
               verticalOverlap(anchor.box, box.box) > 0.5 {
                rows[lastIndex].append(box)
            } else {
                rows.append([box])
            }
        }

        let heights = sorted.map(\.box.height).sorted()
        let typicalHeight = heights[heights.count / 2]

        var output: [String] = []
        var previousBottom: CGFloat?
        for row in rows {
            let ordered = row.sorted { $0.box.minX < $1.box.minX }
            let top = ordered.map(\.box.maxY).max() ?? 0
            if let previousBottom, previousBottom - top > typicalHeight * 1.2 {
                output.append("")
            }
            output.append(ordered.map(\.text).joined(separator: " "))
            previousBottom = ordered.map(\.box.minY).min() ?? top
        }
        return output.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// OCR often inserts a space inside identifiers ("HEHL 850315AB1",
    /// "juan.perez @ correo.com"), which hides them from detection.
    static func repairSplitIdentifiers(_ text: String) -> String {
        let fixes: [(String, String)] = [
            // CURP: 4 letters, 6-digit date, H/M, 5 letters, 2 alnum.
            (#"\b([A-ZÑ]{4})\s+(\d{6}[HM][A-ZÑ]{5}[A-Z0-9]{2})\b"#, "$1$2"),
            // RFC: 3–4 letters, 6-digit date, 3-char homoclave.
            (#"\b([A-ZÑ&]{3,4})\s+(\d{6}[A-Z0-9]{3})\b"#, "$1$2"),
            // Email split around @ or a dot in the domain.
            (#"([A-Za-z0-9._%+\-])\s*@\s+([A-Za-z0-9\-])"#, "$1@$2"),
            (#"([A-Za-z0-9._%+\-])\s+@\s*([A-Za-z0-9\-])"#, "$1@$2"),
            (#"(@[A-Za-z0-9\-]+)\s*\.\s+(com|mx|net|org|gob|edu)\b"#, "$1.$2")
        ]
        var output = text
        for (pattern, template) in fixes {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            output = regex.stringByReplacingMatches(
                in: output,
                range: NSRange(output.startIndex..., in: output),
                withTemplate: template
            )
        }
        return output
    }

    private static func verticalOverlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let smaller = min(a.height, b.height)
        guard smaller > 0 else { return 0 }
        return max(0, overlap) / smaller
    }

    // MARK: - Image preparation

    private static func rasterize(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }

        let longest = max(bounds.width, bounds.height)
        let scale = min(targetDPI / 72, maxLongestEdge / longest)
        var size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if page.rotation == 90 || page.rotation == 270 {
            size = CGSize(width: size.height, height: size.width)
        }
        size.width = max(size.width.rounded(), 1)
        size.height = max(size.height.rounded(), 1)

        let image = page.thumbnail(of: size, for: .mediaBox)
        var rect = CGRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// Grayscale, even out shadows and paper tone, then sharpen strokes.
    private static func enhance(_ image: CGImage) -> CGImage? {
        var output = CIImage(cgImage: image)

        let mono = CIFilter.colorControls()
        mono.inputImage = output
        mono.saturation = 0
        mono.contrast = 1.15
        if let result = mono.outputImage { output = result }

        let document = CIFilter.documentEnhancer()
        document.inputImage = output
        document.amount = 1.2
        if let result = document.outputImage { output = result }

        let sharpen = CIFilter.unsharpMask()
        sharpen.inputImage = output
        sharpen.radius = 1.5
        sharpen.intensity = 0.6
        if let result = sharpen.outputImage { output = result }

        return ciContext.createCGImage(output, from: CIImage(cgImage: image).extent)
    }

    /// Finds the sheet of paper in a photo and corrects its perspective.
    private static func flattenDocument(in image: CGImage) throws -> CGImage? {
        let request = VNDetectDocumentSegmentationRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard let document = request.results?.first, document.confidence > 0.6 else { return nil }

        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        func point(_ normalized: CGPoint) -> CGPoint {
            CGPoint(x: normalized.x * width, y: normalized.y * height)
        }

        // Skip when the page already fills the frame (a flat scan).
        let area = document.boundingBox.width * document.boundingBox.height
        guard area < 0.92, area > 0.2 else { return nil }

        let correction = CIFilter.perspectiveCorrection()
        correction.inputImage = CIImage(cgImage: image)
        correction.topLeft = point(document.topLeft)
        correction.topRight = point(document.topRight)
        correction.bottomLeft = point(document.bottomLeft)
        correction.bottomRight = point(document.bottomRight)
        guard let output = correction.outputImage else { return nil }
        return ciContext.createCGImage(output, from: output.extent)
    }

    // MARK: - Language

    private static let customWords = [
        "RFC", "CURP", "CLABE", "SAT", "IMSS", "ISSSTE", "INE", "INFONAVIT", "FOVISSSTE",
        "C.P.", "S.A.", "S.A. de C.V.", "S. de R.L.", "S.C.", "A.C.", "Lic.", "Licda.",
        "Notaría", "Notario", "Fedatario", "Apoderado", "Poderdante", "Arrendador", "Arrendatario",
        "Alcaldía", "Colonia", "Fracc.", "Fraccionamiento", "Delegación", "Municipio"
    ]

    private static let cachedLanguages: [String] = {
        let preferred = ["es-MX", "es-ES", "en-US"]
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        let supported = (try? probe.supportedRecognitionLanguages()) ?? []

        let matched = preferred.filter { code in
            supported.contains(code)
                || supported.contains(where: { $0.hasPrefix(String(code.prefix(2))) })
        }
        return matched.isEmpty ? Array(supported.prefix(3)) : matched
    }()

    private static func recognitionLanguages() -> [String] {
        cachedLanguages
    }
}
