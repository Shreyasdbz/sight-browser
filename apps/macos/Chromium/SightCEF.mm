// SPDX-License-Identifier: MPL-2.0
#import "SightCEF.h"
#import "ChromiumPaletteText.h"
#import "ChromiumCookieDomains.h"
#import "ChromiumStorageInspection.h"
#import "ChromiumDownloads.h"
#import "ChromiumStorage.h"
#import <crt_externs.h>
#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_client.h"
#include "include/wrapper/cef_library_loader.h"
#include <algorithm>
#include <atomic>
#include <charconv>
#include <deque>
#include <memory>

namespace {
bool pumping;
bool quitAfterPump;
}

@interface SightCEFApplication : NSApplication<CefAppProtocol>
@property(nonatomic, assign, getter=isHandlingSendEvent) BOOL handlingSendEvent;
@end
@implementation SightCEFApplication
@synthesize handlingSendEvent = _handlingSendEvent;
- (void)terminate:(id)sender {
  // A Quit key event may arrive inside CefDoMessageLoopWork. AppKit waits in a nested
  // run loop for our termination reply, which needs that CEF call to return first.
  if (pumping) { quitAfterPump = true; return; }
  [super terminate:sender];
}
- (void)sendEvent:(NSEvent *)event {
  CefScopedSendingEvent scope;
  [super sendEvent:event];
}
@end

namespace {
std::unique_ptr<CefScopedLibraryLoader> loader;
ChromiumStorage storage;
NSInteger fixturePort;
NSUInteger browserCount;
bool partitionFixture;
bool initialized;
bool globalDownloadDirectoryReady;
NSTimer *pumpTimer;
void (^shutdownCompletion)(void);

void finishShutdownIfReady() {
  if (browserCount || !shutdownCompletion) return;
  // OnBeforeClose must return before shutting down the runtime.
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!initialized || browserCount || !shutdownCompletion) return;
    initialized = false;
    globalDownloadDirectoryReady = false;
    [pumpTimer invalidate];
    pumpTimer = nil;
    CefShutdown();
    loader.reset();
    storage.finish();
    auto completion = shutdownCompletion;
    shutdownCompletion = nil;
    completion();
  });
}

// Native Chromium also produces work without a new scheduling callback (including IPC).
// Match the maximum wait used by CEF's external AppKit pump.
void schedulePump(int64_t delay) {
  if (!initialized) return;
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:std::clamp<int64_t>(delay, 0, 33) / 1000.0];
  if (pumpTimer && [pumpTimer.fireDate compare:deadline] != NSOrderedDescending) return;
  [pumpTimer invalidate];
  pumpTimer = [[NSTimer alloc] initWithFireDate:deadline interval:0 repeats:NO block:^(NSTimer *) {
    pumpTimer = nil;
    if (!pumping) {
      pumping = true;
      CefDoMessageLoopWork();
      pumping = false;
    }
    schedulePump(33);
    if (quitAfterPump && !pumping) {
      quitAfterPump = false;
      [NSApp terminate:nil];
    }
  }];
  [NSRunLoop.mainRunLoop addTimer:pumpTimer forMode:NSRunLoopCommonModes];
}

// Chromium may start its intermediate file before it offers the transfer to Sight.
// Pin that file to the same leased scratch as the approved transfer.
bool configureDownloadDirectory(CefRefPtr<CefRequestContext> context) {
  NSURL *directory = storage.downloadDirectory();
  if (!context || !directory) return false;
  constexpr char key[] = "download.default_directory";
  CefString path(directory.path.fileSystemRepresentation);
  CefRefPtr<CefValue> desired = CefValue::Create();
  CefString error;
  if (!desired || !desired->SetString(path) || !context->SetPreference(key, desired, error)) return false;
  CefRefPtr<CefValue> actual = context->GetPreference(key);
  return actual && actual->GetType() == VTYPE_STRING && actual->GetString() == path;
}

