import Foundation

/// Pure clipboard payload formatters for Galley's three copy commands (`Cmd+C`, `Cmd+Shift+C`,
/// and `Cmd+Shift+Opt+C`).
public enum ClipboardFormatter {
    /// Returns the exact raw Markdown UTF-8 text in `utf8Range`, or `nil` when empty or out of bounds.
    public static func formatMarkdown(in buffer: UTF8GapBuffer, utf8Range: UTF8ByteRange) -> String? {
        guard !utf8Range.isEmpty, utf8Range.upperBound.rawValue <= buffer.byteCount else {
            return nil
        }
        return buffer.string(in: utf8Range)
    }

    /// Returns the exact raw Markdown UTF-8 text in `utf8Range`, or `nil` when empty or out of bounds.
    public static func formatMarkdown(in engine: DualGrammarEngine, utf8Range: UTF8ByteRange) -> String? {
        formatMarkdown(in: engine.buffer, utf8Range: utf8Range)
    }

    /// Returns the exact raw Markdown text for `utf16Range`, or `nil` when empty, invalid, or out of bounds. Only a damaged
    /// byte becomes `\u{FFFD}`.
    public static func formatMarkdown(
        in engine: DualGrammarEngine,
        utf16Range: UTF16Range,
        hasDamagedBytes: Bool = false
    ) -> String? {
        guard !utf16Range.isEmpty,
              let utf8Range = engine.bridge.utf8Range(for: utf16Range, in: engine.buffer),
              let text = formatMarkdown(in: engine.buffer, utf8Range: utf8Range)
        else {
            return nil
        }
        return hasDamagedBytes ? DamagedByte.replaced(in: text) : text
    }

    /// Renders `utf8Range` from parsed syntax trees into HTML, RTF, and stripped plain-text fallback payloads.
    public static func formatRenderedRichText(
        in engine: DualGrammarEngine,
        utf8Range: UTF8ByteRange
    ) -> RenderedRichTextPayload? {
        guard !utf8Range.isEmpty, utf8Range.upperBound.rawValue <= engine.buffer.byteCount else {
            return nil
        }
        let document = MarkdownRichTextExtractor.extract(from: engine, utf8Range: utf8Range)
        return RenderedRichTextPayload(
            html: HTMLRenderer.render(document),
            rtf: RTFRenderer.render(document),
            plainText: PlainTextRenderer.render(document)
        )
    }

    /// Renders `utf16Range` from parsed syntax trees into HTML, RTF, and stripped plain-text fallback payloads.
    public static func formatRenderedRichText(
        in engine: DualGrammarEngine,
        utf16Range: UTF16Range,
        hasDamagedBytes: Bool = false
    ) -> RenderedRichTextPayload? {
        guard !utf16Range.isEmpty,
              let utf8Range = engine.bridge.utf8Range(for: utf16Range, in: engine.buffer)
        else {
            return nil
        }
        guard hasDamagedBytes else {
            return formatRenderedRichText(in: engine, utf8Range: utf8Range)
        }
        // An address is written in escapes and can come from a definition anywhere in the text. So all of the text is
        // cleaned and read again.
        func clean(from start: UTF8ByteOffset, to end: UTF8ByteOffset) -> String {
            let range = UTF8ByteRange(lowerBound: start, upperBound: end)
            return DamagedByte.replaced(in: range.flatMap(engine.buffer.string(in:)) ?? "")
        }
        let before = clean(from: .zero, to: utf8Range.lowerBound)
        let selected = clean(from: utf8Range.lowerBound, to: utf8Range.upperBound)
        let after = clean(from: utf8Range.upperBound, to: engine.buffer.fullRange.upperBound)
        return UTF8ByteOffset(exact: before.utf8.count)
            .flatMap { UTF8ByteRange(location: $0, length: selected.utf8.count) }
            .flatMap { formatRenderedRichText(in: DualGrammarEngine(before + selected + after), utf8Range: $0) }
    }

    /// Formats `path#github-anchor` (or `path` alone when above all headings or under an empty-slug heading).
    public static func formatPathAndHeadingReference(
        location: ClipboardDocumentLocation,
        caretUTF8Offset: UTF8ByteOffset,
        in engine: DualGrammarEngine
    ) -> String {
        let symbols = DocumentSymbolExtractor.extract(from: engine)
        return formatPathAndHeadingReference(
            location: location,
            caretUTF8Offset: caretUTF8Offset,
            symbols: symbols
        )
    }

    /// Formats `path#github-anchor` for `caretUTF16Offset`, returning `nil` if `caretUTF16Offset` is invalid.
    public static func formatPathAndHeadingReference(
        location: ClipboardDocumentLocation,
        caretUTF16Offset: UTF16CodeUnitOffset,
        in engine: DualGrammarEngine
    ) -> String? {
        guard let caretUTF8Offset = engine.bridge.utf8Offset(for: caretUTF16Offset, in: engine.buffer) else {
            return nil
        }
        return formatPathAndHeadingReference(
            location: location,
            caretUTF8Offset: caretUTF8Offset,
            in: engine
        )
    }

    /// Formats `path#github-anchor` using pre-extracted `symbols` for `caretUTF8Offset`.
    public static func formatPathAndHeadingReference(
        location: ClipboardDocumentLocation,
        caretUTF8Offset: UTF8ByteOffset,
        symbols: [DocumentSymbol]
    ) -> String {
        let path = location.displayPath
        if let activeHeading = symbols.last(where: { $0.utf8Range.lowerBound <= caretUTF8Offset }),
           !activeHeading.slug.isEmpty
        {
            return "\(path)#\(activeHeading.slug)"
        }
        return path
    }

    /// Resolves `fileURL` against `worktreeRootURL` and formats the path-and-heading reference at `caretUTF8Offset`.
    public static func formatPathAndHeadingReference(
        fileURL: URL,
        worktreeRootURL: URL?,
        caretUTF8Offset: UTF8ByteOffset,
        in engine: DualGrammarEngine
    ) -> String {
        let location = ClipboardDocumentLocation.resolve(fileURL: fileURL, worktreeRootURL: worktreeRootURL)
        return formatPathAndHeadingReference(
            location: location,
            caretUTF8Offset: caretUTF8Offset,
            in: engine
        )
    }

    /// Resolves `fileURL` against `worktreeRootURL` and formats the path-and-heading reference at `caretUTF16Offset`.
    public static func formatPathAndHeadingReference(
        fileURL: URL,
        worktreeRootURL: URL?,
        caretUTF16Offset: UTF16CodeUnitOffset,
        in engine: DualGrammarEngine
    ) -> String? {
        let location = ClipboardDocumentLocation.resolve(fileURL: fileURL, worktreeRootURL: worktreeRootURL)
        return formatPathAndHeadingReference(
            location: location,
            caretUTF16Offset: caretUTF16Offset,
            in: engine
        )
    }
}
