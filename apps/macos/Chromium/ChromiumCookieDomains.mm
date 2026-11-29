// SPDX-License-Identifier: MPL-2.0
#import "ChromiumCookieDomains.h"
#include "include/cef_cookie.h"

namespace {
class OnFlushed final : public CefCompletionCallback {
 public:
  explicit OnFlushed(void (^done)()) : done_([done copy]) {}
  void OnComplete() override { done_(); }
 private:
  void (^done_)();
  IMPLEMENT_REFCOUNTING(OnFlushed);
};

class DomainVisitor final : public CefCookieVisitor {
 public:
  DomainVisitor(NSSet<NSString *> *deleting, void (^finished)(NSDictionary *))
      : deleting_([deleting copy]), counts_([NSMutableDictionary dictionary]), finished_([finished copy]) {}

  bool Visit(const CefCookie& cookie, int, int, bool& deleteCookie) override {
    NSString *domain = [NSString stringWithUTF8String:CefString(&cookie.domain).ToString().c_str()];
    if (domain.length) {
      counts_[domain] = @([counts_[domain] integerValue] + 1);
      deleteCookie = [deleting_ containsObject:domain];
    }
    return true;
  }

  bool accepted = false;
 private:
  ~DomainVisitor() override {
    // CEF never calls Visit for an empty jar. It releases the visitor after the final
    // entry's DeleteCanonicalCookie request has been queued, including for the last entry.
    auto reply = finished_;
    NSDictionary *counts = accepted ? [counts_ copy] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{ reply(counts); });
  }
  NSSet<NSString *> *deleting_;
  NSMutableDictionary<NSString *, NSNumber *> *counts_;
  void (^finished_)(NSDictionary *);
  IMPLEMENT_REFCOUNTING(DomainVisitor);
};
}

void VisitChromiumCookieDomains(CefRefPtr<CefRequestContext> context, NSSet<NSString *> *deleting,
                                void (^reply)(NSDictionary<NSString *, NSNumber *> *)) {
  if (!context || context->GetCachePath().empty()) { reply(nil); return; }
  auto manager = context->GetCookieManager(nullptr);
  if (!manager) { reply(nil); return; }
  CefRefPtr<DomainVisitor> visitor = new DomainVisitor(deleting, ^(NSDictionary *counts) {
    if (!counts || !deleting.count) { reply(counts); return; }
    if (!manager->FlushStore(new OnFlushed(^{ reply(counts); }))) reply(nil);
  });
  visitor->accepted = manager->VisitAllCookies(visitor);
}
