import CryptoKit
import Foundation
import UIKit

/// Thread-safe, memory-bounded LRU caches for base64 image decoding and Markdown parsing.
/// Prevents repeated main-thread base64 decoding and AttributedString parsing during 120Hz scrolling and streaming.
public final class RenderCache: @unchecked Sendable {
    public static let shared = RenderCache()

    private let imageCache: NSCache<NSString, UIImage>
    private let markdownCache: NSCache<NSString, NSAttributedString>
    private var memoryWarningObserver: NSObjectProtocol?

    private init() {
        let imgCache = NSCache<NSString, UIImage>()
        imgCache.countLimit = 96
        imgCache.totalCostLimit = 48 * 1024 * 1024 // 48 MB decoded bitmaps
        self.imageCache = imgCache

        let mdCache = NSCache<NSString, NSAttributedString>()
        mdCache.countLimit = 450
        self.markdownCache = mdCache

        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearAll()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func clearAll() {
        imageCache.removeAllObjects()
        markdownCache.removeAllObjects()
    }

    // MARK: - Base64 Image Cache

    public func cachedImage(for raw: String) -> UIImage? {
        guard let key = imageCacheKey(for: raw) else { return nil }
        return imageCache.object(forKey: key)
    }

    public func decodedImage(for raw: String) -> UIImage? {
        guard let key = imageCacheKey(for: raw) else { return nil }
        if let existing = imageCache.object(forKey: key) {
            return existing
        }
        guard let image = Self.decodeAndPrepareImage(raw) else { return nil }
        imageCache.setObject(image, forKey: key, cost: Self.estimatedImageBytes(image))
        return image
    }

    /// Decodes an image off the main thread and caches the bitmap under `raw`.
    /// - Parameter load: For media the cache keeps in its own file, `raw` is only a reference;
    ///   `load` reads the file and returns its data URL. It runs off the main thread.
    public func decodeImageAsync(for raw: String, load: (@Sendable () -> String?)? = nil) async -> UIImage? {
        guard let key = imageCacheKey(for: raw) else { return nil }
        if let existing = imageCache.object(forKey: key) {
            return existing
        }
        let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = load == nil ? raw : load?() else { return nil }
            return Self.decodeAndPrepareImage(source)
        }.value
        if let decoded {
            imageCache.setObject(decoded, forKey: key, cost: Self.estimatedImageBytes(decoded))
        }
        return decoded
    }

    private func imageCacheKey(for raw: String) -> NSString? {
        if !raw.hasPrefix("data:"),
           !WorkspaceDiskStore.isMediaReference(raw),
           raw.count < 512 && (raw.contains("/") || raw.contains(".")) {
            return nil
        }
        guard !raw.isEmpty else { return nil }
        return Self.compactDigestKey(prefix: "img", text: raw)
    }

    private static func decodeAndPrepareImage(_ raw: String) -> UIImage? {
        let base64Part: String
        if let commaRange = raw.range(of: ",") {
            base64Part = String(raw[commaRange.upperBound...])
        } else {
            base64Part = raw
        }
        guard let data = Data(base64Encoded: base64Part, options: .ignoreUnknownCharacters),
              let image = UIImage(data: data) else {
            return nil
        }
        return image.preparingForDisplay() ?? image
    }

    private static func estimatedImageBytes(_ image: UIImage) -> Int {
        let width = Int(image.size.width * image.scale)
        let height = Int(image.size.height * image.scale)
        return max(1024, width * height * 4)
    }

    // MARK: - Markdown AttributedString Cache (UIKit UITextView)

    public func markdownAttributedString(
        for raw: String,
        isUser: Bool,
        fontSize: CGFloat = 13.8,
        lineSpacing: CGFloat = 3.5,
        textColor: UIColor,
        linkColor: UIColor,
        colorSignature: String
    ) -> NSAttributedString {
        let keyPrefix = "md_\(isUser ? "u" : "b")_\(Int(fontSize * 10))_\(Int(lineSpacing * 10))_\(colorSignature)"
        let key = Self.compactDigestKey(prefix: keyPrefix, text: raw)
        if let cached = markdownCache.object(forKey: key) {
            return cached
        }

        let built = Self.buildMarkdownAttributedString(
            raw: raw,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            textColor: textColor,
            linkColor: linkColor
        )
        markdownCache.setObject(built, forKey: key)
        return built
    }

    private static func buildMarkdownAttributedString(
        raw: String,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        textColor: UIColor,
        linkColor: UIColor
    ) -> NSAttributedString {
        let baseFont = UIFont(name: "PlusJakartaSans-Regular", size: fontSize)
            ?? UIFont.systemFont(ofSize: fontSize, weight: .regular)
        let boldFont = UIFont(name: "PlusJakartaSans-Bold", size: fontSize)
            ?? UIFont.systemFont(ofSize: fontSize, weight: .bold)
        let monoFont = UIFont(name: "JetBrainsMono-Medium", size: max(11.5, fontSize - 1.0))
            ?? UIFont.monospacedSystemFont(ofSize: max(11.5, fontSize - 1.0), weight: .medium)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping

        let result: NSMutableAttributedString
        if let parsed = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            result = NSMutableAttributedString(attributedString: NSAttributedString(parsed))
        } else {
            result = NSMutableAttributedString(string: raw)
        }

        let fullRange = NSRange(location: 0, length: result.length)
        guard fullRange.length > 0 else { return result }

        result.addAttribute(.paragraphStyle, value: paragraph, range: fullRange)
        result.addAttribute(.foregroundColor, value: textColor, range: fullRange)

        // Normalize inline intents/fonts from Foundation's Markdown parser onto BotLoft's typography.
        result.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
            if let existingFont = attrs[.font] as? UIFont {
                let traits = existingFont.fontDescriptor.symbolicTraits
                if traits.contains(.traitMonoSpace) {
                    result.addAttribute(.font, value: monoFont, range: range)
                } else if traits.contains(.traitBold) && traits.contains(.traitItalic) {
                    let descriptor = boldFont.fontDescriptor.withSymbolicTraits([.traitBold, .traitItalic])
                    let font = descriptor.map { UIFont(descriptor: $0, size: fontSize) } ?? boldFont
                    result.addAttribute(.font, value: font, range: range)
                } else if traits.contains(.traitBold) {
                    result.addAttribute(.font, value: boldFont, range: range)
                } else if traits.contains(.traitItalic) {
                    let descriptor = baseFont.fontDescriptor.withSymbolicTraits(.traitItalic)
                    let font = descriptor.map { UIFont(descriptor: $0, size: fontSize) } ?? baseFont
                    result.addAttribute(.font, value: font, range: range)
                } else {
                    result.addAttribute(.font, value: baseFont, range: range)
                }
            } else {
                result.addAttribute(.font, value: baseFont, range: range)
            }

            if attrs[.link] != nil {
                result.addAttribute(.foregroundColor, value: linkColor, range: range)
                result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        }

        return result
    }

    private static func compactDigestKey(prefix: String, text: String) -> NSString {
        let digest = SHA256.hash(data: Data(text.utf8))
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(prefix):\(text.count):\(hex)" as NSString
    }
}
