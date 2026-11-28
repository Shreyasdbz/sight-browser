// SPDX-License-Identifier: MPL-2.0
import WebKit

/// Keeps a document-local edit flag and returns only fixed classifications to the browser.
@MainActor
enum PageReleaseSafety {
  enum Assessment {
    case clean(CGPoint)
    case blocked(String)
  }

  static let unavailable = "Page activity could not be verified"

  static func install(in configuration: WKWebViewConfiguration) {
    let source = """
      (() => {
        let edited = false, interacted = false, opaqueInteraction = false;
        globalThis.sightCanRestoreScroll = true;
        for (const type of ['wheel','touchmove','pointerdown','keydown']) {
          addEventListener(type, e => { if (e.isTrusted) globalThis.sightCanRestoreScroll = false; }, true);
        }
        for (const type of ['beforeinput','input','change','compositionstart','paste','cut','drop']) {
          addEventListener(type, () => { edited = true; }, true);
        }
        for (const type of ['pointerdown','keydown']) {
          addEventListener(type, event => {
            interacted = true;
            // Events from a closed shadow tree expose only its host. Treat interaction on
            // a possible host as unverifiable even when its internal control is invisible.
            if (event.target instanceof Element && event.target.matches(
                'article,aside,blockquote,body,div,footer,h1,h2,h3,h4,h5,h6,header,main,nav,p,section,span'))
              opaqueInteraction = true;
          }, true);
        }
        globalThis.sightReleaseStatus = () => {
          if (edited || document.designMode === 'on') return 'edits';
          if (opaqueInteraction || (interacted && document.scripts.length)) return 'interactive';
          if (document.contentType !== 'text/html' && document.contentType !== 'application/xhtml+xml')
            return 'unknown';
          if (!document.body || document.readyState !== 'complete') return 'unknown';
          const nodes = document.createTreeWalker(document.documentElement, NodeFilter.SHOW_ELEMENT);
          for (let node = nodes.currentNode, count = 0; node; node = nodes.nextNode()) {
            if (++count > 12000) return 'unknown';
            const tag = node.localName;
            if (['iframe','frame','object','embed','canvas'].includes(tag) || node.shadowRoot
                || tag.includes('-') || node.hasAttribute('is')) return 'embedded';
            if (node.isContentEditable || node.matches('[role~=textbox i],[role~=application i]')) return 'edits';
            if (tag === 'textarea' && node.value !== node.defaultValue) return 'edits';
            if (tag === 'input') {
              if (['checkbox','radio'].includes(node.type)) {
                if (node.checked !== node.defaultChecked || node.indeterminate) return 'edits';
              } else if (!['hidden','button','submit','reset','image'].includes(node.type)
                      && node.value !== node.defaultValue) return 'edits';
            }
            if (tag === 'select') {
              if (node.options.length > 1000) return 'unknown';
              const options = Array.from(node.options);
              if (node.multiple) {
                if (options.some(o => o.selected !== o.defaultSelected)) return 'edits';
              } else {
                const marked = options.map(o => o.defaultSelected).lastIndexOf(true);
                const initial = marked >= 0 ? marked : options.findIndex(o => !o.matches(':disabled'));
                if (node.selectedIndex !== initial) return 'edits';
              }
            }
            if ((tag === 'video' || tag === 'audio') && !node.paused && !node.ended) return 'media';
          }
          return [scrollX, scrollY];
        };
      })();
      """
    configuration.userContentController.addUserScript(WKUserScript(
      source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
  }

  static func inspect(_ view: WKWebView, url: URL) async -> Assessment {
    await withCheckedContinuation { continuation in
      let probe = Probe(continuation)
      probe.timeout = Task {
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { probe.finish(.blocked(unavailable)) }
      }
      view.requestMediaPlaybackState { [weak probe, weak view] state in
        guard let probe, let view else { return }
        guard state == .none || state == .paused else {
          probe.finish(.blocked("Media playback is active"))
          return
        }
        view.callAsyncJavaScript(
          "return location.href === expectedURL ? globalThis.sightReleaseStatus?.() : 'unknown';",
          arguments: ["expectedURL": url.absoluteString], in: nil, in: .defaultClient
        ) { [weak probe] result in
          let value = try? result.get()
          if let point = value as? [Double], point.count == 2,
            point.allSatisfy({ $0.isFinite && abs($0) <= Double(Int32.max) })
          {
            probe?.finish(.clean(CGPoint(x: point[0], y: point[1])))
            return
          }
          let reason: String
          switch value as? String {
          case "edits": reason = "Page may contain unsaved edits"
          case "interactive": reason = "Page may contain interactive work"
          case "embedded": reason = "Embedded content cannot be checked"
          case "media": reason = "Media playback is active"
          default: reason = unavailable
          }
          probe?.finish(.blocked(reason))
        }
      }
    }
  }

  /// A hung renderer must not prolong the timeout or retain the view through either callback.
  private final class Probe {
    var timeout: Task<Void, Never>?
    var continuation: CheckedContinuation<Assessment, Never>?

    init(_ continuation: CheckedContinuation<Assessment, Never>) { self.continuation = continuation }

    func finish(_ assessment: Assessment) {
      timeout?.cancel()
      timeout = nil
      continuation?.resume(returning: assessment)
      continuation = nil
    }
  }
}
