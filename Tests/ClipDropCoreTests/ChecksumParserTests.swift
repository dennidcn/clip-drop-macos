import ClipDropCore
import Testing

@Suite("ChecksumParser")
struct ChecksumParserTests {
    @Test func parsesGNUSha256Sums() {
        let sample = """

        not-a-checksum-line
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  yt-dlp_macos
        fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210 *ffmpeg.zip
        """
        #expect(
            ChecksumParser.parseSHA256Sum(sample, assetName: "yt-dlp_macos")
                == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        )
        #expect(
            ChecksumParser.parseSHA256Sum(sample, assetName: "ffmpeg.zip")
                == "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
        )
        #expect(ChecksumParser.parseSHA256Sum(sample, assetName: "other") == nil)
    }

    @Test func parsesPowerShellGetFileHash() {
        let deno = "\r\nAlgorithm : SHA256\r\nHash      : CBA84B26E0DF5AE7F74FC66B86A95B866872A86292EBD84FA1E959927EDD93BF\r\nPath      : C:\\a\\deno.zip\r\n"
        #expect(
            ChecksumParser.parse(deno, assetName: "deno.zip")
                == "cba84b26e0df5ae7f74fc66b86a95b866872a86292ebd84fa1e959927edd93bf"
        )
        #expect(ChecksumParser.parse(deno, assetName: "other.zip") == nil)
    }
}
