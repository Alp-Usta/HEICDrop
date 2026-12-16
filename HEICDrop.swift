// HEICDrop — drop photos or videos on the menu bar icon.
//  • Images (HEIC, PNG, WebP, AVIF, TIFF…) → JPEG, optionally shrunk for Claude
//  • Videos → H.264 MP4 under a size limit (Discord-friendly)
// The result is copied to the clipboard. Idle = no timers, no polling.
import Cocoa
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import ServiceManagement

enum Prefs {
    static let trashOriginal = "trashOriginal"
    static let stripLocation = "stripLocation"
    static let shrinkPixels  = "shrinkPixels"     // 0 = off
    static let videoLimitMB  = "videoLimitMB"
    static let quality = 0.85
    static let shrinkChoices: [(Int, String)] = [
        (0, "Off (full size)"),
        (2576, "2576 px — Claude's full detail"),
        (1568, "1568 px — about half the tokens"),
    ]
    static let videoChoices = [10, 20, 50, 100]
}

func uniqueURL(in dir: URL, base: String, ext: String) -> URL {
    var url = dir.appendingPathComponent("\(base).\(ext)")
    var n = 2
    while FileManager.default.fileExists(atPath: url.path) {
        url = dir.appendingPathComponent("\(base)-\(n).\(ext)"); n += 1
    }
    return url
}

func isVideo(_ u: URL) -> Bool {
    UTType(filenameExtension: u.pathExtension)?.conforms(to: .movie) == true
}

// MARK: - Images
func convertToJPEG(_ src: URL, into dir: URL, stripLocation: Bool, maxPixels: Int) -> URL? {
    guard let source = CGImageSourceCreateWithURL(src as CFURL, nil),
          CGImageSourceGetCount(source) > 0 else { return nil }
    let out = uniqueURL(in: dir, base: src.deletingPathExtension().lastPathComponent, ext: "jpg")
    guard let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }

    if maxPixels > 0 {
        // Downscale (never upscales) and bake the rotation into the pixels.
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
        var props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        props.removeValue(forKey: kCGImagePropertyPixelWidth)
        props.removeValue(forKey: kCGImagePropertyPixelHeight)
        if stripLocation { props.removeValue(forKey: kCGImagePropertyGPSDictionary) }
        props[kCGImageDestinationLossyCompressionQuality] = Prefs.quality
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
    } else {
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: Prefs.quality]
        if stripLocation { props[kCGImagePropertyGPSDictionary] = kCFNull as Any }   // kCFNull removes the GPS block
        CGImageDestinationAddImageFromSource(dest, source, 0, props as CFDictionary) // keeps orientation + colour profile
    }
    return CGImageDestinationFinalize(dest) ? out : nil
}

// MARK: - Video
final class Flag: @unchecked Sendable { var done = false }

