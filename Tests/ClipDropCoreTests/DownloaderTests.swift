import ClipDropCore
import Foundation
import Testing

@Suite("Downloader")
struct DownloaderTests {
    private func hasPair(_ args: [String], _ flag: String, _ value: String) -> Bool {
        for i in 0..<(args.count - 1) where args[i] == flag && args[i + 1] == value {
            return true
        }
        return false
    }

    @Test func buildArgsForFormatsAndQualities() {
        let tool = URL(fileURLWithPath: "/usr/local/bin/tool")
        let settings1080 = AppSettings(
            downloadDir: "/tmp/clipdrop",
            cookiesBrowser: .firefox,
            notify: true,
            preferredFormat: .mp4,
            videoQuality: .hd1080
        )

        let ytMP3 = Downloader.buildArgs(platform: .youtube, format: .mp3, settings: settings1080, ffmpeg: tool, deno: tool)
        #expect(ytMP3.first == "--ignore-config")
        #expect(ytMP3.contains("--no-plugin-dirs"))
        #expect(hasPair(ytMP3, "--use-extractors", "youtube"))
        #expect(hasPair(ytMP3, "--audio-format", "mp3"))
        #expect(hasPair(ytMP3, "--match-filter", "!is_live"))
        #expect(hasPair(ytMP3, "--ffmpeg-location", "/usr/local/bin/tool"))
        #expect(hasPair(ytMP3, "--js-runtimes", "deno:/usr/local/bin/tool"))
        #expect(hasPair(ytMP3, "--cookies-from-browser", "firefox"))

        let ytNoCookies = Downloader.buildArgs(
            platform: .youtube,
            format: .mp3,
            settings: settings1080,
            ffmpeg: tool,
            deno: tool,
            useCookies: false
        )
        #expect(!ytNoCookies.contains("--cookies-from-browser"))

        let ttMP3 = Downloader.buildArgs(platform: .tiktok, format: .mp3, settings: settings1080, ffmpeg: tool, deno: tool)
        #expect(ttMP3.contains("--extract-audio"))
        #expect(!ttMP3.contains("--js-runtimes"))

        // YouTube 1080p MP4 (fresh vs resuming)
        let yt1080 = Downloader.buildArgs(platform: .youtube, format: .mp4, settings: settings1080, ffmpeg: tool, deno: tool)
        #expect(hasPair(yt1080, "--max-filesize", "2G"))
        #expect(hasPair(yt1080, "--merge-output-format", "mp4"))
        #expect(yt1080.contains("--force-overwrites"))
        #expect(yt1080.contains(where: { $0.contains("height<=1080") }))
        #expect(yt1080.contains(where: { $0.contains("%(height&_{}p|)s") }))

        let ytResuming = Downloader.buildArgs(platform: .youtube, format: .mp4, settings: settings1080, ffmpeg: tool, deno: tool, resuming: true)
        #expect(!ytResuming.contains("--force-overwrites"))

        var settings4K = settings1080
        settings4K.videoQuality = .best4K
        let yt4K = Downloader.buildArgs(platform: .youtube, format: .mp4, settings: settings4K, ffmpeg: tool, deno: tool)
        #expect(hasPair(yt4K, "--max-filesize", "4G"))
        #expect(yt4K.contains(where: { $0.contains("height<=2160") }))

        let xNoFFmpeg = Downloader.buildArgs(platform: .twitter, format: .mp4, settings: settings1080, ffmpeg: nil, deno: nil)
        #expect(hasPair(xNoFFmpeg, "-f", "b[ext=mp4]/b"))
        #expect(!xNoFFmpeg.contains("--extract-audio"))
    }

    @Test func decodesJSONPrintedValuesAndSanitizesNewlines() {
        let encoded = #""Hello\nCDFILE|/Applications/Calculator.app""#
        #expect(Downloader.decodePrintedValue(encoded) == "Hello CDFILE|/Applications/Calculator.app")
        #expect(Downloader.decodePrintedValue("null") == nil)
        #expect(Downloader.decodePrintedValue("NA") == nil)

        // BiDi override characters (e.g. RLO U+202E) must be stripped so titles cannot visually spoof extensions.
        let bidi = "\"Safe\u{202E}4pm.app\u{2066}\u{200F}\""
        #expect(Downloader.decodePrintedValue(bidi) == "Safe4pm.app")
    }

