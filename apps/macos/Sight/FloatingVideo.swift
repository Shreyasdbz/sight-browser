// SPDX-License-Identifier: MPL-2.0
import WebKit

/// Temporarily presents the original top-level player inside its existing WebKit view.
@MainActor
final class FloatingVideo: NSObject, WKScriptMessageHandler {
  private static let world = WKContentWorld.world(name: "Sight Floating Video")
  private static let handler = "sightFloatingVideoEnded"
  private weak var view: WKWebView?
  private var token: String?
  private var pending: CheckedContinuation<Bool, Never>?
  private var timeout: Task<Void, Never>?
  var onEnded: (() -> Void)?
  var isActive: Bool { token != nil }

  func matches(_ request: String) -> Bool { token == request }

  func prepare(in view: WKWebView, url: URL, request: String) async -> Bool {
    guard token == nil, !Task.isCancelled else { return false }
    token = request
    self.view = view
    view.configuration.userContentController.add(self, contentWorld: Self.world, name: Self.handler)
    return await withCheckedContinuation { continuation in
      pending = continuation
      timeout = Task { [weak self] in
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, self?.token == request else { return }
        self?.end()
      }
      view.callAsyncJavaScript(Self.prepareScript,
        arguments: ["expected": url.absoluteString, "token": request],
        in: nil, in: Self.world
      ) { [weak self] result in
        guard let self, token == request else { return }
        guard (try? result.get()) as? Bool == true else { end(); return }
        timeout?.cancel()
        timeout = nil
        pending?.resume(returning: true)
        pending = nil
      }
    }
  }

  /// A late callback can only undo the matching request in the matching document.
  func end(notify: Bool = false) {
    guard let request = token else { return }
    let source = view
    token = nil
    view = nil
    timeout?.cancel()
    timeout = nil
    source?.configuration.userContentController.removeScriptMessageHandler(
      forName: Self.handler, contentWorld: Self.world)
    let restore = """
      if (globalThis.sightFloatPending === token) delete globalThis.sightFloatPending;
      globalThis.sightFloat?.end(token, false);
      """
    source?.callAsyncJavaScript(restore,
      arguments: ["token": request], in: nil, in: Self.world, completionHandler: nil)
    let waiting = pending
    pending = nil
    waiting?.resume(returning: false)
    if notify { onEnded?() }
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.frameInfo.isMainFrame, message.webView === view,
      let request = message.body as? String, request == token
    else { return }
    end(notify: true)
  }

