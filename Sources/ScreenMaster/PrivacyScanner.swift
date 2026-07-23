import AppKit
import Vision
import NaturalLanguage

/// One recognized line of text with its location in the scanned image.
struct RecognizedLine {
    let text: String
    let candidate: VNRecognizedText
    /// Top-left-origin pixel rect within the scanned image.
    let pixelRect: CGRect
}

/// On-device OCR via the Vision framework. Everything runs locally.
enum TextRecognizer {

    /// Recognize text in `image`. Completion fires on the main queue with
    /// lines sorted top-to-bottom.
    static func recognize(in image: CGImage, completion: @escaping ([RecognizedLine]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true

            let handler = VNImageRequestHandler(cgImage: image)
            var lines: [RecognizedLine] = []
            do {
                try handler.perform([request])
                let width = CGFloat(image.width), height = CGFloat(image.height)
                for observation in request.results ?? [] {
                    guard let candidate = observation.topCandidates(1).first else { continue }
                    lines.append(RecognizedLine(
                        text: candidate.string,
                        candidate: candidate,
                        pixelRect: pixelRect(fromNormalized: observation.boundingBox,
                                             width: width, height: height)))
                }
                lines.sort { $0.pixelRect.minY < $1.pixelRect.minY }
            } catch {
                NSLog("ScreenMaster: OCR failed: \(error)")
            }
            DispatchQueue.main.async { completion(lines) }
        }
    }

    /// The plain text of the image, in reading order (for the copy-text tool).
    static func plainText(in image: CGImage, completion: @escaping (String) -> Void) {
        recognize(in: image) { lines in
            completion(lines.map(\.text).joined(separator: "\n"))
        }
    }

    /// Vision boxes are normalized with a bottom-left origin; convert to
    /// top-left-origin pixels (the convention used for CGImage cropping).
    static func pixelRect(fromNormalized box: CGRect, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: box.minX * width,
               y: (1 - box.maxY) * height,
               width: box.width * width,
               height: box.height * height)
    }
}

/// Finds likely PII and secrets in a screenshot region: emails, phone
/// numbers, addresses, person names, credit cards, IBANs, SSNs, API keys and
/// tokens. Purely heuristic — results are shown as *suggestions* the user
/// can toggle, never applied silently.
enum PrivacyScanner {

    struct Hit {
        /// Top-left-origin pixel rect within the scanned image.
        var pixelRect: CGRect
        let reason: String
    }

    /// Scan `image` (already cropped to the selection). Completion fires on
    /// the main queue with merged, deduplicated hits.
    static func scan(image: CGImage, completion: @escaping ([Hit]) -> Void) {
        TextRecognizer.recognize(in: image) { lines in
            let width = CGFloat(image.width), height = CGFloat(image.height)
            var hits: [Hit] = []
            for line in lines {
                for match in matches(in: line.text) {
                    let rect = box(for: match.range, in: line, width: width, height: height)
                    hits.append(Hit(pixelRect: rect, reason: match.reason))
                }
            }
            completion(merge(hits))
        }
    }

    // MARK: - Detectors

    private struct Match {
        let range: Range<String.Index>
        let reason: String
    }

