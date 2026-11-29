// SPDX-License-Identifier: MPL-2.0
#pragma once
#import <Foundation/Foundation.h>
#include "include/cef_browser.h"

/// AppKit-thread request for the bounded palette reader in one regular, settled document.
/// Release the returned registration to discard outstanding results.
CefRefPtr<CefRegistration> ReadChromiumPaletteText(CefRefPtr<CefBrowser> browser, NSString *script,
                                                    void (^reply)(NSString *));
