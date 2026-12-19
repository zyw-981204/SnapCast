import AppKit
import CoreGraphics
import Foundation
import SnapCastCore

public enum DevExportError: LocalizedError, Sendable {
    case pngEncodingFailed

    public var errorDescription: String? {
        switch self {
        case .pngEncodingFailed:
            return "截图 PNG 编码失败，无法导出。"
        }
    }
}

/// Developer & AI-agent friendly clipboard and file-path export utilities.
/// Designed for zero-friction pasting into terminal agents (Claude Code / Codex),
/// Markdown documents, PR descriptions, and HTML/API payloads.
@MainActor
public enum DevExportHelper {
    /// Saves the image as a lossless PNG in the configured SnapCast save directory
    /// and copies its exact POSIX file path (`url.path`) as plain text to the clipboard.
    @discardableResult
    public static func saveAndCopyPath(image: CGImage, settings: SnapCastSettings) throws -> URL {
        let url = try writePNG(image: image, settings: settings)
        copyFilePath(url)
        return url
    }

    /// Saves the image as a lossless PNG and copies a Markdown image link (`![SnapCast](/path/to/file.png)`).
    @discardableResult
    public static func copyAsMarkdown(image: CGImage, settings: SnapCastSettings) throws -> URL {
        let url = try writePNG(image: image, settings: settings)
        let markdown = "![SnapCast](\(url.path))"
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(markdown, forType: .string)
        return url
    }

    /// Encodes the image as a `data:image/png;base64,...` URI and copies it to the clipboard.
    @discardableResult
    public static func copyAsBase64DataURI(image: CGImage) -> Bool {
        guard let pngData = AnnotationRenderer.pngData(from: image) else {
            return false
        }
        let dataURI = "data:image/png;base64,\(pngData.base64EncodedString())"
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(dataURI, forType: .string)
    }

    /// Copies the exact POSIX path string of `url` to the system clipboard.
    public static func copyFilePath(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }

    private static func writePNG(image: CGImage, settings: SnapCastSettings) throws -> URL {
        guard let pngData = AnnotationRenderer.pngData(from: image) else {
            throw DevExportError.pngEncodingFailed
        }
        let url = try settings.makeOutputURL(prefix: "SnapCast", ext: "png")
        try pngData.write(to: url, options: .atomic)
        return url
    }
}
