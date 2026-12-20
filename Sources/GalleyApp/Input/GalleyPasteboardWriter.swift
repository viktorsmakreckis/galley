import AppKit
import Foundation
import GalleyCore

@MainActor
public struct GalleyPasteboardSnapshot {
    private let itemsData: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    public static func capture(from pasteboard: NSPasteboard = .general) -> GalleyPasteboardSnapshot {
        let captured: [[(type: NSPasteboard.PasteboardType, data: Data)]] = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                guard let data = item.data(forType: type) else {
                    return nil
                }
                return (type: type, data: data)
            }
        }
        return GalleyPasteboardSnapshot(itemsData: captured)
    }

    public func restore(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let restoredItems: [NSPasteboardItem] = itemsData.compactMap { entries in
            guard !entries.isEmpty else {
                return nil
            }
            let item = NSPasteboardItem()
            for entry in entries {
                item.setData(entry.data, forType: entry.type)
            }
            return item
        }
        if !restoredItems.isEmpty {
            _ = pasteboard.writeObjects(restoredItems)
        }
    }
}

@MainActor
public enum GalleyPasteboardWriter {
    @discardableResult
    public static func writeMarkdown(
        _ markdown: String,
        to pasteboard: NSPasteboard = .general
    ) -> Bool {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(markdown, forType: .string)
        return pasteboard.writeObjects([item])
    }

    @discardableResult
    public static func writeRenderedRichText(
        _ payload: RenderedRichTextPayload,
        to pasteboard: NSPasteboard = .general
    ) -> Bool {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(payload.htmlData, forType: .html)
        item.setData(payload.rtfData, forType: .rtf)
        item.setString(payload.plainText, forType: .string)
        return pasteboard.writeObjects([item])
    }

    @discardableResult
    public static func writePathAndHeadingReference(
        _ reference: String,
        to pasteboard: NSPasteboard = .general
    ) -> Bool {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(reference, forType: .string)
        return pasteboard.writeObjects([item])
    }
}
