// SPDX-License-Identifier: MPL-2.0
#pragma once
#import <Foundation/Foundation.h>
#include "include/cef_app.h"

// Owns the temporary profile for the embedded-tab study. A restart test owns its
// own directory across processes. Neither mode opens an installed browser's profile.
class ChromiumStorage {
 public:
  bool prepare();
  void finish();
  void configure(CefSettings& settings) const;
  void configureCommandLine(CefCommandLine& command) const;
  NSString *root() const { return root_; }

 private:
  NSString *root_ = nil;
  bool disposable_ = false;
};