/// Re-encodes a video to H.264/AAC MP4 with a bitrate chosen to land under `targetBytes`.
final class VideoCompressor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "heicdrop.video")

    func compress(_ src: URL, to out: URL, targetBytes: Int64, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async { self.run(src, out, targetBytes, completion) }
    }

    private func run(_ src: URL, _ out: URL, _ targetBytes: Int64, _ completion: @escaping @Sendable (Bool) -> Void) {
        let asset = AVURLAsset(url: src)
        guard let vTrack = asset.tracks(withMediaType: .video).first else { completion(false); return }
        let aTrack = asset.tracks(withMediaType: .audio).first
        let duration = max(CMTimeGetSeconds(asset.duration), 0.5)

        let audioBitrate = aTrack == nil ? 0 : 96_000
        var videoBitrate = Int(Double(targetBytes) * 8 * 0.9 / duration) - audioBitrate   // 10% headroom for the container
        videoBitrate = min(max(videoBitrate, 150_000), 8_000_000)
        let maxEdge: CGFloat = videoBitrate < 1_500_000 ? 1280 : 1920
        let natural = vTrack.naturalSize
        let scale = min(1, maxEdge / max(natural.width, natural.height))
        func even(_ v: CGFloat) -> Int { max(2, Int((v * scale / 2).rounded()) * 2) }

        do {
            let reader = try AVAssetReader(asset: asset)
            let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true

            let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            vOut.alwaysCopiesSampleData = false
            reader.add(vOut)
            let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: even(natural.width),
                AVVideoHeightKey: even(natural.height),
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: videoBitrate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoMaxKeyFrameIntervalDurationKey: 2,
                ],
            ])
            vIn.expectsMediaDataInRealTime = false
            vIn.transform = vTrack.preferredTransform      // keeps portrait videos upright
            writer.add(vIn)
            var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(vOut, vIn)]

            if let a = aTrack {
                var channels = 2
                if let fd = a.formatDescriptions.first,
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd as! CMAudioFormatDescription) {
                    channels = min(2, max(1, Int(asbd.pointee.mChannelsPerFrame)))
                }
                let aOut = AVAssetReaderTrackOutput(track: a, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVNumberOfChannelsKey: channels,
                    AVSampleRateKey: 44_100,
                ])
                reader.add(aOut)
                let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: channels,
                    AVSampleRateKey: 44_100,
                    AVEncoderBitRateKey: audioBitrate,
                ])
                aIn.expectsMediaDataInRealTime = false
                writer.add(aIn)
                pairs.append((aOut, aIn))
            }

            guard reader.startReading(), writer.startWriting() else { completion(false); return }
            writer.startSession(atSourceTime: .zero)

            let group = DispatchGroup()
            for (output, input) in pairs {
                group.enter()
                let flag = Flag()
                input.requestMediaDataWhenReady(on: DispatchQueue(label: "heicdrop.track")) {
                    while input.isReadyForMoreMediaData && !flag.done {
                        if let buf = output.copyNextSampleBuffer(), input.append(buf) { continue }
                        flag.done = true
                        input.markAsFinished()
                        group.leave()
                    }
                }
            }
            group.notify(queue: queue) {
                if reader.status == .failed || writer.status == .failed {
                    writer.cancelWriting(); completion(false); return
                }
                writer.finishWriting { completion(writer.status == .completed) }
            }
        } catch {
            completion(false)
        }
    }
}