class Runtime final : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
  void OnContextInitialized() override {
    globalDownloadDirectoryReady = configureDownloadDirectory(CefRequestContext::GetGlobalContext());
  }
  void OnBeforeCommandLineProcessing(const CefString&, CefRefPtr<CefCommandLine> args) override {
    args->AppendSwitch("disable-extensions");
    args->AppendSwitch("disable-background-networking");
    storage.configureCommandLine(*args);
  }
  void OnScheduleMessagePumpWork(int64_t delay) override {
    dispatch_async(dispatch_get_main_queue(), ^{ schedulePump(delay); });
  }
 private:
  IMPLEMENT_REFCOUNTING(Runtime);
};

bool fixtureURL(NSURL *url) {
  bool allowedHost = [url.host isEqual:@"127.0.0.1"] ||
      (partitionFixture && ([url.host isEqual:@"a.localhost"] || [url.host isEqual:@"b.localhost"]));
  return [url.scheme.lowercaseString isEqual:@"http"] && allowedHost
      && url.port.integerValue == fixturePort && !url.user && !url.password;
}
NSString *nativeString(const CefString& text) {
  return [NSString stringWithUTF8String:text.ToString().c_str()];
}
}

BOOL SightCEFStart(void) {
  const char *port = getenv("SIGHT_CHROMIUM_FIXTURE_PORT");
  if (!port) return NO;
  const char *end = port + strlen(port);
  auto parsed = std::from_chars(port, end, fixturePort);
  if (parsed.ec != std::errc() || parsed.ptr != end || fixturePort < 1 || fixturePort > 65535) return NO;
  if (!storage.prepare()) return NO;
#if !SIGHT_CEF_STORAGE_QUALIFICATION
  const char *partitions = getenv("SIGHT_CHROMIUM_PARTITION_FIXTURE");
  partitionFixture = partitions && strcmp(partitions, "1") == 0;
#endif
  [SightCEFApplication sharedApplication];
  if (![NSApp conformsToProtocol:@protocol(CefAppProtocol)]) {
    storage.finish();
    return NO;
  }
  loader = std::make_unique<CefScopedLibraryLoader>();
  if (!loader->LoadInMain()) {
    storage.finish();
    return NO;
  }
  CefMainArgs args(*_NSGetArgc(), *_NSGetArgv());
  CefSettings settings;
  settings.windowless_rendering_enabled = true;
  settings.external_message_pump = true;
  settings.command_line_args_disabled = true;
  settings.log_severity = LOGSEVERITY_DISABLE;
  NSString *frameworks = NSBundle.mainBundle.privateFrameworksPath;
  CefString(&settings.browser_subprocess_path) =
      [frameworks stringByAppendingPathComponent:@"cefclient Helper.app/Contents/MacOS/cefclient Helper"].fileSystemRepresentation;
  storage.configure(settings);
  initialized = CefInitialize(args, settings, new Runtime(), nullptr);
  if (initialized) schedulePump(0);
  else storage.finish();
  return initialized;
}

NSURL *SightCEFDownloadDirectory(void) {
  return initialized ? storage.downloadDirectory() : nil;
}

void SightCEFShutdown(void (^finished)(void)) {
  shutdownCompletion = finished;
  finishShutdownIfReady();
}

namespace {
class FixtureRequests final : public CefRequestContextHandler, public CefResourceRequestHandler {
 public:
  void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
    downloadDirectoryReady_ = globalDownloadDirectoryReady && configureDownloadDirectory(context);
  }
  bool ready() const { return downloadDirectoryReady_.load(); }
  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
      CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest>, bool, bool,
      const CefString&, bool&) override { return this; }
  ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                   CefRefPtr<CefRequest> request, CefRefPtr<CefCallback>) override {
    return ready() && fixtureURL([NSURL URLWithString:nativeString(request->GetURL())]) ? RV_CONTINUE : RV_CANCEL;
  }
 private:
  std::atomic<bool> downloadDirectoryReady_{false};
  IMPLEMENT_REFCOUNTING(FixtureRequests);
};
}

