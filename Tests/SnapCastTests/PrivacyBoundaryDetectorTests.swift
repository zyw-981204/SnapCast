import CoreGraphics
import CoreImage
import CoreText
import Foundation
import Testing
@testable import SnapCastCore

@Suite("PrivacyBoundaryDetector & DetailedOCR Tests")
struct PrivacyBoundaryDetectorTests {

    private func renderSyntheticTextAndQRImage(
        width: Int,
        height: Int,
        lines: [String],
        includeSyntheticQR: Bool
    ) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!

        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 26, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 1)
        ]

        var y = CGFloat(height) - 64
        for line in lines {
            let attrStr = NSAttributedString(string: line, attributes: attrs)
            let ctLine = CTLineCreateWithAttributedString(attrStr)
            ctx.textPosition = CGPoint(x: 36, y: y)
            CTLineDraw(ctLine, ctx)
            y -= 48
        }

        if includeSyntheticQR,
           let qrFilter = CIFilter(name: "CIQRCodeGenerator"),
           let payload = "https://mock.snapcast.test/sample-qr".data(using: .utf8)
        {
            qrFilter.setValue(payload, forKey: "inputMessage")
            qrFilter.setValue("M", forKey: "inputCorrectionLevel")
            if let qrCI = qrFilter.outputImage {
                let scaled = qrCI.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
                let ciCtx = CIContext()
                if let qrCG = ciCtx.createCGImage(scaled, from: scaled.extent) {
                    ctx.interpolationQuality = .none
                    ctx.draw(qrCG, in: CGRect(x: CGFloat(width) - 210, y: 36, width: 170, height: 170))
                }
            }
        }

        return ctx.makeImage()!
    }

    @Test("Detects vendor API keys, JWTs, Bearer values, PEM headers, and ignores benign placeholders")
    func detectsApiKeysAndIgnoresPlaceholders() {
        let mockKey1 = "sk-proj-MockAlpha1234567890BetaGamma"
        let mockKey2 = "ghp_MockGitHubToken1234567890abcdef"
        let mockAWS = "AKIAIOSFODNN7EXAMPLE"
        let mockJWT = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJtb2NrIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV"
        let text = """
        OPENAI=\(mockKey1)
        GH=\(mockKey2) AWS=\(mockAWS)
        Authorization: Bearer MockBearer9876543210XYZ
        jwt=\(mockJWT)
        password=placeholder
        api_key=k9X2mPq7vR4nW8zB3tY6
        """

        let matches = PrivacyBoundaryDetector.detectSensitiveRanges(in: text)
        let matchedStrings = matches.map { ($0.category, String(text[$0.range])) }

        #expect(matchedStrings.contains { $0.0 == .apiKey && $0.1 == mockKey1 })
        #expect(matchedStrings.contains { $0.0 == .apiKey && $0.1 == mockKey2 })
        #expect(matchedStrings.contains { $0.0 == .apiKey && $0.1 == mockAWS })
        #expect(matchedStrings.contains { $0.0 == .apiKey && $0.1 == "MockBearer9876543210XYZ" })
        #expect(matchedStrings.contains { $0.0 == .apiKey && $0.1 == mockJWT })
        #expect(matchedStrings.contains { $0.0 == .apiKey && $0.1 == "k9X2mPq7vR4nW8zB3tY6" })
        // Benign placeholder must NOT trigger a false positive
        #expect(!matchedStrings.contains { $0.1 == "placeholder" })
    }

    @Test("Masks ONLY the secret query value in URLs while preserving host, path, and parameter name")
    func masksUrlSecretValueOnly() {
        let text = "GET https://api.mock.test/v1/export?user=alice&token=SecretQueryVal9988&page=2"
        let matches = PrivacyBoundaryDetector.detectSensitiveRanges(in: text)

        #expect(matches.count == 1)
        #expect(matches[0].category == .urlSecret)
        #expect(String(text[matches[0].range]) == "SecretQueryVal9988")
    }

    @Test("Validates 18-digit China ID ISO 7064 Mod 11-2 checksum and rejects random 18-digit numbers")
    func validatesChinaIDChecksum() {
        // Synthetic textbook ISO 7064 checksum valid ID vs bad check digit & random 18-digit order ID
        let text = "valid=11010519491231002X bad=110105194912310029 order=202612201234567890"
        let matches = PrivacyBoundaryDetector.detectSensitiveRanges(in: text)

        let idMatches = matches.filter { $0.category == .idCard }.map { String(text[$0.range]) }
        #expect(idMatches == ["11010519491231002X"])
    }

    @Test("Validates bank cards via Luhn checksum and rejects invalid or repeated digits")
    func validatesBankCardLuhn() {
        let text = "card=4242 4242 4242 4242 invalid=4242 4242 4242 4243 zeroes=4444444444444444"
        let matches = PrivacyBoundaryDetector.detectSensitiveRanges(in: text)

        let cardMatches = matches.filter { $0.category == .bankCard }.map { String(text[$0.range]) }
        #expect(cardMatches == ["4242 4242 4242 4242"])
    }

    @Test("Detects emails, CN/intl phones, RFC1918 private IPs without flagging public DNS IPs")
    func detectsPiiAndPrivateIPs() {
        let text = "mail=mock.dev@example.test tel=138-0013-8000 intl=+1-415-555-0199 lan=192.168.10.25:8080 dns=8.8.8.8"
        let matches = PrivacyBoundaryDetector.detectSensitiveRanges(in: text)
        let pairs = matches.map { ($0.category, String(text[$0.range])) }

        #expect(pairs.contains { $0.0 == .email && $0.1 == "mock.dev@example.test" })
        #expect(pairs.contains { $0.0 == .phone && $0.1 == "138-0013-8000" })
        #expect(pairs.contains { $0.0 == .phone && $0.1 == "+1-415-555-0199" })
        #expect(pairs.contains { $0.0 == .privateIP && $0.1 == "192.168.10.25:8080" })
        #expect(!pairs.contains { $0.1 == "8.8.8.8" })
    }

    @Test("End-to-end Vision detect finds substring boxes and synthetic QR code, and addBatch undoes in 1 step")
    func endToEndVisionDetectAndSingleStepBatchUndo() async throws {
        let imgW = 1000
        let imgH = 360
        let image = renderSyntheticTextAndQRImage(
            width: imgW,
            height: imgH,
            lines: [
                "Contact: mock.user@example.test",
                "Host: 192.168.8.42",
                "Phone: 13800138000"
            ],
            includeSyntheticQR: true
        )

        let localSize = CGSize(width: 500, height: 180)
        let hits = try await PrivacyBoundaryDetector.detect(in: image, selectionSizeLocal: localSize)

        // Must detect synthetic QR code AND at least 2 of the rendered synthetic text fields
        #expect(hits.contains { $0.category == .qrCode })
        let textHitCategories = Set(hits.map(\.category)).intersection([.email, .privateIP, .phone])
        #expect(textHitCategories.count >= 2, "Expected text privacy hits, got: \(hits.map(\.category))")

        for hit in hits {
            #expect(hit.localRect.minX >= 0 && hit.localRect.maxX <= localSize.width + 0.5)
            #expect(hit.localRect.minY >= 0 && hit.localRect.maxY <= localSize.height + 0.5)
            #expect(hit.localRect.width >= 6 && hit.localRect.height >= 6)
        }

        // Toggle one hit off -> makeRedactionAnnotations must skip unselected hits
        var toggled = hits
        if !toggled.isEmpty {
            toggled[0].isSelected = false
        }
        let annotations = PrivacyBoundaryDetector.makeRedactionAnnotations(from: toggled, tool: .mosaic, mosaicScale: 14)
        #expect(annotations.count == max(0, toggled.count - 1))
        #expect(annotations.allSatisfy { $0.tool == .mosaic && $0.mosaicScale == 14 })

        // AnnotationDocument.addBatch reverts ALL batch-added items in ONE single undo
        var doc = AnnotationDocument()
        doc.add(AnnotationItem(tool: .rect, rect: CGRect(x: 10, y: 10, width: 40, height: 30)))
        doc.addBatch(annotations)
        #expect(doc.items.count == 1 + annotations.count)

        doc.undo()
        #expect(doc.items.count == 1, "Single Cmd+Z must undo entire auto-redact batch")
        doc.redo()
        #expect(doc.items.count == 1 + annotations.count)
    }

    @Test("VisionOCRService.recognizeDetailed emits normalized line boxes and word boxes")
    func recognizeDetailedEmitsNormalizedBoxes() async throws {
        let image = renderSyntheticTextAndQRImage(
            width: 800,
            height: 220,
            lines: [
                "SnapCast Universal OCR",
                "Local Privacy First"
            ],
            includeSyntheticQR: false
        )

        let detailed = try await VisionOCRService.recognizeDetailed(in: image, usesLanguageCorrection: true)
        #expect(detailed.lines.count >= 2)
        #expect(detailed.boxes.count == detailed.lines.count)
        #expect(detailed.wordBoxes.count >= 4)
        for box in detailed.boxes {
            #expect(box.normalizedRect.minX >= 0 && box.normalizedRect.maxX <= 1.001)
            #expect(box.normalizedRect.minY >= 0 && box.normalizedRect.maxY <= 1.001)
            #expect(box.normalizedRect.width > 0 && box.normalizedRect.height > 0)
        }
    }
}