// MARK: - App
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSDraggingDestination, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("HEICDrop", isDirectory: true)
    private let compressor = VideoCompressor()
    private var busy = false
    private var flashGen = 0

    private let lastItem = NSMenuItem(title: "Drop photos or videos on this icon", action: nil, keyEquivalent: "")
    private let shrinkMenu = NSMenu()
    private let videoMenu = NSMenu()
    private let trashItem = NSMenuItem(title: "Move Original Images to Trash", action: #selector(AppDelegate.toggleTrash), keyEquivalent: "")
    private let gpsItem = NSMenuItem(title: "Remove Location Data", action: #selector(AppDelegate.toggleGPS), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at Login", action: #selector(AppDelegate.toggleLogin), keyEquivalent: "")

    func applicationDidFinishLaunching(_ n: Notification) {
        UserDefaults.standard.register(defaults: [
            Prefs.trashOriginal: true, Prefs.stripLocation: true, Prefs.shrinkPixels: 0, Prefs.videoLimitMB: 20,
        ])
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon("photo.on.rectangle")

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(lastItem)
        menu.addItem(.separator())
        for (px, title) in Prefs.shrinkChoices {
            let i = NSMenuItem(title: title, action: #selector(AppDelegate.pickShrink(_:)), keyEquivalent: "")
            i.tag = px; i.target = self; shrinkMenu.addItem(i)
        }
        let shrink = NSMenuItem(title: "Shrink Images", action: nil, keyEquivalent: "")
        shrink.submenu = shrinkMenu
        menu.addItem(shrink)
        for mb in Prefs.videoChoices {
            let i = NSMenuItem(title: "\(mb) MB" + (mb == 20 ? " — Discord free" : mb == 50 ? " — Nitro Basic" : ""),
                               action: #selector(AppDelegate.pickVideo(_:)), keyEquivalent: "")
            i.tag = mb; i.target = self; videoMenu.addItem(i)
        }
        let video = NSMenuItem(title: "Video Size Limit", action: nil, keyEquivalent: "")
        video.submenu = videoMenu
        menu.addItem(video)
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
        guard !busy, !fileURLs(sender).isEmpty else { return [] }
        setIcon("photo.fill.on.rectangle.fill"); return .copy
    }
    func draggingExited(_ sender: NSDraggingInfo?) { if !busy { setIcon("photo.on.rectangle") } }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        guard !busy, !urls.isEmpty else { return false }
        handle(urls)
        return true
    }

    // MARK: Pipeline
    private func handle(_ urls: [URL]) {
        clearWorkDir()   // previous results are no longer needed
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let d = UserDefaults.standard
        let videos = urls.filter(isVideo)
        let images = urls.filter { !isVideo($0) }

        var outs: [URL] = [], trash: [URL] = []
        for u in images {
            if let o = convertToJPEG(u, into: workDir, stripLocation: d.bool(forKey: Prefs.stripLocation),
                                     maxPixels: d.integer(forKey: Prefs.shrinkPixels)) {
                outs.append(o)
                if !["jpg", "jpeg"].contains(u.pathExtension.lowercased()) { trash.append(u) }
            }
        }
        if videos.isEmpty { finish(outs, trash, total: urls.count); return }
        busy = true
        setIcon("hourglass")
        lastItem.title = "Compressing video…"
        compressNext(videos[...], outs: outs, trash: trash, total: urls.count)
    }

    private func compressNext(_ rest: ArraySlice<URL>, outs: [URL], trash: [URL], total: Int) {
        guard let v = rest.first else { busy = false; finish(outs, trash, total: total); return }
        let limit = Int64(UserDefaults.standard.integer(forKey: Prefs.videoLimitMB)) * 1_000_000
        let size = Int64((try? v.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        if size > 0 && size <= limit && v.pathExtension.lowercased() == "mp4" {
            compressNext(rest.dropFirst(), outs: outs + [v], trash: trash, total: total)   // already small enough
            return
        }
        let out = uniqueURL(in: workDir, base: v.deletingPathExtension().lastPathComponent, ext: "mp4")
        compressor.compress(v, to: out, targetBytes: limit) { ok in
            DispatchQueue.main.async { [weak self] in
                self?.compressNext(rest.dropFirst(), outs: ok ? outs + [out] : outs, trash: trash, total: total)
            }
        }
    }

    private func finish(_ outs: [URL], _ trash: [URL], total: Int) {
        guard !outs.isEmpty else { flash("exclamationmark.triangle", "Couldn't convert that"); return }
        let pb = NSPasteboard.general
        pb.clearContents()
        var items: [NSPasteboardItem] = []
        for o in outs {
            let it = NSPasteboardItem()
            it.setString(o.absoluteString, forType: .fileURL)          // paste as a file (Finder, Discord, uploads)
            if o.pathExtension == "jpg" {
                if let d = try? Data(contentsOf: o) { it.setData(d, forType: NSPasteboard.PasteboardType("public.jpeg")) }
                if outs.count == 1, let t = NSImage(contentsOf: o)?.tiffRepresentation {
                    it.setData(t, forType: .tiff)                       // paste as an image (Slack, Notes, browsers)
                }
            }
            items.append(it)
        }
        pb.writeObjects(items)

        if UserDefaults.standard.bool(forKey: Prefs.trashOriginal) {
            for u in trash { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
        }
        let imgs = outs.filter { $0.pathExtension == "jpg" }.count, vids = outs.count - imgs
        var parts: [String] = []
        if imgs > 0 { parts.append("\(imgs) image\(imgs == 1 ? "" : "s")") }
        if vids > 0 { parts.append("\(vids) video\(vids == 1 ? "" : "s")") }
        let skipped = total - outs.count
        flash("checkmark.circle.fill", "Copied " + parts.joined(separator: " + ") + (skipped > 0 ? " · \(skipped) skipped" : ""))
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
            guard let self, self.flashGen == gen, !self.busy else { return }
            self.setIcon("photo.on.rectangle")
        }
    }
    func menuWillOpen(_ menu: NSMenu) {
        let d = UserDefaults.standard
        for i in shrinkMenu.items { i.state = i.tag == d.integer(forKey: Prefs.shrinkPixels) ? .on : .off }
        for i in videoMenu.items { i.state = i.tag == d.integer(forKey: Prefs.videoLimitMB) ? .on : .off }
        trashItem.state = d.bool(forKey: Prefs.trashOriginal) ? .on : .off
        gpsItem.state = d.bool(forKey: Prefs.stripLocation) ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
    @objc private func pickShrink(_ sender: NSMenuItem) { UserDefaults.standard.set(sender.tag, forKey: Prefs.shrinkPixels) }
    @objc private func pickVideo(_ sender: NSMenuItem) { UserDefaults.standard.set(sender.tag, forKey: Prefs.videoLimitMB) }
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
