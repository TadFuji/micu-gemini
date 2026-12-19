// SPDX-License-Identifier: MIT
import AppKit
import InputMethodKit

@MainActor
public enum PaletteInsertion {
    /// A palette proxy can return {NSNotFound, NSNotFound} when there is no marked text.
    public static func hasComposition(_ range: NSRange) -> Bool {
        range.location != NSNotFound && range.length > 0
    }

    /// IMK can provide a proxy which implements the palette selector without declaring
    /// protocol conformance. Never send a client a selector it doesn't support.
    public static func insert(_ text: String, into client: NSObjectProtocol) -> Bool {
        guard !text.isEmpty else { return false }
        let insert = #selector(IMKUnicodeTextInput.insertText(_:))
        if client.responds(to: insert) {
            if let palette = client as? IMKUnicodeTextInput {
                palette.insertText(text)
            } else {
                _ = client.perform(insert, with: text)
            }
            return true
        }
        guard let receiver = client as? IMKTextInput,
              client.responds(to: #selector(IMKTextInput.insertText(_:replacementRange:))) else { return false }
        receiver.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return true
    }
}