    @Test func progressLineParsing() {
        let p1 = Downloader.parseProgressLine("CDPROG|512|1024|128")
        #expect(p1.consumed)
        #expect(p1.event == .progress(downloaded: 512, total: 1024, speed: 128))

        let p2 = Downloader.parseProgressLine("CDPP|started|ExtractAudio")
        #expect(p2.consumed)
        #expect(p2.event == .converting)

        let p3 = Downloader.parseProgressLine("CDPP|finished|ExtractAudio")
        #expect(p3.consumed)
        #expect(p3.event == nil)

        let p4 = Downloader.parseProgressLine("[download] 50%")
        #expect(!p4.consumed)
    }

    @Test func validatesFileContainmentAndAllowedExtensions() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("clipdrop_val_\(UUID().uuidString)", isDirectory: true)
        let sub = base.appendingPathComponent("downloads", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let goodVideo = sub.appendingPathComponent("video.mp4")
        let badScript = sub.appendingPathComponent("payload.sh")
        let outsideVideo = base.appendingPathComponent("outside.mp4")

        try Data("mp4".utf8).write(to: goodVideo)
        try Data("sh".utf8).write(to: badScript)
        try Data("mp4".utf8).write(to: outsideVideo)

        _ = try Downloader.validateDownloadedFile(goodVideo.path, downloadDir: sub.path)
        #expect(throws: Error.self) {
            try Downloader.validateDownloadedFile(badScript.path, downloadDir: sub.path)
        }
        #expect(throws: Error.self) {
            try Downloader.validateDownloadedFile(outsideVideo.path, downloadDir: sub.path)
        }
    }

    @Test func removesPartialFilesWhileKeepingFinishedOnes() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("clipdrop_part_\(UUID().uuidString)", isDirectory: true)
        let outside = fm.temporaryDirectory.appendingPathComponent("clipdrop_out_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: dir)
            try? fm.removeItem(at: outside)
        }

        let partials = [
            "youtube_user_abc.mp4.part",
            "youtube_user_abc.f137.mp4",
            "youtube_user_abc.f137.mp4.part",
            "youtube_user_abc.f140.m4a.ytdl",
            "youtube_user_abc.temp.mp4",
            "youtube_user_abc.webp",
        ]
        let kept = ["youtube_user_abc.mp4", "youtube_user_abcd.mp4.part", "other.mp4.part"]
        for name in partials + kept {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }

        let dest = dir.appendingPathComponent("youtube_user_abc.mp4").path
        Downloader.removePartialFiles(destinations: [dest], format: .mp4, downloadDir: dir.path)

        for name in partials {
            #expect(!fm.fileExists(atPath: dir.appendingPathComponent(name).path), "\(name) should be deleted")
        }
        for name in kept {
            #expect(fm.fileExists(atPath: dir.appendingPathComponent(name).path), "\(name) should be kept")
        }

        for name in ["Song [id].webm", "Song [id].temp.mp3", "Song [id].webp", "Song [id].mp3", "Song [id].mp4", "Song [id].pdf", "Song [id].txt"] {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }
        Downloader.removePartialFiles(
            destinations: [dir.appendingPathComponent("Song [id].webm").path],
            format: .mp3,
            downloadDir: dir.path
        )
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("Song [id].webm").path))
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("Song [id].temp.mp3").path))
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("Song [id].webp").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("Song [id].mp3").path))
        // Unrelated user files and previously saved video sharing the same stem must never be deleted.
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("Song [id].mp4").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("Song [id].pdf").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("Song [id].txt").path))

        // Symlinks matching a partial name must not be deleted or followed.
        let outsideTarget = outside.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: outsideTarget)
        let symPart = dir.appendingPathComponent("youtube_user_abc.mp4.part")
        try fm.createSymbolicLink(at: symPart, withDestinationURL: outsideTarget)
        Downloader.removePartialFiles(destinations: [dest], format: .mp4, downloadDir: dir.path)
        #expect(fm.fileExists(atPath: outsideTarget.path))
        #expect((try? fm.destinationOfSymbolicLink(atPath: symPart.path)) != nil)

        let outsidePart = outside.appendingPathComponent("x.mp4.part")
        try Data("x".utf8).write(to: outsidePart)
        Downloader.removePartialFiles(
            destinations: [outside.appendingPathComponent("x.mp4").path],
            format: .mp4,
            downloadDir: dir.path
        )
        #expect(fm.fileExists(atPath: outsidePart.path))
    }
}
