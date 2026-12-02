import Foundation
import AVFoundation
import CoreGraphics
import CoreText
import QuartzCore

struct SRTEntry {
    let startSeconds: Double
    let endSeconds: Double
    let text: String
}

func parseSRTTimestamp(_ ts: String) -> Double {
    let clean = ts.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
    let parts = clean.split(separator: ":")
    guard parts.count == 3,
          let h = Double(parts[0]),
          let m = Double(parts[1]),
          let s = Double(parts[2]) else { return 0 }
    return h * 3600.0 + m * 60.0 + s
}

func loadSRT(path: String) -> [SRTEntry] {
    guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
    let blocks = normalized.components(separatedBy: "\n\n")
    var entries: [SRTEntry] = []
    for block in blocks {
        let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.count >= 3 else { continue }
        let timeLine = lines[1]
        let times = timeLine.components(separatedBy: "-->")
        guard times.count == 2 else { continue }
        let start = parseSRTTimestamp(times[0])
        let end = parseSRTTimestamp(times[1])
        let text = lines[2...].joined(separator: "\n")
        entries.append(SRTEntry(startSeconds: start, endSeconds: end, text: text))
    }
    return entries
}

func exportEpisode(name: String, clipPaths: [String], subtitles: [SRTEntry], outputPath: String) async throws {
    let composition = AVMutableComposition()
    guard let compVideoTrack = composition.addMutableTrack(
        withMediaType: .video,
        preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
        throw NSError(domain: "Export", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create video track"])
    }

    let renderSize = CGSize(width: 1080, height: 1920)
    var instructions: [AVMutableVideoCompositionInstruction] = []
    var cursor = CMTime.zero

    for clipPath in clipPaths {
        let url = URL(fileURLWithPath: clipPath)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let srcTrack = tracks.first else { continue }

        let duration = try await asset.load(.duration)
        let naturalSize = try await srcTrack.load(.naturalSize)
        let preferredTransform = try await srcTrack.load(.preferredTransform)

        let timeRange = CMTimeRange(start: .zero, duration: duration)
        try compVideoTrack.insertTimeRange(timeRange, of: srcTrack, at: cursor)

        // Compute effective display size after preferredTransform
        let transformedRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let displayWidth = abs(transformedRect.width)
        let displayHeight = abs(transformedRect.height)

        let scaleX = renderSize.width / displayWidth
        let scaleY = renderSize.height / displayHeight
        let scale = max(scaleX, scaleY)

        let scaledW = displayWidth * scale
        let scaledH = displayHeight * scale
        let tx = (renderSize.width - scaledW) / 2.0
        let ty = (renderSize.height - scaledH) / 2.0

        // Normalize origin of transformedRect to (0,0), then scale and center-crop
        let normalize = CGAffineTransform(translationX: -transformedRect.origin.x, y: -transformedRect.origin.y)
        let finalTransform = preferredTransform
            .concatenating(normalize)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: tx, y: ty))

        let layerInst = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideoTrack)
        layerInst.setTransform(finalTransform, at: cursor)

        let inst = AVMutableVideoCompositionInstruction()
        inst.timeRange = CMTimeRange(start: cursor, duration: duration)
        inst.layerInstructions = [layerInst]
        instructions.append(inst)

        cursor = CMTimeAdd(cursor, duration)
    }

    let videoComp = AVMutableVideoComposition()
    videoComp.renderSize = renderSize
    videoComp.frameDuration = CMTime(value: 1, timescale: 30)
    videoComp.instructions = instructions

    // CoreAnimation subtitle overlay
    let parentLayer = CALayer()
    parentLayer.frame = CGRect(origin: .zero, size: renderSize)
    parentLayer.isGeometryFlipped = true

    let videoLayer = CALayer()
    videoLayer.frame = CGRect(origin: .zero, size: renderSize)
    parentLayer.addSublayer(videoLayer)

    for sub in subtitles {
        let dur = max(0.2, sub.endSeconds - sub.startSeconds)

        let bgLayer = CALayer()
        bgLayer.frame = CGRect(x: 60, y: 1520, width: 960, height: 180)
        bgLayer.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 0.68)
        bgLayer.cornerRadius = 18
        bgLayer.opacity = 0.0

        let textLayer = CATextLayer()
        textLayer.frame = CGRect(x: 24, y: 20, width: 912, height: 140)
        textLayer.string = sub.text
        textLayer.font = CTFontCreateWithName("GeezaPro-Bold" as CFString, 40, nil)
        textLayer.fontSize = 40
        textLayer.foregroundColor = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        textLayer.alignmentMode = .center
        textLayer.isWrapped = true
        textLayer.contentsScale = 2.0
        bgLayer.addSublayer(textLayer)

        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = [0.0, 1.0, 1.0, 0.0]
        anim.keyTimes = [0.0, 0.05, 0.95, 1.0]
        anim.beginTime = AVCoreAnimationBeginTimeAtZero + sub.startSeconds
        anim.duration = dur
        anim.isRemovedOnCompletion = false
        anim.fillMode = .forwards
        bgLayer.add(anim, forKey: "subOpacity")

        parentLayer.addSublayer(bgLayer)
    }

    videoComp.animationTool = AVVideoCompositionCoreAnimationTool(
        postProcessingAsVideoLayer: videoLayer,
        in: parentLayer
    )

    let outURL = URL(fileURLWithPath: outputPath)
    try? FileManager.default.removeItem(at: outURL)

    guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
        throw NSError(domain: "Export", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot create AVAssetExportSession"])
    }
    exporter.outputURL = outURL
    exporter.outputFileType = .mp4
    exporter.videoComposition = videoComp
    exporter.shouldOptimizeForNetworkUse = true

    print("Exporting \(name) (\(clipPaths.count) clips, \(subtitles.count) subtitles) -> \(outputPath)...")
    try await exporter.export(to: outURL, as: .mp4)
    print("DONE: \(outputPath)")
}

