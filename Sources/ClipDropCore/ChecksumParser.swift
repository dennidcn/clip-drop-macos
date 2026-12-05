import Foundation

public enum ChecksumParser {
    /// Parses standard GNU `sha256sum` lines (`<64-hex>  [*]<assetName>`).
    public static func parseSHA256Sum(_ text: String, assetName: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0])
            let rawName = String(parts[1])
            let name = rawName.hasPrefix("*") ? String(rawName.dropFirst()) : rawName
            if name == assetName && isValidSHA256Hex(hash) {
                return hash.lowercased()
            }
        }
        return nil
    }

    /// Parses PowerShell `Get-FileHash` output (`Hash : <hex>` + `Path : .../<assetName>`).
    public static func parseGetFileHash(_ text: String, assetName: String) -> String? {
        func field(_ key: String) -> String? {
            for rawLine in text.split(whereSeparator: \.isNewline) {
                let line = String(rawLine)
                guard let colon = line.firstIndex(of: ":") else { continue }
                let k = line[..<colon].trimmingCharacters(in: .whitespaces)
                if k == key {
                    return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
            return nil
        }

        guard let path = field("Path") else { return nil }
        let fileName = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        guard fileName == assetName,
              let hash = field("Hash"),
              isValidSHA256Hex(hash)
        else {
            return nil
        }
        return hash.lowercased()
    }

    /// Tries GNU `sha256sum` first, then falls back to PowerShell `Get-FileHash`.
    public static func parse(_ text: String, assetName: String) -> String? {
        parseSHA256Sum(text, assetName: assetName) ?? parseGetFileHash(text, assetName: assetName)
    }

    public static func isValidSHA256Hex(_ hash: String) -> Bool {
        hash.count == 64 && hash.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
        }
    }
}
