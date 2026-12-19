import CoreGraphics
import Foundation
import Vision

/// Categories of sensitive visual/textual content detected by `PrivacyBoundaryDetector`.
public enum PrivacyCategory: String, CaseIterable, Sendable, Codable {
    case apiKey
    case phone
    case email
    case idCard
    case bankCard
    case privateIP
    case urlSecret
    case qrCode

    public var displayName: String {
        switch self {
        case .apiKey: return "密钥"
        case .phone: return "手机号"
        case .email: return "邮箱"
        case .idCard: return "身份证"
        case .bankCard: return "银行卡"
        case .privateIP: return "内网IP"
        case .urlSecret: return "链接令牌"
        case .qrCode: return "二维码"
        }
    }
}

/// Detected sensitive bounding box in selection-local AppKit coordinates (bottom-left origin, points).
/// Intentionally stores NO matched plaintext string so secrets are never persisted or logged.
public struct PrivacyHit: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let category: PrivacyCategory
    public let localRect: CGRect
    public var isSelected: Bool

    public init(
        id: UUID = UUID(),
        category: PrivacyCategory,
        localRect: CGRect,
        isSelected: Bool = true
    ) {
        self.id = id
        self.category = category
        self.localRect = localRect.standardized
        self.isSelected = isSelected
    }
}

/// 100% offline Vision + validated regex/checksum sensitive boundary detector.
/// Produces character-exact bounding boxes for secrets, PII, private IPs, URL secret tokens, and QR codes.
public enum PrivacyBoundaryDetector {

