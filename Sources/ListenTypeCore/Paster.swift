import AppKit
import CoreGraphics

/// Pastes text into the frontmost application via clipboard + synthesized Cmd+V.
enum Paster {
    /// Returns false when Accessibility permission is missing.
    static func canPaste() -> Bool {
        AXIsProcessTrusted()
    }

    static func paste(_ text: String) {
        let pasteboard = NSPasteboard.general
        let previousItems = pasteboard.pasteboardItems?.map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { ($0, type) }
            }
        } ?? []
        let previousChangeCount = pasteboard.changeCount

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        else { return }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        usleep(20_000)
        keyUp.post(tap: .cghidEventTap)

        // Restore the user's clipboard after a short delay unless it changed meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard NSPasteboard.general.changeCount == previousChangeCount + 1 else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            for types in previousItems {
                let item = NSPasteboardItem()
                for (data, type) in types {
                    item.setData(data, forType: type)
                }
                pb.writeObjects([item])
            }
        }
    }
}
