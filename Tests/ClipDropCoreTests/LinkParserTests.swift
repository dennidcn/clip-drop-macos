import ClipDropCore
import Testing

@Suite("LinkParser")
struct LinkParserTests {
    private func extractSingle(_ text: String) throws -> ExtractedLink {
        let links = LinkParser.extract(from: text)
        try #require(links.count == 1, "Expected 1 link in \(text), got \(links)")
        return links[0]
    }

    @Test func twitterVariants() throws {
        let variants = [
            "https://x.com/someone/status/1790000000000000000",
            "https://twitter.com/someone/status/1790000000000000000?s=20&t=abc",
            "http://mobile.twitter.com/someone/status/1790000000000000000/video/1",
            "https://fxtwitter.com/someone/status/1790000000000000000",
            "https://vxtwitter.com/someone/status/1790000000000000000",
            "https://fixupx.com/someone/status/1790000000000000000",
            "https://x.com/i/status/1790000000000000000",
            "https://x.com/i/web/status/1790000000000000000",
        ]
        for url in variants {
            let link = try extractSingle(url)
            #expect(link.platform == .twitter)
            #expect(link.url == "https://x.com/i/status/1790000000000000000")
        }
    }

    @Test func instagramVariants() throws {
        #expect(try extractSingle("https://www.instagram.com/reel/C1a2B3c4D5e/?igsh=xyz").url == "https://www.instagram.com/reel/C1a2B3c4D5e/")
        #expect(try extractSingle("https://instagram.com/reels/C1a2B3c4D5e").url == "https://www.instagram.com/reel/C1a2B3c4D5e/")
        #expect(try extractSingle("https://www.instagram.com/some.user/p/C1a2B3c4D5e/").url == "https://www.instagram.com/p/C1a2B3c4D5e/")
        #expect(try extractSingle("https://www.instagram.com/tv/C1a2B3c4D5e/").url == "https://www.instagram.com/tv/C1a2B3c4D5e/")
    }

    @Test func tiktokVariants() throws {
        #expect(try extractSingle("https://www.tiktok.com/@some.user/video/7300000000000000000?is_from_webapp=1").url == "https://www.tiktok.com/@some.user/video/7300000000000000000")
        #expect(try extractSingle("https://vm.tiktok.com/ZMabc123/").url == "https://vm.tiktok.com/ZMabc123/")
        #expect(try extractSingle("https://vt.tiktok.com/ZSabc123").url == "https://vm.tiktok.com/ZSabc123/")
        #expect(try extractSingle("https://www.tiktok.com/t/ZTabc123/").url == "https://www.tiktok.com/t/ZTabc123/")
    }

    @Test func youtubeVariants() throws {
        let variants = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://youtube.com/watch?v=dQw4w9WgXcQ&t=42s",
            "https://www.youtube.com/watch?feature=share&v=dQw4w9WgXcQ&list=PL123",
            "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ&si=abc",
            "https://youtu.be/dQw4w9WgXcQ?si=abc",
            "https://www.youtube.com/shorts/dQw4w9WgXcQ",
            "https://www.youtube.com/live/dQw4w9WgXcQ?feature=share",
            "https://www.youtube.com/embed/dQw4w9WgXcQ",
        ]
        for url in variants {
            let link = try extractSingle(url)
            #expect(link.platform == .youtube)
            #expect(link.url == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        }
        #expect(try extractSingle("check out https://youtu.be/AbC-_12345z").url == "https://www.youtube.com/watch?v=AbC-_12345z")
        #expect(LinkParser.extract(from: "https://youtu.be/dQw4w9WgXcQextra").isEmpty)
    }

    @Test func ignoresUnsupportedAndDedupesInOrder() {
        #expect(LinkParser.extract(from: "https://x.com/someone").isEmpty)
        #expect(LinkParser.extract(from: "https://youtube.com/watch?v=abc").isEmpty)
        #expect(LinkParser.extract(from: "https://youtube.com/@somechannel").isEmpty)
        #expect(LinkParser.extract(from: "https://vimeo.com/123456").isEmpty)
        #expect(LinkParser.extract(from: "just some copied text").isEmpty)

        let links = LinkParser.extract(
            from: "look https://x.com/a/status/1 and https://twitter.com/b/status/1 then https://vm.tiktok.com/Z1/"
        )
        #expect(links.count == 2)
        #expect(links[0].platform == .twitter)
        #expect(links[1].platform == .tiktok)
    }

    @Test func capsLinksAndTruncatesHugePayloads() {
        let many = (1...50).map { "https://x.com/user/status/\($0)" }.joined(separator: " ")
        #expect(LinkParser.extract(from: many).count == LinkParser.maxLinksPerExtract)

        let padding = String(repeating: "a", count: LinkParser.maxExtractBytes + 1024)
        let tail = "\(padding) https://x.com/user/status/999"
        #expect(LinkParser.extract(from: tail).isEmpty)
    }

    @Test func canonicalizeSingleValidatesStoredURLsAndHandlesPathologicalInput() {
        #expect(LinkParser.canonicalizeSingle("https://x.com/i/status/12345", expectedPlatform: .twitter)?.url == "https://x.com/i/status/12345")
        #expect(LinkParser.canonicalizeSingle("https://x.com/i/status/12345", expectedPlatform: .youtube) == nil)
        #expect(LinkParser.canonicalizeSingle("https://evil.example/video.mp4") == nil)
        #expect(LinkParser.canonicalizeSingle("file:///etc/passwd") == nil)
        #expect(LinkParser.canonicalizeSingle("https://x.com/i/status/12345 extra") == nil)

        // Overlong IDs are rejected.
        let longID = String(repeating: "9", count: 80)
        #expect(LinkParser.extract(from: "https://x.com/u/status/\(longID)").isEmpty)

        // Pathological repeated YouTube query prefixes must execute in linear time.
        let crafted = String(repeating: "https://youtube.com/watch?&", count: 800) + String(repeating: "&", count: 8000)
        #expect(LinkParser.extract(from: crafted).isEmpty)
    }
}
