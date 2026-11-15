// Standalone test harness for ClipboardMonitor's image reading (XCTest needs
// Xcode, which this machine doesn't have). Run with:
//   cat Relay/Models/ContentType.swift Relay/Models/ClipboardItem.swift \
//       Relay/Models/ContextStack.swift Relay/Services/ContentClassifier.swift \
//       Relay/Services/ClipboardMonitor.swift RelayTests/clipboard-image-harness.swift \
//       > /tmp/cbi-test.swift && swift /tmp/cbi-test.swift
// Exits non-zero on failure.
//
// Reproduces copied images landing as TIFF bytes in a `.png` file: the
// monitor read public.tiff before public.png and wrote whatever it got to
// `<uuid>.png`. Apps that copy an image put TIFF on the pasteboard (often
// next to PNG), so the prompt pointed LLM tools at a file whose extension
// lied about its contents, in a format most of them can't read, at several
// times the size. Saved images must be real PNGs.

import AppKit
import Combine

@MainActor
final class AppState {
    var isMonitoring = false
    var lastWrittenChangeCount: Int?
    let stack = ContextStack()
    func addItem(_ item: ClipboardItem) { stack.add(item) }
}

var failures = 0
func expect(_ name: String, _ got: Bool) {
    if got {
        print("PASS  \(name)")
    } else {
        print("FAIL  \(name)")
        failures += 1
    }
}

let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
func isPNG(_ data: Data?) -> Bool {
    guard let data else { return false }
    return Array(data.prefix(4)) == pngMagic
}

let image = NSImage(size: NSSize(width: 64, height: 40), flipped: false) { rect in
    NSColor.systemOrange.setFill()
    rect.fill()
    return true
}
let tiff = image.tiffRepresentation!
let png = NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!

func pasteboard(_ types: [(NSPasteboard.PasteboardType, Data)]) -> NSPasteboard {
    let pasteboard = NSPasteboard.withUniqueName()
    pasteboard.clearContents()
    let item = NSPasteboardItem()
    for (type, data) in types { item.setData(data, forType: type) }
    pasteboard.writeObjects([item])
    return pasteboard
}

let tiffOnly = ClipboardMonitor.readImage(from: pasteboard([(.tiff, tiff)]))
expect("TIFF-only copy is saved as PNG", isPNG(tiffOnly))

let both = ClipboardMonitor.readImage(from: pasteboard([(.tiff, tiff), (.png, png)]))
expect("TIFF + PNG copy keeps the app's own PNG", both == png)

let pngOnly = ClipboardMonitor.readImage(from: pasteboard([(.png, png)]))
expect("PNG-only copy is kept as is", pngOnly == png)

let text = ClipboardMonitor.readImage(from: pasteboard([(.string, Data("hi".utf8))]))
expect("text copy has no image", text == nil)

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll tests passed")
