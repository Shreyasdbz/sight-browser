// SPDX-License-Identifier: MPL-2.0
#import "ChromiumDownloads.h"
#import <sys/stat.h>
#include <algorithm>

@interface SightCEFDownload ()
- (instancetype)initWithRemoval:(dispatch_block_t)remove;
- (BOOL)offer:(CefRefPtr<CefBeforeDownloadCallback>)callback;
- (void)observe:(CefRefPtr<CefDownloadItem>)item control:(CefRefPtr<CefDownloadItemCallback>)control;
- (void)browserGone;
@end

@implementation SightCEFDownload {
  CefRefPtr<CefBeforeDownloadCallback> _offer;
  CefRefPtr<CefDownloadItemCallback> _control;
  dispatch_block_t _remove;
  NSString *_path;
  BOOL _offered, _started, _cancelling, _cancelSent, _finished;
}

- (instancetype)initWithRemoval:(dispatch_block_t)remove {
  if ((self = [super init])) {
    _remove = [remove copy];
    _progress = -1;
  }
  return self;
}

- (BOOL)offer:(CefRefPtr<CefBeforeDownloadCallback>)callback {
  if (_offered || _finished || !callback) return NO;
  _offered = YES;
  _offer = callback;
  return YES;
}

- (void)startAtURL:(NSURL *)url {
  if (!_offer || _path || _finished) return;
  NSString *path = url.path;
  BOOL directory = NO;
  struct stat target;
  if (!url.isFileURL || url.hasDirectoryPath || !path.isAbsolutePath || !url.lastPathComponent.length
      || ![NSFileManager.defaultManager fileExistsAtPath:path.stringByDeletingLastPathComponent isDirectory:&directory]
      || !directory || lstat(url.fileSystemRepresentation, &target) == 0 || errno != ENOENT) {
    [self finish:SightCEFDownloadStateFailed];
    return;
  }
  _path = [path copy];
  // A first item update (and thus its cancellation control) can follow target selection.
  _started = YES;
  auto offer = std::move(_offer);
  offer->Continue(_path.fileSystemRepresentation, false);
}

- (void)cancelWhenControllable {
  if (_control && !_cancelSent) {
    _cancelSent = YES;
    _control->Cancel();
  }
}

- (void)cancel {
  if (_finished || _cancelling) return;
  if (!_started) {
    [self finish:SightCEFDownloadStateCancelled];
    return;
  }
  _cancelling = YES;
  [self cancelWhenControllable];
}

- (void)observe:(CefRefPtr<CefDownloadItem>)item control:(CefRefPtr<CefDownloadItemCallback>)control {
  if (_finished) return;
  _control = control;
  if (item->IsInProgress()) {
    if (_cancelling) {
      [self cancelWhenControllable];
      return;
    }
    int percent = item->GetPercentComplete();
    _progress = percent < 0 ? -1 : std::min(percent, 100) / 100.0;
    if (_started && self.updated) self.updated(SightCEFDownloadStateTransferring);
    return;
  }
  if (_cancelling || item->IsCanceled()) {
    [self finish:SightCEFDownloadStateCancelled];
  } else if (item->IsComplete() && _started && item->GetFullPath().ToString() == _path.fileSystemRepresentation) {
    _progress = 1;
    [self finish:SightCEFDownloadStateCompleted];
  } else {
    [self finish:SightCEFDownloadStateFailed];
  }
}

- (void)browserGone {
  [self finish:_cancelling ? SightCEFDownloadStateCancelled : SightCEFDownloadStateFailed];
}

- (void)finish:(SightCEFDownloadState)state {
  if (_finished) return;
  _finished = YES;
  auto notify = self.updated;
  self.updated = nil;
  if (state != SightCEFDownloadStateCompleted) [self cancelWhenControllable];
  // Destroying an unused OnBeforeDownload callback explicitly cancels its target.
  _offer = nullptr;
  _control = nullptr;
  if (notify) notify(state);
  _remove();
}
@end

ChromiumDownloads::ChromiumDownloads(SightCEFPage *page, bool (*allowsURL)(NSURL *), dispatch_block_t drained)
    : page_(page), allowsURL_(allowsURL), drained_([drained copy]), transfers_([NSMutableDictionary dictionary]) {}

bool ChromiumDownloads::allows(const CefString& address) const {
  NSString *value = [NSString stringWithUTF8String:address.ToString().c_str()];
  return value && allowsURL_([NSURL URLWithString:value]);
}

bool ChromiumDownloads::allows(CefRefPtr<CefDownloadItem> item) const {
  return allows(item->GetOriginalUrl()) && allows(item->GetURL());
}

bool ChromiumDownloads::CanDownload(CefRefPtr<CefBrowser>, const CefString& url, const CefString&) {
  return !closing_ && page_.downloadRequested && allows(url);
}

SightCEFDownload *ChromiumDownloads::transfer(uint32_t identifier) {
  NSNumber *key = @(identifier);
  SightCEFDownload *download = transfers_[key];
  if (!download) {
    __weak NSMutableDictionary *owner = transfers_;
    dispatch_block_t drained = drained_;
    download = [[SightCEFDownload alloc] initWithRemoval:^{
      [owner removeObjectForKey:key];
      if (owner.count == 0) drained();
    }];
    transfers_[key] = download;
  }
  return download;
}

bool ChromiumDownloads::OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                                        const CefString& name, CefRefPtr<CefBeforeDownloadCallback> callback) {
  auto request = page_.downloadRequested;
  if (item && item->IsValid()) {
    if (request && !closing_ && allows(item)) {
      SightCEFDownload *download = transfer(item->GetId());
      if ([download offer:callback]) request(download, [NSString stringWithUTF8String:name.ToString().c_str()] ?: @"Download");
    } else {
      [transfers_[@(item->GetId())] cancel];
    }
  }
  // Returning true owns the decision in both CEF runtime styles. An unused callback cancels.
  return true;
}

void ChromiumDownloads::OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                                         CefRefPtr<CefDownloadItemCallback> callback) {
  if (!item || !item->IsValid()) {
    callback->Cancel();
    return;
  }
  SightCEFDownload *download = transfers_[@(item->GetId())];
  if (!allows(item) || (!download && (closing_ || !page_.downloadRequested))) {
    callback->Cancel();
    [download browserGone];
    return;
  }
  if (!download && item->IsInProgress()) download = transfer(item->GetId());
  [download observe:item control:callback];
}

void ChromiumDownloads::cancelAll() {
  for (SightCEFDownload *download in transfers_.allValues) [download cancel];
}

void ChromiumDownloads::close() {
  closing_ = true;
  cancelAll();
}

void ChromiumDownloads::browserGone() {
  closing_ = true;
  for (SightCEFDownload *download in transfers_.allValues) [download browserGone];
}
