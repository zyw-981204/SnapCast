import CoreGraphics
import Testing
@testable import SnapCastCore

@Suite("BeautifyRenderer Tests")
struct BeautifyRendererTests {

    private func makeSyntheticScreenshot(width: Int, height: Int, dark: Bool = true) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        if dark {
            ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1))
        } else {
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1))
        }
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Add colorful inner card so CIAreaAverage has a rich hue signal
        ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 1))
        ctx.fill(CGRect(x: 24, y: 24, width: width - 48, height: height - 48))
        return ctx.makeImage()!
    }

    @Test("All 7 backdrop presets render padded non-blank images and transparent leaves outer corners clear")
    func rendersAllSevenBackdropPresets() throws {
        let src = makeSyntheticScreenshot(width: 240, height: 160)

        for preset in BeautifyBackdropPreset.allCases {
            #expect(!preset.displayName.isEmpty)
            #expect(!preset.previewColors.isEmpty)

            let config = BeautifyConfig(preset: preset, padding: 40, cornerRadius: 14, shadowIntensity: 0.4)
            let out = try #require(BeautifyRenderer.render(image: src, config: config))
            #expect(out.width == 320)
            #expect(out.height == 240)

            let corner = try #require(
                AnnotationRenderer.pixelColor(
                    in: out,
                    atLocalPoint: CGPoint(x: 4, y: 236),
                    screenSize: CGSize(width: 320, height: 240),
                    backingScale: 1.0
                )
            )
            if preset == .transparent {
                #expect(corner.a < 0.05, "Transparent backdrop outer corner must have alpha ~0")
            } else {
                #expect(corner.a > 0.95, "Gradient preset \(preset) must fill outer backdrop opaquely")
            }
        }
    }

    @Test("Aspect ratios expand canvas cleanly to 16:9, 4:3, and 1:1 without cropping source")
    func honorsAllAspectRatios() throws {
        let src = makeSyntheticScreenshot(width: 200, height: 200)

        for aspect in BeautifyAspectRatio.allCases {
            #expect(!aspect.displayName.isEmpty)
            let config = BeautifyConfig(preset: .aurora, padding: 30, aspectRatio: aspect)
            let out = try #require(BeautifyRenderer.render(image: src, config: config))
            #expect(out.width >= 260)
            #expect(out.height >= 260)

            if let target = aspect.targetWidthOverHeight {
                let actual = CGFloat(out.width) / CGFloat(out.height)
                #expect(abs(actual - target) < 0.02, "Aspect \(aspect) expected \(target), got \(actual)")
            }
        }
    }

    @Test("Window chrome adds macOS traffic-light titlebar height cleanly for dark and light sources")
    func addsSyntheticWindowChrome() throws {
        for isDark in [true, false] {
            let src = makeSyntheticScreenshot(width: 240, height: 160, dark: isDark)
            let plain = try #require(
                BeautifyRenderer.render(image: src, config: BeautifyConfig(preset: .midnight, padding: 20, showWindowChrome: false))
            )
            let chromed = try #require(
                BeautifyRenderer.render(image: src, config: BeautifyConfig(preset: .midnight, padding: 20, showWindowChrome: true))
            )
            #expect(chromed.width == plain.width)
            #expect(chromed.height == plain.height + 28)
        }
    }
}
