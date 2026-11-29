// SPDX-License-Identifier: MPL-2.0
#pragma once
#import <Foundation/Foundation.h>

/// Holds the current process's download directory lease until CEF has drained.
class ChromiumDownloadScratch {
 public:
  bool prepare(NSString *temporaryDirectory);
  void finish();
  NSURL *directory() const { return directory_; }

 private:
  NSURL *directory_ = nil;
  int lease_ = -1;
  int parent_ = -1;
};