@implementation SightCEFContext {
 @public CefRefPtr<CefRequestContext> context;
 @public CefRefPtr<FixtureRequests> requests;
}
- (instancetype)initWithProfile:(NSString *)profile {
  if ((self = [super init])) {
    CefRequestContextSettings settings;
    if (profile.length) CefString(&settings.cache_path) = std::string(storage.root().UTF8String) + "/" + profile.UTF8String;
    requests = new FixtureRequests();
    context = CefRequestContext::CreateContext(settings, requests);
  }
  return self;
}
- (void)visitCookieDomainsDeleting:(NSSet<NSString *> *)domains
                        completion:(void (^)(NSDictionary<NSString *, NSNumber *> *))completion {
  VisitChromiumCookieDomains(context, domains, completion);
}
- (void)visitStorage:(SightCEFStorageKind)kind deleting:(NSSet<NSString *> *)keys completion:(void (^)(NSArray<NSDictionary<NSString *, NSString *> *> *))completion {
  if (!initialized || shutdownCompletion) { completion(nil); return; }
  ++browserCount;
  VisitChromiumStorage(context, kind, keys, completion, ^{
    --browserCount;
    finishShutdownIfReady();
  });
}
@end

@interface SightCEFPage ()
- (void)created:(CefRefPtr<CefBrowser>)browser;
- (void)creationFailed;
- (void)finishClosingIfReady;
- (void)finishFind:(int)identifier count:(int)count active:(int)active;
@property(nonatomic) BOOL hasLoadedDocument;
@property(nonatomic) BOOL renderViewReady;
@property(nonatomic) BOOL keepOutputMuted;
@property(nonatomic, readonly) BOOL closing;
@end

namespace {
class PageClient final : public CefClient, public CefLifeSpanHandler, public CefLoadHandler, public CefFindHandler,
                         public CefDisplayHandler, public CefRequestHandler, public CefContextMenuHandler {
 public:
  PageClient(SightCEFPage *page, CefRefPtr<ChromiumDownloads> downloads) : page_(page), downloads_(downloads) {}
  ~PageClient() override {
    // CEF's async CreateBrowser can queue successfully, then discard the client
    // if native browser creation fails. No lifespan callbacks run in that case.
    SightCEFPage *uncreated = page_;
    if (uncreated) dispatch_async(dispatch_get_main_queue(), ^{
      [uncreated creationFailed];
      --browserCount;
      finishShutdownIfReady();
    });
  }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  void OnFindResult(CefRefPtr<CefBrowser>, int identifier, int count, const CefRect&, int active,
                    bool finalUpdate) override {
    if (finalUpdate) [page_ finishFind:identifier count:count active:active];
  }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return downloads_; }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override { [page_ created:browser]; }
  bool DoClose(CefRefPtr<CefBrowser> browser) override {
    // Alloy's default would send performClose: to the whole Sight window. Releasing
    // just the CEF-owned child view completes this tab's close on macOS.
    if (page_.closing) {
      NSView *child = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
      dispatch_async(dispatch_get_main_queue(), ^{ [child removeFromSuperview]; });
    }
    return true;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser>) override {
    page_.renderViewReady = NO;
    page_.hasLoadedDocument = NO;
    [page_ clearPageFind];
    downloads_->browserGone();
    page_ = nil;
    --browserCount;
    finishShutdownIfReady();
  }
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString&,
                     const CefString&, WindowOpenDisposition, bool, const CefPopupFeatures&,
                     CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&,
                     CefRefPtr<CefDictionaryValue>&, bool*) override { return true; }
  void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                           CefRefPtr<CefContextMenuParams>, CefRefPtr<CefMenuModel> menu) override {
    menu->Clear();
  }
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString& target,
                        WindowOpenDisposition disposition, bool gesture) override {
    if (disposition != CEF_WOD_NEW_FOREGROUND_TAB && disposition != CEF_WOD_NEW_BACKGROUND_TAB)
      return false;
    NSURL *url = [NSURL URLWithString:nativeString(target)];
    if (gesture && !page_.closing && fixtureURL(url) && page_.linkTabRequested)
      page_.linkTabRequested(url, disposition == CEF_WOD_NEW_FOREGROUND_TAB);
    return true;
  }
  bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                      bool, bool) override {
    return page_.closing || !fixtureURL([NSURL URLWithString:nativeString(request->GetURL())]);
  }
  void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool loading, bool, bool) override {
    if (loading) [page_ clearPageFind];
    notify(loading ? SightCEFEventLoading : SightCEFEventIdle, nil);
  }
  void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType) override {
    if (!frame->IsMain()) return;
    // A recovered document can reset mute after OnRenderViewReady, at navigation commit.
    if (page_.keepOutputMuted && !page_.closing) browser->GetHost()->SetAudioMuted(true);
    page_.hasLoadedDocument = NO;
    [page_ clearPageFind];
  }
  void OnLoadEnd(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, int status) override {
    if (frame->IsMain())
      page_.hasLoadedDocument = status > 0 && fixtureURL([NSURL URLWithString:nativeString(frame->GetURL())]);
  }
  void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& url) override {
    if (!frame->IsMain()) return;
    NSString *address = nativeString(url);
    if (fixtureURL([NSURL URLWithString:address])) notify(SightCEFEventCommitted, address);
  }
  void OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) override {
    notify(SightCEFEventTitle, nativeString(title));
  }
  void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode code,
                   const CefString&, const CefString&) override {
    if (frame->IsMain() && code != ERR_ABORTED) notify(SightCEFEventFailed, nil);
  }
  void OnRenderViewReady(CefRefPtr<CefBrowser>) override { page_.renderViewReady = YES; }
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int, const CefString&) override {
    page_.renderViewReady = NO;
    page_.hasLoadedDocument = NO;
    [page_ clearPageFind];
    downloads_->cancelAll();
    notify(SightCEFEventTerminated, nil);
  }
 private:
  void notify(SightCEFEvent event, NSString *value) {
    auto changed = page_.changed;
    if (changed) changed(event, value);
  }
  SightCEFPage *__strong page_;
  CefRefPtr<ChromiumDownloads> downloads_;
  IMPLEMENT_REFCOUNTING(PageClient);
};
}