    /// Runs offline Vision OCR (`usesLanguageCorrection = false` to avoid corrupting keys/IPs/emails)
    /// and barcode detection in a single pass, returning selection-local `PrivacyHit` bounding boxes.
    public static func detect(
        in image: CGImage,
        selectionSizeLocal: CGSize
    ) async throws -> [PrivacyHit] {
        guard image.width >= 4, image.height >= 4,
              selectionSizeLocal.width >= 4, selectionSizeLocal.height >= 4
        else {
            return []
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let textRequest = VNRecognizeTextRequest()
                    textRequest.recognitionLevel = .accurate
                    textRequest.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                    // CRITICAL: keep language correction OFF so API keys, JWTs, IPs, and emails stay intact.
                    textRequest.usesLanguageCorrection = false

                    let barcodeRequest = VNDetectBarcodesRequest()
                    barcodeRequest.symbologies = [.qr, .aztec, .dataMatrix, .pdf417]

                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    try handler.perform([textRequest, barcodeRequest])

                    let sw = selectionSizeLocal.width
                    let sh = selectionSizeLocal.height
                    let bounds = CGRect(origin: .zero, size: selectionSizeLocal)

                    var rawHits: [PrivacyHit] = []

                    // 1. Character-exact text matches via `VNRecognizedText.boundingBox(for:)`
                    for observation in textRequest.results ?? [] {
                        guard let candidate = observation.topCandidates(1).first else { continue }
                        let lineText = candidate.string
                        guard !lineText.isEmpty else { continue }

                        let matches = detectSensitiveRanges(in: lineText)
                        for match in matches {
                            let normBox: CGRect
                            if let rectObs = try? candidate.boundingBox(for: match.range) {
                                normBox = rectObs.boundingBox
                            } else {
                                normBox = observation.boundingBox
                            }

                            // Vision normalized coordinates are bottom-left origin, identical to AppKit selection-local coords
                            let local = CGRect(
                                x: normBox.minX * sw,
                                y: normBox.minY * sh,
                                width: normBox.width * sw,
                                height: normBox.height * sh
                            )
                            let padded = CoordinateMapper.clampRect(local.insetBy(dx: -3.0, dy: -3.0), to: bounds)
                            guard padded.width >= 6, padded.height >= 6 else { continue }

                            rawHits.append(PrivacyHit(category: match.category, localRect: padded, isSelected: true))
                        }
                    }

                    // 2. QR / 2D barcode hits
                    for barcode in barcodeRequest.results ?? [] {
                        let normBox = barcode.boundingBox
                        let local = CGRect(
                            x: normBox.minX * sw,
                            y: normBox.minY * sh,
                            width: normBox.width * sw,
                            height: normBox.height * sh
                        )
                        let padded = CoordinateMapper.clampRect(local.insetBy(dx: -4.0, dy: -4.0), to: bounds)
                        guard padded.width >= 12, padded.height >= 12 else { continue }
                        rawHits.append(PrivacyHit(category: .qrCode, localRect: padded, isSelected: true))
                    }

                    let merged = mergeOverlappingHits(rawHits)
                    let sorted = merged.sorted { lhs, rhs in
                        if abs(lhs.localRect.midY - rhs.localRect.midY) > 10 {
                            return lhs.localRect.midY > rhs.localRect.midY
                        }
                        return lhs.localRect.minX < rhs.localRect.minX
                    }

                    continuation.resume(returning: sorted)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Pure deterministic sensitive-range scanner with ISO 7064 Mod 11-2 ID card checksum,
    /// Luhn bank-card checksum, Shannon entropy secret validation, and URL query-value-only masking.
    public static func detectSensitiveRanges(
        in text: String
    ) -> [(category: PrivacyCategory, range: Range<String.Index>)] {
        guard !text.isEmpty else { return [] }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var accepted: [(category: PrivacyCategory, nsRange: NSRange)] = []

        func overlapsExisting(_ candidate: NSRange) -> Bool {
            accepted.contains { existing in
                NSIntersectionRange(existing.nsRange, candidate).length > 0
            }
        }

        func addMatches(
            pattern: NSRegularExpression,
            category: PrivacyCategory,
            captureGroup: Int = 0,
            validator: ((String) -> Bool)? = nil
        ) {
            for match in pattern.matches(in: text, options: [], range: fullRange) {
                guard captureGroup < match.numberOfRanges else { continue }
                let nsRange = match.range(at: captureGroup)
                guard nsRange.location != NSNotFound, nsRange.length > 0 else { continue }
                guard !overlapsExisting(nsRange) else { continue }

                if let validator {
                    let slice = nsText.substring(with: nsRange)
                    guard validator(slice) else { continue }
                }
                accepted.append((category, nsRange))
            }
        }

        // Priority 1: Vendor API keys, JWTs, PEM headers, Bearer values
        for regex in CompiledPatterns.vendorSecrets {
            addMatches(pattern: regex, category: .apiKey)
        }
        addMatches(pattern: CompiledPatterns.bearerToken, category: .apiKey, captureGroup: 1)

        // Priority 2: URL secret query parameter VALUES ONLY (must run before generic `key=value` secret matcher
        // so `&token=...` is categorized as `.urlSecret` instead of generic `.apiKey`)
        addMatches(pattern: CompiledPatterns.urlSecretParamValue, category: .urlSecret, captureGroup: 1)

        // Priority 3: Generic high-entropy `key=value` secret assignments (config/env files)
        addMatches(
            pattern: CompiledPatterns.keyValueSecret,
            category: .apiKey,
            captureGroup: 1,
            validator: { isPlausibleHighEntropySecret($0) }
        )

        // Priority 3: Email addresses
        addMatches(pattern: CompiledPatterns.email, category: .email)

        // Priority 4: 18-digit Mainland China Resident ID (ISO 7064 Mod 11-2 checksum verified)
        addMatches(
            pattern: CompiledPatterns.chinaIDCard,
            category: .idCard,
            captureGroup: 1,
            validator: { isValidChinaIDChecksum($0) }
        )

        // Priority 5: 16–19 digit payment/bank cards (Luhn Mod-10 checksum verified)
        addMatches(
            pattern: CompiledPatterns.bankCard,
            category: .bankCard,
            captureGroup: 1,
            validator: { isValidBankCardLuhn($0) }
        )

        // Priority 6: Private RFC1918 IPv4 addresses (+ optional port)
        addMatches(pattern: CompiledPatterns.privateIP, category: .privateIP)

        // Priority 7: CN & International phone numbers
        addMatches(pattern: CompiledPatterns.chinaPhone, category: .phone)
        addMatches(pattern: CompiledPatterns.intlPhone, category: .phone)

        // Sort left-to-right and convert NSRange -> Range<String.Index>
        return accepted
            .sorted { $0.nsRange.location < $1.nsRange.location }
            .compactMap { entry in
                guard let swiftRange = Range(entry.nsRange, in: text) else { return nil }
                return (category: entry.category, range: swiftRange)
            }
    }

    /// Converts all selected `PrivacyHit` regions into destructive `.mosaic` or `.blur` `AnnotationItem`s
    /// ready for `AnnotationDocument.addBatch(_:)`.
    public static func makeRedactionAnnotations(
        from hits: [PrivacyHit],
        tool: AnnotationTool = .mosaic,
        mosaicScale: CGFloat = 14
    ) -> [AnnotationItem] {
        let effectiveTool: AnnotationTool = (tool == .blur) ? .blur : .mosaic
        let effectiveScale = max(4.0, mosaicScale)

        return hits.compactMap { hit in
            guard hit.isSelected else { return nil }
            let r = hit.localRect.standardized
            guard r.width >= 2, r.height >= 2 else { return nil }
            return AnnotationItem(
                tool: effectiveTool,
                rect: r,
                startPoint: r.origin,
                endPoint: CGPoint(x: r.maxX, y: r.maxY),
                points: [],
                color: RGBAColor.palette[0],
                lineWidth: 4.0,
                text: "",
                stepNumber: 0,
                mosaicScale: effectiveScale
            )
        }
    }

    // MARK: - Validators & Overlap Merge

    /// ISO 7064 Mod 11-2 check-digit validator for 18-digit Mainland China Resident ID numbers.
    internal static func isValidChinaIDChecksum(_ raw: String) -> Bool {
        let chars = Array(raw.uppercased())
        guard chars.count == 18 else { return false }

        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let checkMap: [Character] = ["1", "0", "X", "9", "8", "7", "6", "5", "4", "3", "2"]

        var sum = 0
        for i in 0..<17 {
            guard let digit = chars[i].wholeNumberValue else { return false }
            sum += digit * weights[i]
        }
        return chars[17] == checkMap[sum % 11]
    }

    /// Luhn Mod-10 checksum validator for 16–19 digit payment/bank card numbers.
    internal static func isValidBankCardLuhn(_ raw: String) -> Bool {
        let digits = raw.compactMap(\.wholeNumberValue)
        guard (16...19).contains(digits.count) else { return false }
        // Reject trivial repeated-digit runs (e.g. "0000000000000000")
        if Set(digits).count <= 1 { return false }
        // Require realistic card network IIN leading digit (3=Amex/JCB, 4=Visa, 5=MC, 6=UnionPay/Discover)
        guard [3, 4, 5, 6].contains(digits[0]) else { return false }

        var sum = 0
        var shouldDouble = false
        for digit in digits.reversed() {
            var val = digit
            if shouldDouble {
                val *= 2
                if val > 9 { val -= 9 }
            }
            sum += val
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }

    /// Checks Shannon entropy and character diversity so generic words (`password=placeholder`)
    /// are ignored while real random secrets/tokens are caught.
    internal static func isPlausibleHighEntropySecret(_ value: String) -> Bool {
        guard value.count >= 12 else { return false }
        let lower = value.lowercased()
        let benignPlaceholders: Set<String> = [
            "your_api_key", "your-api-key", "placeholder", "example_token",
            "change_me_now", "xxxxxxxxxxxx", "undefined_val"
        ]
        if benignPlaceholders.contains(lower) { return false }

        var counts: [Character: Int] = [:]
        var hasDigit = false
        var hasLetter = false
        for ch in value {
            counts[ch, default: 0] += 1
            if ch.isNumber { hasDigit = true }
            if ch.isLetter { hasLetter = true }
        }
        guard hasDigit && hasLetter else { return false }

        let total = Double(value.count)
        var entropy = 0.0
        for count in counts.values {
            let p = Double(count) / total
            entropy -= p * log2(p)
        }
        return entropy >= 3.1
    }

    private static func mergeOverlappingHits(_ hits: [PrivacyHit]) -> [PrivacyHit] {
        guard hits.count > 1 else { return hits }
        var merged: [PrivacyHit] = []
        merged.reserveCapacity(hits.count)

        for hit in hits {
            if let idx = merged.firstIndex(where: {
                $0.category == hit.category
                    && $0.localRect.insetBy(dx: -2, dy: -2).intersects(hit.localRect)
            }) {
                let combined = merged[idx].localRect.union(hit.localRect)
                merged[idx] = PrivacyHit(
                    id: merged[idx].id,
                    category: hit.category,
                    localRect: combined,
                    isSelected: merged[idx].isSelected && hit.isSelected
                )
            } else {
                merged.append(hit)
            }
        }
        return merged
    }

    // MARK: - Compiled Regular Expressions (Immutable & Thread-Safe)

    private enum CompiledPatterns {
        private static func make(_ pattern: String) -> NSRegularExpression {
            // All patterns are static compile-time literals validated by unit tests.
            try! NSRegularExpression(pattern: pattern, options: [])
        }

        static let vendorSecrets: [NSRegularExpression] = [
            // OpenAI / Anthropic / Stripe sk-...
            make(#"(?<![A-Za-z0-9_-])sk-(?:proj-|ant-|live-|test-)?[A-Za-z0-9_-]{16,}(?![A-Za-z0-9_-])"#),
            // GitHub classic & fine-grained PATs
            make(#"(?<![A-Za-z0-9_])(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}(?![A-Za-z0-9_])"#),
            make(#"(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{22,}(?![A-Za-z0-9_])"#),
            // AWS Access Key IDs
            make(#"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"#),
            // Google API keys
            make(#"(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{30,}(?![A-Za-z0-9_-])"#),
            // Slack tokens
            make(#"(?<![A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}(?![A-Za-z0-9_-])"#),
            // JWTs (header.payload.signature)
            make(#"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?![A-Za-z0-9_-])"#),
            // PEM private key header lines
            make(#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#)
        ]

        static let bearerToken = make(#"(?i)\bBearer\s+([A-Za-z0-9._~+/=-]{16,})"#)
        static let keyValueSecret = make(
            #"(?i)\b(?:api[_-]?key|access[_-]?token|auth[_-]?token|secret[_-]?key|client[_-]?secret|password|passwd|token|secret)\s*[:=]\s*["']?([A-Za-z0-9._~+/=-]{12,})["']?"#
        )

        // Masks ONLY the query parameter value after `=`
        static let urlSecretParamValue = make(
            #"(?i)[?&](?:token|access_token|api_key|apikey|key|secret|sig|signature|auth|session|jwt|passwd|password)=([^&#\s"']{6,})"#
        )

        static let email = make(
            #"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]+\.[A-Za-z]{2,12}(?![A-Za-z0-9.-])"#
        )

        static let chinaIDCard = make(
            #"(?<!\d)([1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx])(?![\dXx])"#
        )

        static let bankCard = make(
            #"(?<!\d)((?:\d[ -]?){15,18}\d)(?!\d)"#
        )

        static let privateIP = make(
            #"(?<!\d)(?:10(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}|172\.(?:1[6-9]|2\d|3[0-1])(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){2}|192\.168(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){2})(?::\d{1,5})?(?!\d)"#
        )

        static let chinaPhone = make(
            #"(?<!\d)(?:\+?86[-.\s]?)?1[3-9]\d[-.\s]?\d{4}[-.\s]?\d{4}(?!\d)"#
        )

        static let intlPhone = make(
            #"(?<!\d)(?:\+[1-9]\d{0,2}[-.\s](?:\(?\d{2,4}\)?[-.\s]?){2,3}\d{3,4}|\(\d{3}\)[-.\s]?\d{3}[-.\s]?\d{4})(?!\d)"#
        )
    }
}
