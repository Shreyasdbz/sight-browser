// SPDX-License-Identifier: MPL-2.0
import SightCore
import SwiftUI
import UniformTypeIdentifiers

struct BookmarkImportControls: View {
  let browser: BrowserController
  @State private var choosing = false
  @State private var selectedFile: URL?
  @State private var review: Review?
  @State private var message: String?

  private struct Review: Identifiable {
    let id = UUID()
    let profile: BrowserController.Profile
    let preview: BookmarkImport.Preview
  }

  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Button("Import Bookmark HTML…") { choosing = true }
          .keyboardShortcut("i", modifiers: [.command, .shift])
          .disabled(!browser.canImportBookmarks || selectedFile != nil)
        if selectedFile != nil { ProgressView().controlSize(.small) }
        if browser.library.canUndoBookmarkImport {
          Button("Undo Last Import") {
            Task { await browser.undoBookmarkImport() }
            message = nil
          }
          .keyboardShortcut("z", modifiers: .command)
          .disabled(!browser.canImportBookmarks)
        }
      }
      if let message { Text(message).font(.callout) }
    }
    .fileImporter(isPresented: $choosing, allowedContentTypes: [.html]) { result in
      switch result {
      case .success(let url): selectedFile = url
      case .failure(let error):
        if (error as NSError).code != NSUserCancelledError {
          message = "Could not open the bookmark file."
        }
      }
    }
    .task(id: selectedFile) {
      guard let url = selectedFile else { return }
      defer { if !Task.isCancelled { selectedFile = nil } }
      let profile = browser.profile
      let library = browser.library
      message = nil
      do {
        let worker = Task.detached(priority: .userInitiated) {
          try BookmarkHTMLFile.read(url).preview(in: library)
        }
        let preview = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        guard !Task.isCancelled, browser.profile.id == profile.id, browser.canImportBookmarks else {
          return
        }
        review = Review(profile: profile, preview: preview)
      } catch {
        if !Task.isCancelled {
          message =
            (error as? BookmarkHTMLFile.ReadError)?.errorDescription
            ?? "Could not read the bookmark file."
        }
      }
    }
    .sheet(item: $review) { item in
      VStack(alignment: .leading, spacing: 10) {
        Text("Import bookmarks into \(item.profile.name)?").font(.headline)
        Text(
          "New bookmarks \(item.preview.additions.count) · Duplicates \(item.preview.duplicates) · Skipped \(item.preview.skipped)"
        )
        List(item.preview.additions) { page in
          VStack(alignment: .leading) {
            Text(verbatim: page.title ?? page.url.absoluteString)
            if let path = page.folderPath {
              Text(verbatim: path.joined(separator: " › ")).font(.caption)
            }
            Text(verbatim: page.url.absoluteString).font(.caption).foregroundStyle(.secondary)
          }
        }
        if let warning = browser.libraryWarning { Text(warning).font(.callout) }
        HStack {
          Spacer()
          Button("Cancel") { review = nil }.keyboardShortcut(.cancelAction).disabled(
            browser.savingBookmarkImport)
          Button("Import") {
            Task {
              if await browser.importBookmarks(item.preview, into: item.profile) { review = nil }
            }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(
            item.preview.additions.isEmpty || !browser.canImportBookmarks
              || browser.profile.id != item.profile.id)
        }
      }
      .padding().frame(minWidth: 420, minHeight: 280)
      .interactiveDismissDisabled(browser.savingBookmarkImport)
    }
  }
}
