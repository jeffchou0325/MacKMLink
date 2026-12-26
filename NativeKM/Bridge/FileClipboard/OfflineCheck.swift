// Synthetic fixtures only. No peer input, filesystem access, pasteboard, or USB.
import Foundation

private func field(_ s: String, _ encoding: UInt, _ capacity: Int) -> [UInt8]? {
    var bytes = [CChar](repeating: 0, count: capacity)
    guard (s as NSString).getCString(&bytes, maxLength: capacity, encoding: encoding) else { return nil }
    return bytes.map { UInt8(bitPattern: $0) }
}

private func reference(_ path: String) -> String {
    "/" + path.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "/", with: "\\")
}

private func requestBytes(_ s: String) -> [UInt8] {
    let nfc = s.precomposedStringWithCanonicalMapping
    var bytes = Array(nfc.data(using: .unicode)!.dropFirst(2))
    for i in stride(from: 0, to: bytes.count, by: 2) { bytes.swapAt(i, i+1) }
    return bytes + [0, 0]
}

// A deliberately narrow comparison for an already selected synthetic item.
// Do not interpret peer bytes as a local path or normalize them to find a match.
private func matches(_ row: [UInt8], _ source: [UInt8], expected: String) -> Bool {
    guard row.count == 824, let ascii = field(expected, 1, 260),
          let wide = field(expected, 10, 520) else { return false }
    return row.prefix(260).elementsEqual(ascii) && row[260..<780].elementsEqual(wide)
        && source == requestBytes(expected)
}

private let path = reference("/Demo/A B.txt")
precondition(path == #"/\Demo\A B.txt"#)
private let unicode = reference("/Demo/e\u{301} 中文🙂.txt")
precondition(Array(unicode.utf16).contains(0xe9))
precondition(field(unicode, 1, 260) == nil)
for s in [path, unicode] {
    let le = Array(s.data(using: .utf16LittleEndian)!)
    precondition(field(s, 10, 520) == le + [UInt8](repeating: 0, count: 520-le.count))
    precondition(requestBytes(s) == Array(s.data(using: .utf16BigEndian)!) + [0, 0])
}
for n in [259, 260] {
    let s = String(repeating: "a", count: n)
    precondition((field(s, 1, 260) != nil) == (n == 259))
    precondition((field(s, 10, 520) != nil) == (n == 259))
}
print("PASS Foundation NFC, ASCII, UTF-16LE/BE, spaces, Chinese, emoji and field limits")

private var node = field(path, 1, 260)! + field(path, 10, 520)! + [UInt8](repeating: 0, count: 44)
private let source = requestBytes(path)
precondition(matches(node, source, expected: path))
for i in [0, 259, 260, 779] {
    var bad = node
    bad[i] ^= 1
    precondition(!matches(bad, source, expected: path))
}
for other in [#"/\Demo\..\A B.txt"#, #"\\server\share\A B.txt"#, path + ":x",
              path + "\0x", path.lowercased(), #"/\Other\A B.txt"#] {
    precondition(!matches(node, requestBytes(other), expected: path))
}
precondition(!matches(Array(node.dropLast()), source, expected: path))
precondition(!matches(node, Array(source.dropLast()), expected: path))
precondition(!matches(node, source + [0], expected: path))
print("PASS exact synthetic binding and rejection of altered references")

// Exercise the inferred layout independently of Finder and the vendor binaries.
private let size: UInt64 = 0x123456789abcdef0
for i in 0..<4 {
    node[0x324+i] = UInt8(truncatingIfNeeded: size >> (32+i*8))
    node[0x328+i] = UInt8(truncatingIfNeeded: size >> (i*8))
}
precondition(Array(node[0x324..<0x32c]) == [0x78,0x56,0x34,0x12,0xf0,0xde,0xbc,0x9a])
private let hex = node.map { String(format: "%02X", $0) }.joined()
precondition(hex.count == 1648)
private let item = "<Line><NodeInfo>\(hex)</NodeInfo></Line>"
private let xml = "<OTIMSG><NodeInfoList>\(item)\(item)</NodeInfoList><CB_Format_Type>CB_Format_File</CB_Format_Type></OTIMSG>"
private let doc = try XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever)
private let rows = try doc.nodes(forXPath: "/OTIMSG/NodeInfoList/Line/NodeInfo")
precondition(rows.count == 2 && rows.allSatisfy { $0.stringValue == hex })
print("PASS synthetic 824-byte node, split size and two XML rows (layout only)")
