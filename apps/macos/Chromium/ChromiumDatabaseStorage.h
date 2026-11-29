// SPDX-License-Identifier: MPL-2.0
#pragma once
#import <Foundation/Foundation.h>
#include "include/cef_request_context.h"

/// Inspect a regular context in a windowless browser. Remove only reviewed, enumerated keys.
/// Reply on the UI thread with storage metadata or nil on failure. Call closed after browser teardown.
void VisitChromiumDatabases(CefRefPtr<CefRequestContext> context, NSSet<NSString *> *deleting,
                            void (^reply)(NSArray *), void (^closed)());
