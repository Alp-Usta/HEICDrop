// HEICDrop — drop photos on the menu bar icon: converts to JPEG, copies to clipboard,
// moves the original to the Trash. Idle = no timers, no polling.
import Cocoa
import ImageIO
import ServiceManagement

enum Prefs {
    static let trashOriginal = "trashOriginal"
    static let stripLocation = "stripLocation"
    static let quality = 0.85
}

// Converts any image ImageIO can read (HEIC, HEIF, PNG, TIFF, WebP, AVIF…) to JPEG.
func convertToJPEG(_ src: URL, into dir: URL, stripLocation: Bool) -> URL? {
    guard let source = CGImageSourceCreateWithURL(src as CFURL, nil),
          CGImageSourceGetCount(source) > 0 else { return nil }
    var out = dir.appendingPathComponent(src.deletingPathExtension().lastPathComponent + ".jpg")
    var n = 2
    while FileManager.default.fileExists(atPath: out.path) {
        out = dir.appendingPathComponent(src.deletingPathExtension().lastPathComponent + "-\(n).jpg"); n += 1
    }
    guard let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
    var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: Prefs.quality]
    if stripLocation { props[kCGImagePropertyGPSDictionary] = kCFNull as Any }   // kCFNull removes the GPS block
    CGImageDestinationAddImageFromSource(dest, source, 0, props as CFDictionary)   // keeps orientation + colour profile
    return CGImageDestinationFinalize(dest) ? out : nil
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSDraggingDestination, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("HEICDrop", isDirectory: true)
    private let lastItem = NSMenuItem(title: "Drop photos on this icon", action: nil, keyEquivalent: "")
    private let trashItem = NSMenuItem(title: "Move Originals to Trash", action: #selector(AppDelegate.toggleTrash), keyEquivalent: "")
    private let gpsItem = NSMenuItem(title: "Remove Location Data", action: #selector(AppDelegate.toggleGPS), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at Login", action: #selector(AppDelegate.toggleLogin), keyEquivalent: "")
    private var flashGen = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        UserDefaults.standard.register(defaults: [Prefs.trashOriginal: true, Prefs.stripLocation: true])
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon("photo.on.rectangle")

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(lastItem)
        menu.addItem(.separator())
        for i in [trashItem, gpsItem, loginItem] { i.target = self; menu.addItem(i) }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit HEICDrop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // The status button's window forwards drag events to its delegate.
        if let w = statusItem.button?.window {
            w.registerForDraggedTypes([.fileURL])
            w.delegate = self
        }
        clearWorkDir()
    }

    func applicationWillTerminate(_ n: Notification) { clearWorkDir() }

    // MARK: Drag & drop
    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !fileURLs(sender).isEmpty else { return [] }
        setIcon("photo.fill.on.rectangle.fill"); return .copy
    }
    func draggingExited(_ sender: NSDraggingInfo?) { setIcon("photo.on.rectangle") }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        convert(urls)
        return true
    }

    // MARK: Convert → clipboard → trash
    private func convert(_ urls: [URL]) {
        clearWorkDir()   // previous JPEGs are no longer needed
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let strip = UserDefaults.standard.bool(forKey: Prefs.stripLocation)
        var outs: [URL] = [], done: [URL] = []
        for u in urls {
            if let o = convertToJPEG(u, into: workDir, stripLocation: strip) { outs.append(o); done.append(u) }
        }
        guard !outs.isEmpty else { flash("exclamationmark.triangle", "Couldn't convert that file"); return }

        let pb = NSPasteboard.general
        pb.clearContents()
        var items: [NSPasteboardItem] = []
        for o in outs {
            let it = NSPasteboardItem()
            it.setString(o.absoluteString, forType: .fileURL)          // paste as a file (Finder, Messages, uploads)
            if let d = try? Data(contentsOf: o) { it.setData(d, forType: NSPasteboard.PasteboardType("public.jpeg")) }
            if outs.count == 1, let t = NSImage(contentsOf: o)?.tiffRepresentation {
                it.setData(t, forType: .tiff)                           // paste as an image (Slack, Notes, browsers)
            }
            items.append(it)
        }
        pb.writeObjects(items)

        if UserDefaults.standard.bool(forKey: Prefs.trashOriginal) {
            for u in done where u.pathExtension.lowercased() != "jpg" && u.pathExtension.lowercased() != "jpeg" {
                try? FileManager.default.trashItem(at: u, resultingItemURL: nil)
            }
        }
        let skipped = urls.count - outs.count
        flash("checkmark.circle.fill",
              "Copied \(outs.count) JPEG\(outs.count == 1 ? "" : "s")" + (skipped > 0 ? " · \(skipped) skipped" : ""))
    }

    private func clearWorkDir() { try? FileManager.default.removeItem(at: workDir) }

    // MARK: UI
    private func setIcon(_ symbol: String) {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "HEICDrop")
        img?.isTemplate = true
        statusItem.button?.image = img
    }
    private func flash(_ symbol: String, _ message: String) {
        setIcon(symbol)
        lastItem.title = message
        flashGen += 1
        let gen = flashGen
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.flashGen == gen else { return }
            self.setIcon("photo.on.rectangle")
        }
    }
    func menuWillOpen(_ menu: NSMenu) {
        trashItem.state = UserDefaults.standard.bool(forKey: Prefs.trashOriginal) ? .on : .off
        gpsItem.state = UserDefaults.standard.bool(forKey: Prefs.stripLocation) ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
    @objc private func toggleTrash() { UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: Prefs.trashOriginal), forKey: Prefs.trashOriginal) }
    @objc private func toggleGPS() { UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: Prefs.stripLocation), forKey: Prefs.stripLocation) }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSSound.beep() }
    }
}

@main
struct HEICDropMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
