// SPDX-License-Identifier: MPL-2.0
import WebKit

/// The displayed view owns zoom, including when Reader replaces a tab's original page.
@MainActor
protocol PageZooming {
  func increasePageZoom()
  func decreasePageZoom()
  func resetPageZoom()
}

extension WKWebView: PageZooming {
  func increasePageZoom() { pageZoom = min(3, max(0.5, pageZoom + 0.1)) }
  func decreasePageZoom() { pageZoom = min(3, max(0.5, pageZoom - 0.1)) }
  func resetPageZoom() { pageZoom = 1 }
}

enum PageFindResult: Equatable {
  case match, noMatches
  case position(Int, of: Int)

  var label: String {
    switch self {
    case .match: "Match found"
    case .noMatches: "No matches"
    case .position(let index, let count): "\(index) of \(count)"
    }
  }
}

/// Operates on the displayed document, including Reader and local document views.
/// A nil result means the document or request was retired.
@MainActor
protocol PageFinding: AnyObject {
  func findMatches(_ text: String, backwards: Bool, matchCase: Bool) async -> PageFindResult?
  func clearPageFind()
}

extension WKWebView: PageFinding {
  private static let findFocusWorld = WKContentWorld.world(name: "Sight Find Focus")

  // The closure and selection stay in WebKit's isolated world, including in private windows.
  static let captureFocusedElement = """
      let editor = document.activeElement;
      while (editor?.shadowRoot?.activeElement) editor = editor.shadowRoot.activeElement;
      if (!editor) return;
      let restoreSelection;
      if (editor instanceof HTMLTextAreaElement || editor instanceof HTMLInputElement) {
        if (editor.disabled || editor.readOnly) return;
        if (editor instanceof HTMLInputElement &&
            !['text','search','url','email','tel','password','number'].includes(editor.type)) return;
        const start = editor.selectionStart, end = editor.selectionEnd, direction = editor.selectionDirection;
        restoreSelection = () => {
          if (start !== null) editor.setSelectionRange(start, end, direction || 'none');
        };
      } else if (editor.isContentEditable) {
        const selection = getSelection();
        if (!selection?.rangeCount || !editor.contains(selection.anchorNode) ||
            !editor.contains(selection.focusNode)) return;
        const range = selection.getRangeAt(0).cloneRange();
        restoreSelection = () => {
          if (editor.contains(range.commonAncestorContainer)) getSelection().addRange(range);
        };
      } else if (editor instanceof HTMLAnchorElement) {
        restoreSelection = () => {};
      } else return;
      return () => {
        if (!editor.isConnected || editor.ownerDocument !== document) return;
        getSelection()?.removeAllRanges();
        editor.focus({preventScroll: true});
        restoreSelection();
      };
      """

  /// Keep the editing selection inside its document while the native Find field owns the keyboard.
  func rememberFindEditor() {
    let script = "globalThis.restoreFindEditor = (() => { " + Self.captureFocusedElement + " })();"
    callAsyncJavaScript(script, arguments: [:], in: nil, in: Self.findFocusWorld, completionHandler: nil)
  }

  /// Drop the saved selection on every exit, applying it only after explicit dismissal.
  func finishFindEditing(restore: Bool) {
    let script = """
      const action = globalThis.restoreFindEditor;
      delete globalThis.restoreFindEditor;
      if (restore) action?.();
      """
    callAsyncJavaScript(script, arguments: ["restore": restore], in: nil, in: Self.findFocusWorld,
                        completionHandler: nil)
  }

  func findMatches(_ text: String, backwards: Bool, matchCase: Bool) async -> PageFindResult? {
    let configuration = WKFindConfiguration()
    configuration.caseSensitive = matchCase
    configuration.backwards = backwards
    configuration.wraps = true
    return await withCheckedContinuation { reply in
      find(text, configuration: configuration) { result in
        reply.resume(returning: result.matchFound ? .match : .noMatches)
      }
    }
  }

  func clearPageFind() { find("", configuration: WKFindConfiguration()) { _ in } }
}

/// The live tab owns output mute. A nil state means its renderer is unavailable.
@MainActor
protocol PageAudioMuting: AnyObject {
  var outputMuted: Bool? { get }
  func setOutputMuted(_ muted: Bool)
}

enum NavigationChange {
  case started
  case committed(URL, String?, restoring: Bool)
  case finished(URL, String?)
  case sameDocument(URL, String?)
  case titleChanged(URL, String?)
  case failed(String)
  case loadEnded(settledURL: URL?)
  case terminated
}

