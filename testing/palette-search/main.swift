// SPDX-License-Identifier: MPL-2.0
import Foundation

// From the repository root with Bash or Zsh:
// core=packages/sight-core/Sources/SightCore
// swiftc -O "$core"/{AddressIntent,BookmarkImport,BrowserSession,BrowserSplit,BrowsingLibrary,PaletteSearch,SessionStore,SharedProfile,SharedWorkspaceIndex}.swift \
//   testing/palette-search/main.swift -o /tmp/SightPaletteBenchmark
// /tmp/SightPaletteBenchmark 10000 4
// The sample covers common prefixes, sparse multiword matches, body text, and a miss.
let bookmarkCount = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 10_000
let windowCount = CommandLine.arguments.dropFirst(2).first.flatMap(Int.init) ?? 1
precondition(bookmarkCount > 0 && (1...500).contains(windowCount))
var library = BrowsingLibrary()
var batch = BookmarkImport()
for index in 0..<bookmarkCount {
  batch.append(
    address: "https://saved\(index % 71).example/topic/\(index)",
    title: "Saved notes \(index) — design and tools", folderPath: [])
}
library.importBookmarks(batch.preview(in: library))
var sessions = Array(repeating: BrowserSession(), count: windowCount)
var content = Array(repeating: [UUID: String](), count: windowCount)
for index in 0..<500 {
  let window = index * windowCount / 500
  if index > 0, index.isMultiple(of: 100), let space = sessions[window].createSpace("Space \(index / 100)") {
    sessions[window].selectSpace(space)
  }
  let url = URL(string: "https://work\(index % 23).example/notes/\(index)")!
  let id = sessions[window].open(url: url)
  sessions[window].update(id, url: url, title: "Workspace document \(index)")
  if index.isMultiple(of: 10) {
    content[window][id] = String(repeating: "Fixture orchard review ", count: 350)
    if index.isMultiple(of: 40) { content[window][id]?.append("Rare lantern") }
  }
}

let timer = ProcessInfo.processInfo
let started = timer.systemUptime
let windows = sessions.indices.dropFirst().map { index in
  PaletteSearch.Window(id: UUID(), number: index + 1, session: sessions[index], text: content[index])
}
let search = PaletteSearch(session: sessions[0], library: library, isPrivate: false, text: content[0], otherWindows: windows)
print(
  String(
    format: "500 tabs across %d windows, %d bookmarks: %.2f ms to index", windowCount, bookmarkCount,
    (timer.systemUptime - started) * 1000))
let queries = [
  "wor", "work4.example", "notes 731", "lantern", "no such match", "design", "saved notes 900", "s",
  "rare orchard",
]
var durations: [Double] = []
var matchCount = 0
for _ in 0..<10 {
  for query in queries {
    let start = timer.systemUptime
    matchCount += search.matches(query).count
    durations.append((timer.systemUptime - start) * 1000)
  }
}
durations.sort()
let p50 = durations[(durations.count - 1) / 2]
let p95 = durations[Int(ceil(Double(durations.count) * 0.95)) - 1]
print(
  String(
    format: "%d query runs: p50 %.2f ms, p95 %.2f ms, %d results total", durations.count, p50, p95,
    matchCount))
