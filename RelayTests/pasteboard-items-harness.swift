// Standalone test harness for ClipboardMonitor.items(from:), the reader shared
// by clipboard capture and drops onto the menu bar icon (XCTest needs Xcode,
// which this machine doesn't have). Run with:
//   cat Relay/Models/ContentType.swift Relay/Models/ClipboardItem.swift \
//       Relay/Models/ContextStack.swift Relay/Services/ContentClassifier.swift \
//       Relay/Services/ClipboardMonitor.swift RelayTests/pasteboard-items-harness.swift \
//       > /tmp/pbi-test.swift && swift /tmp/pbi-test.swift
// Exits non-zero on failure.
//
// Reproduces drops only taking Finder files: the icon accepted file URLs
// alone, so an image dragged out of a browser, a selection of text, or a
// link was refused, though the same content copied to the clipboard lands
// fine. A drop must read the pasteboard the way a copy does.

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

func pasteboard(_ write: (NSPasteboard) -> Void) -> NSPasteboard {
    let pasteboard = NSPasteboard.withUniqueName()
    pasteboard.clearContents()
    write(pasteboard)
    return pasteboard
}

let text = ClipboardMonitor.items(from: pasteboard { $0.setString("let x = 1;\nlet y = 2;", forType: .string) })
expect("dragged text becomes one text item", text.count == 1 && text.first?.textContent == "let x = 1;\nlet y = 2;")

let link = ClipboardMonitor.items(from: pasteboard { $0.writeObjects([URL(string: "https://example.com/docs")! as NSURL]) })
expect("dragged web link becomes a URL item", link.count == 1 && link.first?.contentType == .url)

let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
    NSColor.systemBlue.setFill()
    rect.fill()
    return true
}
let dropped = ClipboardMonitor.items(from: pasteboard { $0.writeObjects([image]) })
let savedPath = dropped.first?.imagePath
let savedBytes = savedPath.flatMap { FileManager.default.contents(atPath: $0) }
expect("dragged image becomes an image item", dropped.count == 1 && dropped.first?.contentType == .image)
expect("dragged image is saved as PNG", savedBytes.map { Array($0.prefix(4)) == [0x89, 0x50, 0x4E, 0x47] } ?? false)

let fileURL = URL(fileURLWithPath: "/tmp/notes.txt")
let files = ClipboardMonitor.items(from: pasteboard { $0.writeObjects([fileURL as NSURL]) })
expect("dragged Finder file stays a file item", files.count == 1 && files.first?.contentType == .file)

let empty = ClipboardMonitor.items(from: pasteboard { _ in })
expect("empty pasteboard gives nothing", empty.isEmpty)

if let savedPath { try? FileManager.default.removeItem(atPath: savedPath) }

if failures > 0 {
    print("\n\(failures) failure(s)")
    exit(1)
}
print("\nAll tests passed")
