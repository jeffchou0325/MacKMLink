import Foundation

// Rejection diagnostics only. The input is never used as a local URL or file path.
// Only fixed vocabulary, lengths, counts and equality flags can leave this type.
enum ImageReferenceShape {
    // Only the fixed categories below cross the reporting boundary.
    private struct PrefixProbe {
        let prefix: String
        let uuid: UUID

        init?(_ path: String) {
            guard path.utf16.count <= 260, !path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
                  let leaf = path.split(omittingEmptySubsequences:false,whereSeparator:{ $0 == "\\" || $0 == "/" }).last,
                  leaf.utf8.count == 39, leaf.utf8.allSatisfy({ $0 < 128 }),
                  !leaf.contains("."), !leaf.contains(":"),
                  let id = UUID(uuidString:String(leaf.dropFirst(3))) else { return nil }
            prefix = String(leaf.prefix(3))
            uuid = id
        }

        var label: String {
            // Hypotheses only. Never return even a partial peer-supplied name.
            let category: String
            switch prefix.lowercased() {
            case "bmp": category = "bitmap"
            case "dib": category = "dib"
            case "img": category = "image"
            case "png": category = "png"
            case "jpg": category = "jpeg"
            case "tif": category = "tiff"
            case "tmp": category = "temporary"
            case "clp": category = "clip"
            case "pic": category = "picture"
            case "cb_": category = "cbUnderscore"
            case "cb-": category = "cbDash"
            case "oti": category = "vendor"
            case "kml": category = "kmLink"
            case "km_": category = "kmUnderscore"
            case "km-": category = "kmDash"
            default: category = "other"
            }
            let shape = prefix.utf8.map { byte -> String in
                switch byte {
                case 65...90: return "U"
                case 97...122: return "L"
                case 48...57: return "D"
                case 95: return "_"
                case 45: return "-"
                default: return "X"
                }
            }.joined()
            return "category=\(category) shape=\(shape)"
        }
    }

    private static func identifier(_ value: String) -> String {
        guard !value.isEmpty else { return "empty" }
        if value.utf8.count == 36, UUID(uuidString:value) != nil { return "uuid" }
        if value.hasPrefix("{"), value.hasSuffix("}"), value.utf8.count == 38,
           UUID(uuidString:String(value.dropFirst().dropLast())) != nil { return "bracedUUID" }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) { return "digits" }
        if value.utf8.count >= 8 && value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
            return "hex"
        }
        if value.utf8.allSatisfy({ (97...122).contains($0) }) { return "letters" }
        if value.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) { return "alnum" }
        return "other"
    }

    private static func filename(_ leaf: String) -> String {
        let dot = leaf.lastIndex(of:".")
        let stem = dot.map { String(leaf[..<$0]) } ?? leaf
        let ext = dot.map { String(leaf[leaf.index(after:$0)...]) } ?? ""
        let formats = ["bmp","dib","tmp","png","jpg","jpeg","tif","tiff","dat","bin"]
        let suffix = dot == nil ? "none" : (formats.first { $0 == ext } ?? identifier(ext))
        let prefixes = [("cbbitmapcontent","bitmap"),("cbcontent","content"),("clipboard","clipboard"),
                        ("smartdata","smartdata"),("kmlink","kmlink"),("oti","oti")]
        let prefix = prefixes.first { stem.hasPrefix($0.0) }
        let tail = String(stem.dropFirst(prefix?.0.count ?? 0).drop(while:{ "-_.".contains($0) }))
        var token = tail
        if identifier(tail) == "other" {
            // Recognize a trailing GUID even with an unrecognized prefix.
            if identifier(String(tail.suffix(38))) == "bracedUUID" { token = String(tail.suffix(38)) }
            else if identifier(String(tail.suffix(36))) == "uuid" { token = String(tail.suffix(36)) }
            else if let last = tail.split(whereSeparator:{ "-_.".contains($0) }).last { token = String(last) }
        }
        return "ext=\(suffix) extUnits=\(ext.utf16.count) stemUnits=\(stem.utf16.count)" +
               " prefix=\(prefix?.1 ?? "other") stem=\(identifier(stem)) idShape=\(identifier(token)) idUnits=\(token.utf16.count)"
    }

    static func summary(_ path: String) -> String {
        guard path.utf16.count <= 260 else { return "layout=tooLong" }
        guard !path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return "layout=control" }
        let ascii = path.utf8.allSatisfy { $0 < 128 }
        let slash = path.contains("/") ? (path.contains("\\") ? "mixed" : "forward") :
            (path.contains("\\") ? "back" : "none")
        let normalized = path.lowercased().replacingOccurrences(of:"\\",with:"/")
        var parts = normalized.components(separatedBy:"/")
        guard let leaf = parts.popLast(), !leaf.isEmpty else { return "layout=noLeaf" }
        let drive = normalized.range(of:#"\A[a-z]:/"#,options:.regularExpression) != nil
        let root = normalized.hasPrefix("//") ? "network" : (drive ? "drive" : "other")
        let dirs = parts.dropFirst(drive ? 1 : 0)
        let unsafe = dirs.contains { $0 == "." || $0 == ".." || $0.contains(":") } || leaf.contains(":")
        var temp = "absent"
        var levels = -1
        var parent = "none"
        if let i = dirs.lastIndex(of:"temp") {
            let before = dirs[..<i]
            if before.count == 4 && before.first == "users" && before.suffix(2).elementsEqual(["appdata","local"]) {
                temp = "user"
            } else if before.elementsEqual(["windows"]) { temp = "system" }
            else { temp = "other" }
            let after = dirs.suffix(from:i+1)
            levels = after.count
            if let folder = after.last {
                parent = ["oti","kmlink","smartdata"].first { $0 == folder } ?? identifier(folder)
            }
        }
        return "root=\(root) slash=\(slash) ascii=\(ascii) unsafe=\(unsafe) dirs=\(dirs.count)" +
               " tempRoot=\(temp) belowTemp=\(levels) parent=\(parent) " + filename(leaf)
    }

    static func reportBlocked(bitmap: String, other: String?, report: (String) -> Void) {
        report("Reverse shape bitmap " + summary(bitmap))
        let firstProbe = PrefixProbe(bitmap)
        if let firstProbe { report("Reverse prefix bitmap " + firstProbe.label) }
        guard let other, !other.isEmpty else { report("Reverse shape original absent"); return }
        let terminated = other.hasSuffix("0000")
        guard let decoded = try? PlainText.decodeContent(terminated ? other : other+"0000"),
              !decoded.isEmpty else { report("Reverse shape original invalid"); return }
        let same = decoded.utf16.elementsEqual(bitmap.utf16)
        func directory(_ value: String) -> Substring? {
            guard let i = value.lastIndex(where:{ $0 == "\\" || $0 == "/" }) else { return nil }
            return value[...i]
        }
        let sameDir: Bool
        if let first = directory(bitmap), let second = directory(decoded) {
            sameDir = first.utf16.elementsEqual(second.utf16)
        } else { sameDir = false }
        report("Reverse shape original terminated=\(terminated) same=\(same) sameDir=\(sameDir) " + summary(decoded))
        if let second = PrefixProbe(decoded) {
            report("Reverse prefix original " + second.label)
            if let firstProbe {
                let identical = firstProbe.prefix == second.prefix
                let sameFolded = firstProbe.prefix.lowercased() == second.prefix.lowercased()
                let match = identical ? "exact" : (sameFolded ? "caseOnly" : "different")
                report("Reverse prefix pair match=\(match) sameUUID=\(firstProbe.uuid == second.uuid)")
            }
        }
    }
}