struct PageFindStep {
  BOOL backwards;
  void (^completion)(NSInteger, NSInteger);
};

@implementation SightCEFPage {
  SightCEFContext *_context;
  CefRefPtr<CefBrowser> _browser;
  CefRefPtr<CefRegistration> _paletteReader;
  NSUInteger _paletteGeneration;
  CefRefPtr<ChromiumDownloads> _downloads;
  NSURL *_pending;
  BOOL _creating;
  BOOL _closed;
  NSString *_findText;
  BOOL _findMatchCase;
  std::deque<PageFindStep> _findSteps;
  BOOL _finding;
  int _lastFindID;
}
- (instancetype)initWithContext:(SightCEFContext *)context {
  if ((self = [super initWithFrame:NSMakeRect(0, 0, 640, 420)])) {
    _context = context;
    _lastFindID = -1;
    __weak SightCEFPage *page = self;
    _downloads = new ChromiumDownloads(self, fixtureURL, ^{ [page finishClosingIfReady]; });
  }
  return self;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (_browser && !_closed) {
    // A retained tab leaves the native window between selections. Recreate its
    // platform accessibility tree against the current AppKit window.
    _browser->GetHost()->SetAccessibilityState(self.window ? STATE_ENABLED : STATE_DISABLED);
  }
  [self startIfAttached];
}
- (void)startIfAttached {
  if (!self.window || !_pending || _creating || _browser || _closed) return;
  // Passing a null request context asks CEF to use its persistent global profile.
  if (!_context || !_context->context) { [self creationFailed]; return; }
  CefWindowInfo info;
  info.SetAsChild((__bridge void *)self, CefRect(0, 0, self.bounds.size.width, self.bounds.size.height));
  _creating = YES;
  ++browserCount;
  // Alloy loads a supplied initial URL even if the tab was stopped or closed
  // during creation. Submit only the current pending navigation in created:.
  CefBrowserHost::CreateBrowser(info, new PageClient(self, _downloads), CefString(),
                                CefBrowserSettings(), nullptr, _context->context);
}
- (void)creationFailed {
  _creating = NO;
  _pending = nil;
  if (self.changed) self.changed(SightCEFEventFailed, nil);
}
- (void)created:(CefRefPtr<CefBrowser>)browser {
  _creating = NO;
  if (_closed) { browser->GetHost()->CloseBrowser(true); return; }
  _browser = browser;
  if (!_context->requests->ready()) { [self creationFailed]; return; }
  browser->GetHost()->SetAccessibilityState(STATE_ENABLED);
  NSView *child = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
  child.frame = self.bounds;
  child.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [self setAccessibilityElement:YES];
  [self setAccessibilityRole:NSAccessibilityGroupRole];
  self.accessibilityIdentifier = browser->GetHost()->GetRuntimeStyle() == CEF_RUNTIME_STYLE_ALLOY
      ? @"chromium-page-alloy" : @"chromium-page-chrome";
  if (_pending) [self openURL:_pending];
}
- (void)openURL:(NSURL *)url {
  if (_closed) return;
  if (!fixtureURL(url) || (_browser && !_context->requests->ready())) {
    if (self.changed) self.changed(SightCEFEventFailed, nil);
    return;
  }
  [self clearPageFind];
  if (_browser) { _browser->GetMainFrame()->LoadURL(url.absoluteString.UTF8String); _pending = nil; }
  else { _pending = url; [self startIfAttached]; }
}
- (NSURL *)settledDocumentURL {
  if (_closed || !_browser || !self.hasLoadedDocument || _browser->IsLoading()) return nil;
  auto frame = _browser->GetMainFrame();
  if (!frame || !frame->IsValid()) return nil;
  NSURL *url = [NSURL URLWithString:nativeString(frame->GetURL())];
  return fixtureURL(url) ? url : nil;
}
- (NSNumber *)outputMuteState {
  if (_closed || !_browser || !self.renderViewReady) return nil;
  return @(_browser->GetHost()->IsAudioMuted());
}
- (void)setOutputMuted:(BOOL)muted {
  if (_closed || !_browser || !self.renderViewReady) return;
  auto host = _browser->GetHost();
  host->SetAudioMuted(muted);
  self.keepOutputMuted = host->IsAudioMuted();
}
- (BOOL)canGoBack { return _browser && _browser->CanGoBack(); }
- (BOOL)canGoForward { return _browser && _browser->CanGoForward(); }
- (void)goBack {
  if (!self.canGoBack) return;
  [self clearPageFind];
  _browser->GoBack();
}
- (void)goForward {
  if (!self.canGoForward) return;
  [self clearPageFind];
  _browser->GoForward();
}
- (void)reloadIgnoringCache:(BOOL)ignoringCache {
  if (!_browser) return;
  [self clearPageFind];
  if (ignoringCache) _browser->ReloadIgnoreCache();
  else _browser->Reload();
}
- (void)cancelPaletteText {
  ++_paletteGeneration;
  if (!_paletteReader) return;
  // CEF observers on this browser share a protocol session. End our short subscription
  // even when navigation cancels the reader before its result arrives.
  if (_browser && _browser->IsValid())
    _browser->GetHost()->ExecuteDevToolsMethod(0, "Runtime.disable", nullptr);
  _paletteReader = nullptr;
}
- (void)readPaletteText:(NSString *)reader completion:(void (^)(NSString *))completion {
  [self cancelPaletteText];
  NSURL *url = self.settledDocumentURL;
  if (!url || !_context || _context->context->GetCachePath().empty()) return;
  auto entry = _browser->GetHost()->GetVisibleNavigationEntry();
  if (!entry || entry->GetHttpStatusCode() < 200 || entry->GetHttpStatusCode() >= 300) return;
  NSUInteger generation = _paletteGeneration;
  __weak SightCEFPage *weakPage = self;
  _paletteReader = ReadChromiumPaletteText(_browser, reader, ^(NSString *text) {
    // Drop the registration after the CEF observer has returned to its caller.
    dispatch_async(dispatch_get_main_queue(), ^{
      SightCEFPage *page = weakPage;
      if (!page || generation != page->_paletteGeneration) return;
      [page cancelPaletteText];
      if ([page.settledDocumentURL isEqual:url]) completion(text);
    });
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    SightCEFPage *page = weakPage;
    if (page && generation == page->_paletteGeneration) [page cancelPaletteText];
  });
}
- (void)findText:(NSString *)text backwards:(BOOL)backwards matchCase:(BOOL)matchCase
      completion:(void (^)(NSInteger, NSInteger))completion {
  // FindTabHelper removes CR before deciding whether to start a new session. A CR-only
  // query produces no OnFindResult and must complete here.
  NSString *query = [text stringByReplacingOccurrencesOfString:@"\r" withString:@""];
  if (!_browser || _closed || !self.hasLoadedDocument || _browser->IsLoading() || !query.length) {
    [self clearPageFind];
    completion(-1, 0);
    return;
  }
  if (![_findText isEqualToString:query] || _findMatchCase != matchCase) {
    [self clearPageFind];
    _findText = [query copy];
    _findMatchCase = matchCase;
  }
  _findSteps.push_back({backwards, [completion copy]});
  [self startNextFind];
}
- (void)startNextFind {
  if (_finding || _findSteps.empty()) return;
  _finding = YES;
  // Use UTF-16 with an explicit length to preserve every NSString code unit.
  std::u16string query(_findText.length, 0);
  [_findText getCharacters:reinterpret_cast<unichar *>(query.data()) range:NSMakeRange(0, query.size())];
  _browser->GetHost()->Find(CefString(query), !_findSteps.front().backwards, _findMatchCase, true);
}
- (void)finishFind:(int)identifier count:(int)count active:(int)active {
  // CEF supplies an ID only with the reply. Submit same-query steps one at a time
  // so a delayed initial Find cannot coalesce the next step or consume its callback.
  if (!_finding || identifier <= _lastFindID) return;
  _lastFindID = identifier;
  auto reply = _findSteps.front().completion;
  _findSteps.pop_front();
  _finding = NO;
  reply(count, active);
  [self startNextFind];
}
- (void)clearPageFind {
  if (!_findText) return;
  _findText = nil;
  _finding = NO;
  std::deque<PageFindStep> cancelled;
  _findSteps.swap(cancelled);
  if (_browser) _browser->GetHost()->StopFinding(true);
  // A caller may start another search from its cancellation callback. Finish
  // installing the replacement session before allowing that reentrant call.
  for (const auto& step : cancelled) {
    auto reply = step.completion;
    dispatch_async(dispatch_get_main_queue(), ^{ reply(-1, 0); });
  }
}
- (void)increasePageZoom { if (_browser) _browser->GetHost()->Zoom(CEF_ZOOM_COMMAND_IN); }
- (void)decreasePageZoom { if (_browser) _browser->GetHost()->Zoom(CEF_ZOOM_COMMAND_OUT); }
- (void)resetPageZoom { if (_browser) _browser->GetHost()->Zoom(CEF_ZOOM_COMMAND_RESET); }
- (void)stop {
  _pending = nil;
  if (_browser) _browser->StopLoad();
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder {
  if (!_browser) return NO;
  _browser->GetHost()->SetFocus(true);
  return YES;
}
- (BOOL)closing { return _closed; }
- (void)closePage {
  _closed = YES;
  [self cancelPaletteText];
  [self clearPageFind];
  _pending = nil;
  self.changed = nil;
  self.downloadRequested = nil;
  _downloads->close();
  [self finishClosingIfReady];
}
- (void)finishClosingIfReady {
  if (!_closed || !_downloads->empty()) return;
  if (_browser) _browser->GetHost()->CloseBrowser(true);
  _browser = nullptr;
  _context = nil;
}
@end
