// SPDX-License-Identifier: MPL-2.0
#import "ChromiumPaletteText.h"
#include "include/cef_devtools_message_observer.h"

namespace {
// Use a browser-owned isolated world. A numeric execution context may be reused after a
// renderer swap, so evaluation addresses the unique context reported for that world.
class PaletteReader final : public CefDevToolsMessageObserver {
 public:
  PaletteReader(NSString *script, void (^reply)(NSString *)) : script_(script), reply_([reply copy]) {}

  void Start(CefRefPtr<CefBrowser> browser) {
    request_ = browser->GetHost()->ExecuteDevToolsMethod(0, "Page.getFrameTree", nullptr);
  }

  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int messageID, bool success,
                              const void *result, size_t size) override {
    if (!request_ || messageID != request_) return;
    request_ = 0;
    NSDictionary *data = success ? Dictionary(result, size) : nil;
    if (!data) { reply_(nil); return; }
    auto host = browser->GetHost();
    auto params = CefDictionaryValue::Create();
    switch (step_) {
      case Step::frame: {
        NSDictionary *frame = data[@"frameTree"][@"frame"];
        NSString *mime = [frame[@"mimeType"] lowercaseString];
        frameID_ = frame[@"id"];
        if (!frameID_.length || (![mime isEqualToString:@"text/html"] &&
                                 ![mime isEqualToString:@"application/xhtml+xml"])) {
          reply_(nil);
          return;
        }
        step_ = Step::runtime;
        request_ = host->ExecuteDevToolsMethod(0, "Runtime.enable", nullptr);
        break;
      }
      case Step::runtime:
        params->SetString("frameId", frameID_.UTF8String);
        params->SetString("worldName", WorldName);
        step_ = Step::world;
        request_ = host->ExecuteDevToolsMethod(0, "Page.createIsolatedWorld", params);
        break;
      case Step::world:
        if (!uniqueID_.length || ![contextID_ isEqual:data[@"executionContextId"]]) {
          reply_(nil);
          return;
        }
        params->SetString("uniqueContextId", uniqueID_.UTF8String);
        params->SetString("expression", script_.UTF8String);
        params->SetBool("returnByValue", true);
        params->SetBool("allowUnsafeEvalBlockedByCSP", false);
        params->SetBool("silent", true);
        step_ = Step::text;
        request_ = host->ExecuteDevToolsMethod(0, "Runtime.evaluate", params);
        break;
      case Step::text: {
        id value = data[@"result"][@"value"];
        BOOL valid = !data[@"exceptionDetails"] && [value isKindOfClass:NSString.class] && [value length] <= 8192;
        reply_(valid ? value : nil);
        return;
      }
    }
    if (!request_) reply_(nil);
  }

  void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method,
                       const void *params, size_t size) override {
    if (method != "Runtime.executionContextCreated" || !frameID_) return;
    NSDictionary *context = Dictionary(params, size)[@"context"];
    NSDictionary *aux = context[@"auxData"];
    if ([context[@"name"] isEqualToString:@(WorldName)] &&
        [aux[@"type"] isEqualToString:@"isolated"] && [aux[@"frameId"] isEqual:frameID_]) {
      contextID_ = context[@"id"];
      uniqueID_ = context[@"uniqueId"];
    }
  }

 private:
  enum class Step { frame, runtime, world, text };
  static constexpr const char *WorldName = "SightPalette";
  // Never deserialize unbounded frame trees or unsolicited page contents.
  static NSDictionary *Dictionary(const void *bytes, size_t size) {
    if (!bytes || !size || size > 128 * 1024) return nil;
    NSData *data = [NSData dataWithBytes:bytes length:size];
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
  }
  Step step_ = Step::frame;
  int request_ = 0;
  NSString *script_, *frameID_, *uniqueID_;
  NSNumber *contextID_;
  void (^reply_)(NSString *);
  IMPLEMENT_REFCOUNTING(PaletteReader);
};
}

CefRefPtr<CefRegistration> ReadChromiumPaletteText(CefRefPtr<CefBrowser> browser, NSString *script,
                                                    void (^reply)(NSString *)) {
  CefRefPtr<PaletteReader> reader = new PaletteReader(script, reply);
  auto registration = browser->GetHost()->AddDevToolsMessageObserver(reader);
  reader->Start(browser);
  return registration;
}