    private static let secretPatterns: [(pattern: String, reason: String)] = [
        (#"\bAKIA[0-9A-Z]{16}\b"#, "AWS access key"),
        (#"\bsk-[A-Za-z0-9_-]{20,}\b"#, "API key"),
        (#"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#, "GitHub token"),
        (#"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"#, "Slack token"),
        (#"\bAIza[0-9A-Za-z_-]{35}\b"#, "Google API key"),
        (#"\b[sr]k_(?:live|test)_[A-Za-z0-9]{16,}\b"#, "Stripe key"),
        (#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\b"#, "JWT"),
        (#"-----BEGIN [A-Z ]*PRIVATE KEY-----"#, "Private key"),
        (#"(?i)bearer\s+[A-Za-z0-9._~+/=-]{16,}"#, "Bearer token"),
        (#"(?i)(?:password|passwd|pwd)\s*[:=]\s*\S+"#, "Password"),
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "Email"),
        (#"\b\d{3}-\d{2}-\d{4}\b"#, "SSN"),
        (#"\b[A-Z]{2}\d{2}[A-Z0-9]{11,30}\b"#, "IBAN"),
    ]

    private static let compiledPatterns: [(regex: NSRegularExpression, reason: String)] =
        secretPatterns.compactMap { entry in
            (try? NSRegularExpression(pattern: entry.pattern)).map { ($0, entry.reason) }
        }

    private static let dataDetector = try? NSDataDetector(types:
        NSTextCheckingResult.CheckingType.phoneNumber.rawValue
        | NSTextCheckingResult.CheckingType.address.rawValue)

    private static func matches(in text: String) -> [Match] {
        var out: [Match] = []
        let fullRange = NSRange(text.startIndex..., in: text)

        for (regex, reason) in compiledPatterns {
            regex.enumerateMatches(in: text, range: fullRange) { result, _, _ in
                if let nsRange = result?.range, let range = Range(nsRange, in: text) {
                    out.append(Match(range: range, reason: reason))
                }
            }
        }

        dataDetector?.enumerateMatches(in: text, range: fullRange) { result, _, _ in
            guard let result, let range = Range(result.range, in: text) else { return }
            let reason = result.resultType == .phoneNumber ? "Phone number" : "Address"
            out.append(Match(range: range, reason: reason))
        }

        out.append(contentsOf: creditCardMatches(in: text))

        // High-entropy tokens: catches keys the specific patterns miss.
        for tokenRange in tokenRanges(in: text) {
            let token = String(text[tokenRange])
            if isLikelySecret(token) {
                out.append(Match(range: tokenRange, reason: "Possible secret"))
            }
        }

        // Person names via on-device natural-language tagging.
        if text.count < 200 {
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = text
            let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word,
                                 scheme: .nameType, options: options) { tag, range in
                if tag == .personalName {
                    out.append(Match(range: range, reason: "Name"))
                }
                return true
            }
        }
        return out
    }

    private static func tokenRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        var index = text.startIndex
        while index <= text.endIndex {
            let isBreak = index == text.endIndex || text[index].isWhitespace
            if isBreak {
                if let s = start, text.distance(from: s, to: index) >= 20 {
                    ranges.append(s..<index)
                }
                start = nil
            } else if start == nil {
                start = index
            }
            if index == text.endIndex { break }
            index = text.index(after: index)
        }
        return ranges
    }

    private static func isLikelySecret(_ raw: String) -> Bool {
        let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`,;()[]{}<>"))
        guard token.count >= 20, !token.contains("://"), !token.contains("@") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+/=_-."))
        guard token.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let hasDigit = token.contains { $0.isNumber }
        let hasAlpha = token.contains { $0.isLetter }
        guard hasDigit, hasAlpha else { return false }
        return shannonEntropy(token) >= 3.5
    }

    private static func shannonEntropy(_ s: String) -> Double {
        var counts: [Character: Double] = [:]
        for c in s { counts[c, default: 0] += 1 }
        let n = Double(s.count)
        return counts.values.reduce(0) { entropy, count in
            let p = count / n
            return entropy - p * log2(p)
        }
    }

    /// Credit-card numbers need a Luhn check to avoid flagging every long
    /// number (invoice IDs, timestamps…). Runs as its own pass because the
    /// digits may contain spaces/dashes.
    private static func creditCardMatches(in text: String) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: #"\b(?:\d[ -]?){13,19}\b"#) else { return [] }
        var out: [Match] = []
        regex.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { result, _, _ in
            guard let nsRange = result?.range, let range = Range(nsRange, in: text) else { return }
            let digits = text[range].filter(\.isNumber)
            if (13...19).contains(digits.count), luhnValid(digits) {
                out.append(Match(range: range, reason: "Card number"))
            }
        }
        return out
    }

    private static func luhnValid(_ digits: String) -> Bool {
        var sum = 0
        for (offset, char) in digits.reversed().enumerated() {
            guard var value = char.wholeNumberValue else { return false }
            if offset % 2 == 1 {
                value *= 2
                if value > 9 { value -= 9 }
            }
            sum += value
        }
        return sum % 10 == 0
    }

    // MARK: - Geometry

    private static func box(for range: Range<String.Index>, in line: RecognizedLine,
                            width: CGFloat, height: CGFloat) -> CGRect {
        if let observation = try? line.candidate.boundingBox(for: range) {
            return TextRecognizer.pixelRect(fromNormalized: observation.boundingBox,
                                            width: width, height: height)
        }
        return line.pixelRect // fall back to the whole line
    }

    private static func merge(_ hits: [Hit]) -> [Hit] {
        var merged: [Hit] = []
        for hit in hits {
            var hit = hit
            var didMerge = true
            while didMerge {
                didMerge = false
                for (index, existing) in merged.enumerated()
                where existing.pixelRect.insetBy(dx: -4, dy: -4).intersects(hit.pixelRect) {
                    hit.pixelRect = existing.pixelRect.union(hit.pixelRect)
                    merged.remove(at: index)
                    didMerge = true
                    break
                }
            }
            merged.append(hit)
        }
        return merged
    }
}