/// The window owns tab identity. The adapter owns the live view and navigation history.
@MainActor
protocol NavigationPage: AnyObject {
  var windowOwner: BrowserController.PageOwner? { get set }
  var instanceID: UUID { get }
  var contentView: NSView { get }
  /// Live main-frame address for page actions after the engine has settled.
  var settledDocumentURL: URL? { get }
  var paletteText: String? { get }
  func invalidatePaletteText()
  func capturePaletteText(for url: URL, updated: @escaping @MainActor () -> Void)
  var canGoBack: Bool { get }
  var canGoForward: Bool { get }
  func open(_ url: URL, restoring: Bool)
  func goBack()
  func goForward()
  @discardableResult func reload() -> Bool
  /// Revalidate the committed document using the engine’s origin reload policy.
  func reloadFromOrigin()
  func stop()
  func close()
}

extension PageDriver: NavigationPage {
  var contentView: NSView { displayedView }
  var settledDocumentURL: URL? { webView.isLoading ? nil : webView.url }
  var canGoBack: Bool { webView.canGoBack }
  var canGoForward: Bool { webView.canGoForward }
  func close() {}
}

#if DEBUG && SIGHT_CHROMIUM_STUDY
import SightCEF

extension SightCEFPage: PageZooming, PageFinding {
  func findMatches(_ text: String, backwards: Bool, matchCase: Bool) async -> PageFindResult? {
    await withCheckedContinuation { reply in
      findText(text, backwards: backwards, matchCase: matchCase) { count, ordinal in
        if count < 0 { reply.resume(returning: nil) }
        else if count == 0 { reply.resume(returning: .noMatches) }
        else if (1...count).contains(ordinal) { reply.resume(returning: .position(ordinal, of: count)) }
        else { reply.resume(returning: .match) }
      }
    }
  }
}

@MainActor
@Observable
final class ChromiumPage: NavigationPage, PageAudioMuting {
  private(set) var outputMuted: Bool?

  func setOutputMuted(_ muted: Bool) {
    native.setOutputMuted(muted)
    outputMuted = native.outputMuteState?.boolValue
  }

  var windowOwner: BrowserController.PageOwner?
  let instanceID: UUID
  private let native: SightCEFPage
  private var restoring = false
  private var committed: URL?
  private var lastAddress: URL?
  private(set) var paletteText: String?

  func invalidatePaletteText() {
    native.cancelPaletteText()
    paletteText = nil
  }

  func capturePaletteText(for url: URL, updated: @escaping @MainActor () -> Void) {
    guard url == settledDocumentURL else { return }
    native.readPaletteText(PalettePageText.reader) { [weak self] text in
      guard let self, let text, url == settledDocumentURL else { return }
      paletteText = text
      updated()
    }
  }

  var contentView: NSView { native }
  var settledDocumentURL: URL? { native.settledDocumentURL }
  var canGoBack: Bool { native.canGoBack }
  var canGoForward: Bool { native.canGoForward }

  init(instanceID: UUID, context: SightCEFContext, onLinkTab: @escaping (URL, Bool) -> Void,
       onDownload: @escaping (SightCEFDownload, String) -> Void, publish: @escaping (NavigationChange) -> Void) {
    self.instanceID = instanceID
    native = SightCEFPage(context: context)
    native.linkTabRequested = onLinkTab
    native.downloadRequested = onDownload
    native.changed = { [weak self] event, value in
      guard let self else { return }
      outputMuted = native.outputMuteState?.boolValue
      switch event {
      case .committed:
        guard let value, let url = URL(string: value), url != committed else { return }
        let withinDocument = !restoring && committed != nil && native.settledDocumentURL == url
        committed = url
        lastAddress = url
        publish(withinDocument ? .sameDocument(url, nil) : .committed(url, nil, restoring: restoring))
        restoring = false
      case .title:
        if let committed { publish(.titleChanged(committed, value)) }
      case .loading: publish(.started)
      case .idle: publish(.loadEnded(settledURL: native.settledDocumentURL))
      case .failed: publish(.failed("The Chromium development tab could not load this fixture."))
      case .terminated:
        committed = nil
        publish(.terminated)
      @unknown default: break
      }
    }
  }

  func open(_ url: URL, restoring: Bool) {
    self.restoring = restoring
    lastAddress = url
    native.open(url)
  }
  func goBack() { native.goBack() }
  func goForward() { native.goForward() }
  func reload() -> Bool {
    if committed != nil {
      native.reload(ignoringCache: false)
    } else if let lastAddress {
      open(lastAddress, restoring: false)
    } else {
      return false
    }
    return true
  }
  func reloadFromOrigin() {
    if committed != nil { native.reload(ignoringCache: true) }
  }
  func stop() { native.stop() }
  func close() {
    native.close()
    outputMuted = nil
  }
}
#endif
