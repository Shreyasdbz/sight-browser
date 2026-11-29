// SPDX-License-Identifier: MPL-2.0
#pragma once
#import "SightCEF.h"
#include "include/cef_download_handler.h"

/// One handler per originating browser. A closing tab drains started transfers before releasing CEF.
class ChromiumDownloads final : public CefDownloadHandler {
 public:
  ChromiumDownloads(SightCEFPage *page, bool (*allowsURL)(NSURL *), dispatch_block_t drained);
  bool CanDownload(CefRefPtr<CefBrowser>, const CefString& url, const CefString&) override;
  bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                        const CefString& name, CefRefPtr<CefBeforeDownloadCallback> callback) override;
  void OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                         CefRefPtr<CefDownloadItemCallback> callback) override;
  void cancelAll();
  void close();
  void browserGone();
  bool empty() const { return transfers_.count == 0; }

 private:
  bool allows(const CefString& address) const;
  bool allows(CefRefPtr<CefDownloadItem> item) const;
  SightCEFDownload *transfer(uint32_t identifier);
  __weak SightCEFPage *page_;
  bool (*allowsURL_)(NSURL *);
  dispatch_block_t drained_;
  NSMutableDictionary<NSNumber *, SightCEFDownload *> *transfers_;
  bool closing_ = false;
  IMPLEMENT_REFCOUNTING(ChromiumDownloads);
};