func sortedMP4s(in dir: String) -> [String] {
    guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
    return items.filter { $0.hasSuffix(".mp4") }.sorted().map { "\(dir)/\($0)" }
}

func offsetSRT(_ entries: [SRTEntry], by offset: Double) -> [SRTEntry] {
    return entries.map { SRTEntry(startSeconds: $0.startSeconds + offset, endSeconds: $0.endSeconds + offset, text: $0.text) }
}

func totalDuration(of paths: [String]) async -> Double {
    var total = 0.0
    for p in paths {
        let asset = AVURLAsset(url: URL(fileURLWithPath: p))
        if let d = try? await asset.load(.duration) {
            total += CMTimeGetSeconds(d)
        }
    }
    return total
}

@main
struct Runner {
    static func main() async {
        let root = "/Users/informationtechnology/Downloads/SOP/RAJU_SAHIB_ARABIC_ADAPTATION"
        let clipsRoot = "\(root)/11_GENERATED_VIDEO_CLIPS"
        let subRoot = "\(root)/14_SUBTITLES"
        let outRoot = "\(root)/15_FINAL_EPISODES"

        let teaserClips = sortedMP4s(in: "\(clipsRoot)/TEASER")
        let p1Clips = sortedMP4s(in: "\(clipsRoot)/PART_01")
        let p2Clips = sortedMP4s(in: "\(clipsRoot)/PART_02")
        let p3Clips = sortedMP4s(in: "\(clipsRoot)/PART_03")

        let teaserSubs = loadSRT(path: "\(subRoot)/TEASER.srt")
        let p1Subs = loadSRT(path: "\(subRoot)/PART_01.srt")
        let p2Subs = loadSRT(path: "\(subRoot)/PART_02.srt")
        let p3Subs = loadSRT(path: "\(subRoot)/PART_03.srt")

        do {
            try await exportEpisode(name: "TEASER", clipPaths: teaserClips, subtitles: teaserSubs, outputPath: "\(outRoot)/RAJU_SAHIB_ARABIC_TEASER_1080x1920.mp4")
            try await exportEpisode(name: "PART_01", clipPaths: p1Clips, subtitles: p1Subs, outputPath: "\(outRoot)/RAJU_SAHIB_ARABIC_PART_01_1080x1920.mp4")
            try await exportEpisode(name: "PART_02", clipPaths: p2Clips, subtitles: p2Subs, outputPath: "\(outRoot)/RAJU_SAHIB_ARABIC_PART_02_1080x1920.mp4")
            try await exportEpisode(name: "PART_03", clipPaths: p3Clips, subtitles: p3Subs, outputPath: "\(outRoot)/RAJU_SAHIB_ARABIC_PART_03_1080x1920.mp4")

            // Full Feature Master Cut (all 36 clips)
            let d0 = await totalDuration(of: teaserClips)
            let d1 = await totalDuration(of: p1Clips)
            let d2 = await totalDuration(of: p2Clips)
            let fullClips = teaserClips + p1Clips + p2Clips + p3Clips
            let fullSubs = teaserSubs
                + offsetSRT(p1Subs, by: d0)
                + offsetSRT(p2Subs, by: d0 + d1)
                + offsetSRT(p3Subs, by: d0 + d1 + d2)

            try await exportEpisode(name: "FULL_FEATURE", clipPaths: fullClips, subtitles: fullSubs, outputPath: "\(outRoot)/RAJU_SAHIB_ARABIC_FULL_FEATURE_1080x1920.mp4")
        } catch {
            fputs("ERROR: \(error)\n", stderr)
            exit(1)
        }
    }
}
