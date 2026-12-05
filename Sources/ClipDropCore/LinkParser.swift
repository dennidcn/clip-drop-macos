import Foundation

/// Detects supported post links in arbitrary pasted/dropped text and canonicalizes them
/// so the same post is only downloaded once per format.
public enum LinkParser {
    /// Maximum UTF-8 bytes of input scanned (protects against huge pasted payloads).
    public static let maxExtractBytes = 32 * 1024
    /// Maximum distinct links extracted from a single paste/drop.
    public static let maxLinksPerExtract = 10

    private struct PatternRule {
        let platform: Platform
        let regex: NSRegularExpression
        let canonicalize: ([String]) -> String
    }

    private static let rules: [PatternRule] = {
        func compile(_ pattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }

        return [
            // X / Twitter (including fxtwitter, vxtwitter, fixupx, fixvx mirrors)
            PatternRule(
                platform: .twitter,
                regex: compile(#"https?://(?:www\.|mobile\.)?(?:twitter|x|fxtwitter|vxtwitter|fixupx|fixvx)\.com/(?:[a-z0-9_]{1,15}|i(?:/web)?)/status(?:es)?/(\d+)"#),
                canonicalize: { groups in "https://x.com/i/status/\(groups[1])" }
            ),
            // Instagram (p, reel, reels, tv)
            PatternRule(
                platform: .instagram,
                regex: compile(#"https?://(?:www\.)?instagram\.com/(?:[a-z0-9_.]+/)?(p|reels?|tv)/([a-z0-9_-]+)"#),
                canonicalize: { groups in
                    let rawKind = groups[1].lowercased()
                    let kind: String
                    switch rawKind {
                    case "reels", "reel": kind = "reel"
                    case "tv": kind = "tv"
                    default: kind = "p"
                    }
                    return "https://www.instagram.com/\(kind)/\(groups[2])/"
                }
            ),
            // TikTok full video URL
            PatternRule(
                platform: .tiktok,
                regex: compile(#"https?://(?:www\.|m\.)?tiktok\.com/@([a-z0-9_.-]{1,64})/video/(\d+)"#),
                canonicalize: { groups in "https://www.tiktok.com/@\(groups[1])/video/\(groups[2])" }
            ),
            // TikTok vm/vt short links
            PatternRule(
                platform: .tiktok,
                regex: compile(#"https?://(?:vm|vt)\.tiktok\.com/([a-z0-9_-]+)"#),
                canonicalize: { groups in "https://vm.tiktok.com/\(groups[1])/" }
            ),
            // TikTok /t/ short links
            PatternRule(
                platform: .tiktok,
                regex: compile(#"https?://(?:www\.)?tiktok\.com/t/([a-z0-9_-]+)"#),
                canonicalize: { groups in "https://www.tiktok.com/t/\(groups[1])/" }
            ),
            // YouTube watch URL (exactly 11-char video ID)
            PatternRule(
                platform: .youtube,
                regex: compile(#"https?://(?:www\.|m\.|music\.)?youtube\.com/watch\?(?:[^\s#]*?&)?v=([a-z0-9_-]{11})(?:[^a-z0-9_-]|$)"#),
                canonicalize: { groups in "https://www.youtube.com/watch?v=\(groups[1])" }
            ),
            // YouTube shorts / live / embed
            PatternRule(
                platform: .youtube,
                regex: compile(#"https?://(?:www\.|m\.)?youtube\.com/(?:shorts|live|embed)/([a-z0-9_-]{11})(?:[^a-z0-9_-]|$)"#),
                canonicalize: { groups in "https://www.youtube.com/watch?v=\(groups[1])" }
            ),
            // YouTube youtu.be short link
            PatternRule(
                platform: .youtube,
                regex: compile(#"https?://youtu\.be/([a-z0-9_-]{11})(?:[^a-z0-9_-]|$)"#),
                canonicalize: { groups in "https://www.youtube.com/watch?v=\(groups[1])" }
            ),
        ]
    }()

    /// Truncates `string` to at most `maxBytes` of valid UTF-8.
    static func truncateUTF8(_ string: String, maxBytes: Int) -> String {
        let utf8 = string.utf8
        guard utf8.count > maxBytes else { return string }
        var idx = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while idx > utf8.startIndex && idx.samePosition(in: string) == nil {
            idx = utf8.index(before: idx)
        }
        return String(string[..<idx])
    }

    /// Returns supported links in `text` (up to `maxLinksPerExtract`), in order of appearance, without duplicates.
    public static func extract(from text: String) -> [ExtractedLink] {
        let bounded = truncateUTF8(text, maxBytes: maxExtractBytes)
        let nsText = bounded as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        var matches: [(location: Int, link: ExtractedLink)] = []

        for rule in rules {
            let results = rule.regex.matches(in: bounded, options: [], range: fullRange)
            for match in results {
                var groups: [String] = []
                groups.reserveCapacity(match.numberOfRanges)
                for i in 0..<match.numberOfRanges {
                    let r = match.range(at: i)
                    if r.location != NSNotFound {
                        groups.append(nsText.substring(with: r))
                    } else {
                        groups.append("")
                    }
                }
                let canonical = rule.canonicalize(groups)
                matches.append((match.range.location, ExtractedLink(platform: rule.platform, url: canonical)))
            }
        }

        matches.sort { $0.location < $1.location }

        var output: [ExtractedLink] = []
        var seen: Set<ExtractedLink> = []
        for item in matches {
            if seen.insert(item.link).inserted {
                output.append(item.link)
                if output.count >= maxLinksPerExtract {
                    break
                }
            }
        }
        return output
    }
}