  private static let prepareScript = """
    // A WKWebView just returned from a panel can have an attached native window
    // while its document viewport still measures 0×0. Wait only for that mount.
    if (!innerWidth || !innerHeight) {
      if (globalThis.sightFloatPending || globalThis.sightFloat || location.href !== expected) return false;
      globalThis.sightFloatPending = token;
      const deadline = performance.now() + 400;
      while ((!innerWidth || !innerHeight) && performance.now() < deadline) {
        await new Promise(resolve => setTimeout(resolve, 16));
        if (globalThis.sightFloatPending !== token) return false;
      }
      delete globalThis.sightFloatPending;
      if (!innerWidth || !innerHeight) return false;
    }
    if (location.href !== expected || !document.body || document.fullscreenElement ||
        document.querySelector('dialog:modal, :popover-open') || globalThis.sightFloat) return false;
    let video = null, bestPlaying = false, bestArea = 0;
    for (const candidate of document.querySelectorAll('video')) {
      if (candidate.readyState < 2 || candidate.ended || candidate.error || !candidate.videoWidth ||
          candidate.disablePictureInPicture || candidate.hasAttribute('popover') ||
          !candidate.showPopover || (candidate.webkitPresentationMode && candidate.webkitPresentationMode !== 'inline') ||
          !candidate.checkVisibility({opacityProperty:true, visibilityProperty:true}) ||
          candidate.closest('[inert],[hidden]')) continue;
      const box = candidate.getBoundingClientRect();
      const area = Math.max(0, Math.min(innerWidth, box.right) - Math.max(0, box.left)) *
                   Math.max(0, Math.min(innerHeight, box.bottom) - Math.max(0, box.top));
      const playing = !candidate.paused;
      if (area > 0 && (!video || (playing && !bestPlaying) || (playing === bestPlaying && area > bestArea))) {
        video = candidate; bestPlaying = playing; bestArea = area;
      }
    }
    if (!video) return false;
    const siblings = [];
    for (let node = video; node.parentElement && node !== document.body; node = node.parentElement) {
      for (const sibling of node.parentElement.children) {
        if (sibling !== node && !sibling.inert && sibling instanceof HTMLElement) siblings.push(sibling);
        if (siblings.length > 2000) return false;
      }
    }
    const originalParent = video.parentElement, originalStyle = video.getAttribute('style');
    const hadControls = video.controls, style = video.style, changedSiblings = [];
    const savedStyles = document.createElement('span').style;
    const floatedStyles = document.createElement('span').style;
    savedStyles.cssText = style.cssText;
    const properties = {position:'fixed', inset:'0', width:'100vw', height:'100vh',
      'min-width':'0', 'min-height':'0', 'max-width':'none', 'max-height':'none',
      margin:'0', padding:'0', border:'0', 'border-radius':'0', 'box-sizing':'border-box',
      'object-fit':'contain', 'object-position':'center', background:'black', transform:'none',
      visibility:'visible', opacity:'1', filter:'none', 'clip-path':'none', 'pointer-events':'auto'};
    const events = new AbortController();
    let appliedStyle, observer;
    const end = (id, notify) => {
      if (id !== token || globalThis.sightFloat?.token !== token) return;
      delete globalThis.sightFloat;
      events.abort();
      observer?.disconnect();
      if (video.matches(':popover-open')) video.hidePopover();
      if (video.getAttribute('popover') === 'manual') video.removeAttribute('popover');
      if (!hadControls && video.controls) video.removeAttribute('controls');
      if (video.getAttribute('style') === appliedStyle) {
        if (originalStyle === null) video.removeAttribute('style');
        else video.setAttribute('style', originalStyle);
      } else {
        for (const key of new Set([...savedStyles, ...floatedStyles])) {
          const original = savedStyles.getPropertyValue(key), priority = savedStyles.getPropertyPriority(key);
          const applied = floatedStyles.getPropertyValue(key), appliedPriority = floatedStyles.getPropertyPriority(key);
          if ((original !== applied || priority !== appliedPriority) && style.getPropertyValue(key) === applied
              && style.getPropertyPriority(key) === appliedPriority) style.setProperty(key, original, priority);
        }
      }
      for (const sibling of changedSiblings) {
        if (sibling.getAttribute('inert') === token) sibling.removeAttribute('inert');
      }
      if (notify) window.webkit.messageHandlers.sightFloatingVideoEnded.postMessage(token);
    };
    globalThis.sightFloat = {token, end};
    try {
      for (const [key, value] of Object.entries(properties)) style.setProperty(key, value, 'important');
      appliedStyle = video.getAttribute('style');
      floatedStyles.cssText = style.cssText;
      video.setAttribute('popover', 'manual');
      video.showPopover();
      const box = video.getBoundingClientRect();
      if (!video.matches(':popover-open') || Math.abs(box.width - innerWidth) > 2 ||
          Math.abs(box.height - innerHeight) > 2) { end(token, false); return false; }
      if (!hadControls) video.controls = true;
      for (const sibling of siblings) {
        if (!sibling.inert) { changedSiblings.push(sibling); sibling.setAttribute('inert', token); }
      }
      const stop = () => end(token, true);
      for (const event of ['ended','emptied','error']) video.addEventListener(event, stop, {signal:events.signal});
      video.addEventListener('toggle', () => { if (!video.matches(':popover-open')) stop(); }, {signal:events.signal});
      document.addEventListener('beforetoggle', event => {
        if (event.target !== video && event.newState === 'open' && event.target.matches('dialog,[popover]')) stop();
      }, {capture:true, signal:events.signal});
      document.addEventListener('fullscreenchange', () => { if (document.fullscreenElement) stop(); }, {signal:events.signal});
      video.addEventListener('webkitpresentationmodechanged', () => {
        if (video.webkitPresentationMode !== 'inline') stop();
      }, {signal:events.signal});
      addEventListener('pagehide', stop, {once:true, signal:events.signal});
      observer = new MutationObserver(() => {
        if (!video.isConnected || video.parentElement !== originalParent || video.ownerDocument !== document) stop();
      });
      observer.observe(document.documentElement, {childList:true, subtree:true});
      return true;
    } catch { end(token, false); return false; }
    """
}
