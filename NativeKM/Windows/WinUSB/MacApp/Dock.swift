import Foundation
import Darwin

// Keep the logical Latest URL and rebuild the Dock bookmark on each publish.
// Finder/Dock may resolve directory symlinks into a particular build's file ID.
typealias Tile = [String: Any]
let args = CommandLine.arguments
guard args.count == 3, ["pin", "refresh", "check"].contains(args[1]) else { exit(2) }
let builds = URL(fileURLWithPath: args[2], isDirectory: true)
let app = builds.appendingPathComponent("Latest/Mac/NativeKM.app", isDirectory: true)
let identifier = "local.nativekm.w6"
let domain = "com.apple.dock" as CFString
let key = "persistent-apps" as CFString
let files = FileManager.default
func stop(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}
let actual = app.resolvingSymlinksInPath()
let version = actual.deletingLastPathComponent().deletingLastPathComponent()
guard version.deletingLastPathComponent().path == builds.path,
      version.lastPathComponent.range(of: "^NativeKM-W[67]-[A-F0-9]{10}(-[A-F0-9]{10})?$", options: .regularExpression) != nil,
      Bundle(url: actual)?.bundleIdentifier == identifier,
      files.isExecutableFile(atPath: actual.appendingPathComponent("Contents/MacOS/NativeKM").path)
else { stop("Invalid Latest app") }
func read() -> [Tile] {
    guard CFPreferencesAppSynchronize(domain),
          let items = CFPreferencesCopyAppValue(key, domain) as? [Tile]
    else { stop("Cannot read Dock") }
    return items
}
func url(_ tile: Tile) -> URL? {
    guard let data = tile["tile-data"] as? Tile, let file = data["file-data"] as? Tile,
          let path = file["_CFURLString"] as? String else { return nil }
    return URL(string: path)
}
func matches(_ tile: Tile) -> Bool {
    guard let path = url(tile)?.path else { return false }
    if path == files.homeDirectoryForCurrentUser.appendingPathComponent("Applications/NativeKM.app").path { return true }
    return path.hasPrefix(builds.path + "/") && path.hasSuffix("/Mac/NativeKM.app")
}
func verify(_ items: [Tile]) {
    let found = items.filter(matches)
    guard found.count == 1, let target = url(found[0]), target.resolvingSymlinksInPath().path == actual.path
    else { stop("Dock target did not persist") }
    print("Verified Dock: \(target.path) -> \(version.lastPathComponent)")
}
let before = read()
if args[1] == "check" { verify(before); exit(0) }
let first = before.firstIndex(where: matches)
if first == nil && args[1] == "refresh" { exit(0) }
guard !CFPreferencesAppValueIsForced(key, domain),
      (CFPreferencesCopyAppValue("contents-immutable" as CFString, domain) as? Bool) != true
else { stop("Dock managed") }
let bookmark = try app.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
let data: Tile = ["file-label":"NativeKM", "bundle-identifier":identifier, "file-type":41,
                  "file-data":["_CFURLString":app.absoluteString, "_CFURLStringType":15] as Tile,
                  "book":bookmark, "dock-extra":false, "is-beta":false]
let tile: Tile = ["GUID":UInt32.random(in: 1...UInt32.max), "tile-type":"file-tile", "tile-data":data]
var updated = before.filter { !matches($0) }
updated.insert(tile, at:first ?? updated.count)
guard NSArray(array: before).isEqual(to: read()) else { stop("Dock changed concurrently") }
CFPreferencesSetAppValue(key, updated as CFArray, domain)
guard CFPreferencesAppSynchronize(domain) else { stop("Dock sync failed") }
verify(read())
let reload = Process()
reload.executableURL = URL(fileURLWithPath:"/usr/bin/killall")
reload.arguments = ["-u", NSUserName(), "Dock"]
try reload.run()
reload.waitUntilExit()
guard reload.terminationStatus == 0 else { stop("Cannot reload Dock") }
Thread.sleep(forTimeInterval:5)
let after = read()
verify(after)
guard before.filter({!matches($0)}).map(url) == after.filter({!matches($0)}).map(url)
else { stop("Other Dock entries changed") }
print("Other entries unchanged. Total:",after.count)
