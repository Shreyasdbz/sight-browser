// SPDX-License-Identifier: MPL-2.0
#import "ChromiumStorageInspection.h"
#include "ChromiumServiceWorkers.h"
#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"

namespace {
// Runs only in the fixed Chromium WebUI document. Do not transfer its database names,
// transactions, paths or record contents into the application.
constexpr char inventoryScript[] = R"JS((async () => {
  if (location.href !== 'chrome://indexeddb-internals/') throw Error();
  const {IdbInternalsHandler} = await import('./indexed_db_internals.mojom-webui.js');
  const {error, partitions} = await IdbInternalsHandler.getRemote().getAllBucketsAcrossAllStorageKeys();
  if (error !== null || !Array.isArray(partitions)) throw Error();
  const rows = [];
  const seen = new Set();
  function webOrigin(o) {
    if (!['http', 'https'].includes(o.scheme) || !o.host || !Number.isInteger(o.port)) throw Error();
    return new URL(o.scheme + '://' + o.host + ':' + o.port).origin;
  }
  for (const partition of partitions) for (const group of partition.originList) {
    const origin = webOrigin(group.origin);
    for (const scope of group.storageKeys) {
      const key = scope.serializedStorageKey;
      const top = webOrigin(scope.topLevelSite.siteAsOrigin);
      const firstParty = key === origin + '/';
      if ((!firstParty && key !== origin + '/^0' + top) || seen.has(key) ||
          rows.length >= 4096 || key.length > 4096 || !scope.buckets.length) throw Error();
      seen.add(key);
      let size = 0n;
      for (const bucket of scope.buckets) {
        if (typeof bucket.size !== 'bigint' || bucket.size < 0n) throw Error();
        size += bucket.size;
      }
      rows.push({key, origin, embeddedUnder: firstParty ? '' : top, bytes: size.toString()});
    }
  }
  return rows;
})())JS";

class StorageVisitor final : public CefClient, public CefRenderHandler, public CefLifeSpanHandler,
                              public CefRequestHandler, public CefResourceRequestHandler,
                              public CefLoadHandler, public CefDevToolsMessageObserver {
 public:
  StorageVisitor(SightCEFStorageKind kind, NSSet<NSString *> *keys, void (^reply)(NSArray *), void (^closed)())
      : kind_(kind), keys_([keys copy]), reply_([reply copy]), closed_([closed copy]) {}

  void Start(CefRefPtr<CefRequestContext> context) {
    cachePath_ = context->GetCachePath();
    CefWindowInfo info;
    info.SetAsWindowless(nullptr);
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    auto browser = CefBrowserHost::CreateBrowserSync(info, this, DocumentURL(), CefBrowserSettings(), nullptr, context);
    if (!browser) { reply_(nil); closed_(); return; }
    CefRefPtr<StorageVisitor> self(this);
    timeout_ = [NSTimer timerWithTimeInterval:10 repeats:NO block:^(NSTimer *) { self->Finish(nil); }];
    [NSRunLoop.mainRunLoop addTimer:timeout_ forMode:NSRunLoopCommonModes];
  }
  CefRefPtr<CefRenderHandler> GetRenderHandler() override { return this; }
  void GetViewRect(CefRefPtr<CefBrowser>, CefRect& rect) override { rect = CefRect(0, 0, 1, 1); }
  void OnPaint(CefRefPtr<CefBrowser>, PaintElementType, const RectList&, const void*, int, int) override {}
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override { browser_ = browser; }
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString&, const CefString&,
                     WindowOpenDisposition, bool, const CefPopupFeatures&, CefWindowInfo&,
                     CefRefPtr<CefClient>&, CefBrowserSettings&, CefRefPtr<CefDictionaryValue>&, bool*) override {
    return true;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser>) override {
    [timeout_ invalidate];
    timeout_ = nil;
    observer_ = nullptr;
    browser_ = nullptr;
    if (reply_) { reply_(nil); reply_ = nil; }
    closed_();
  }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                      bool, bool) override {
    return !frame->IsMain() || request->GetURL() != DocumentURL();
  }
  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
      CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest>, bool, bool,
      const CefString&, bool&) override { return this; }
  ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                                   CefRefPtr<CefCallback>) override {
    const auto url = request->GetURL().ToString();
    return url.starts_with(DocumentURL()) || url.starts_with("chrome://resources/") ? RV_CONTINUE : RV_CANCEL;
  }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int) override {
    if (!reply_ || !frame->IsMain() || observer_) return;
    if (frame->GetURL() != DocumentURL()) { Finish(nil); return; }
    auto host = browser->GetHost();
    observer_ = host->AddDevToolsMessageObserver(this);
    auto args = CefDictionaryValue::Create();
    args->SetString("expression", IsWorker() ? "globalThis" : inventoryScript);
    args->SetBool("returnByValue", !IsWorker());
    args->SetBool("awaitPromise", true);
    args->SetBool("silent", true);
    args->SetBool("allowUnsafeEvalBlockedByCSP", false);
    Send("Runtime.evaluate", args);
  }
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int messageID, bool success, const void *result, size_t size) override {
    if (!reply_ || !pending_ || pending_ != messageID) return;
    if (!success || !result || size > 4 * 1024 * 1024) { Finish(nil); return; }
    if (!rows_) {
      id object = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:result length:size] options:0 error:nil];
      NSDictionary *data = [object isKindOfClass:NSDictionary.class] ? object : nil;
      NSDictionary *value = data[@"result"];
      if (![value isKindOfClass:NSDictionary.class] || data[@"exceptionDetails"]) { Finish(nil); return; }
      if (IsWorker()) { HandleWorkerResult(value); return; }
      if (![value[@"value"] isKindOfClass:NSArray.class]) { Finish(nil); return; }
      rows_ = value[@"value"];
      NSMutableArray *reviewed = [NSMutableArray array];
      for (NSDictionary *row in rows_) {
        if (![row isKindOfClass:NSDictionary.class] || ![row[@"key"] isKindOfClass:NSString.class] ||
            ![row[@"origin"] isKindOfClass:NSString.class] || ![row[@"embeddedUnder"] isKindOfClass:NSString.class] ||
            ![row[@"bytes"] isKindOfClass:NSString.class]) { Finish(nil); return; }
        if ([keys_ containsObject:row[@"key"]]) [reviewed addObject:row[@"key"]];
      }
      remaining_ = [reviewed objectEnumerator];
    }
    NSString *key = [remaining_ nextObject];
    if (!key) { Finish(rows_); return; }
    auto args = CefDictionaryValue::Create();
    args->SetString("storageKey", key.UTF8String);
    args->SetString("storageTypes", "indexeddb");
    Send("Storage.clearDataForStorageKey", args);
  }

 private:
  bool IsWorker() const { return kind_ == SightCEFStorageKindServiceWorkers; }
  const char *DocumentURL() const {
    return IsWorker() ? "chrome://serviceworker-internals/" : "chrome://indexeddb-internals/";
  }
  void HandleWorkerResult(NSDictionary *result) {
    if (!calledWorker_) {
      NSString *global = result[@"objectId"];
      if (![global isKindOfClass:NSString.class]) { Finish(nil); return; }
      InspectWorkers(global);
      return;
    }
    if (!keys_.count) {
      NSArray *rows = result[@"value"];
      Finish([rows isKindOfClass:NSArray.class] ? rows : nil);
      return;
    }
    if (!commandsObject_) {
      NSString *commands = result[@"objectId"];
      if (![commands isKindOfClass:NSString.class]) { Finish(nil); return; }
      commandsObject_ = [commands copy];
      outstanding_ = keys_.count;
    } else {
      if (![result[@"type"] isEqual:@"number"] || ![result[@"value"] isEqual:@0]) { Finish(nil); return; }
      if (--outstanding_ == 0) { Finish(@[]); return; }
    }
    CallWorker(commandsObject_, "async function() { return this.removeNext(); }", nullptr, true);
  }
  void InspectWorkers(NSString *object) {
    calledWorker_ = true;
    auto path = CefDictionaryValue::Create();
    path->SetString("value", cachePath_);
    auto ids = CefListValue::Create();
    for (NSString *key in keys_) ids->SetString(ids->GetSize(), key.UTF8String);
    auto reviewed = CefDictionaryValue::Create();
    reviewed->SetList("value", ids);
    auto arguments = CefListValue::Create();
    arguments->SetDictionary(0, path);
    arguments->SetDictionary(1, reviewed);
    CallWorker(object, workerInspection, arguments, !keys_.count);
  }
  void CallWorker(NSString *object, const char *function, CefRefPtr<CefListValue> arguments, bool returnValue) {
    auto args = CefDictionaryValue::Create();
    args->SetString("objectId", object.UTF8String);
    args->SetString("functionDeclaration", function);
    if (arguments) args->SetList("arguments", arguments);
    args->SetBool("awaitPromise", true);
    args->SetBool("returnByValue", returnValue);
    args->SetBool("silent", true);
    Send("Runtime.callFunctionOn", args);
  }
  void Send(const char *method, CefRefPtr<CefDictionaryValue> args) {
    pending_ = browser_->GetHost()->ExecuteDevToolsMethod(0, method, args);
    if (!pending_) Finish(nil);
  }
  void Finish(NSArray *rows) {
    if (!reply_) return;
    auto reply = reply_;
    reply_ = nil;
    [timeout_ invalidate];
    timeout_ = nil;
    auto browser = browser_;
    dispatch_async(dispatch_get_main_queue(), ^{
      browser->GetHost()->CloseBrowser(true);
      reply(rows);
    });
  }
  SightCEFStorageKind kind_;
  CefString cachePath_;
  bool calledWorker_ = false;
  NSString *commandsObject_;
  NSUInteger outstanding_ = 0;
  int pending_ = 0;
  NSSet<NSString *> *keys_;
  NSArray *rows_;
  NSEnumerator *remaining_;
  NSTimer *timeout_;
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefRegistration> observer_;
  void (^reply_)(NSArray *);
  void (^closed_)();
  IMPLEMENT_REFCOUNTING(StorageVisitor);
};
}

void VisitChromiumStorage(CefRefPtr<CefRequestContext> context, SightCEFStorageKind kind, NSSet<NSString *> *deleting,
                          void (^reply)(NSArray *), void (^closed)()) {
  if (!context || context->GetCachePath().empty() ||
      (kind != SightCEFStorageKindIndexedDB && kind != SightCEFStorageKindServiceWorkers)) {
    reply(nil);
    closed();
    return;
  }
  CefRefPtr<StorageVisitor> client = new StorageVisitor(kind, deleting, reply, closed);
  client->Start(context);
}
