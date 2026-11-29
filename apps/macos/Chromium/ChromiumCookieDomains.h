// SPDX-License-Identifier: MPL-2.0
#pragma once
#import <Foundation/Foundation.h>
#include "include/cef_request_context.h"

/// Inventory a regular request context. Exact stored domain keys in deleting are removed.
/// The main-thread reply contains only domain counts, or nil if CEF rejected the operation.
void VisitChromiumCookieDomains(CefRefPtr<CefRequestContext> context, NSSet<NSString *> *deleting,
                                void (^reply)(NSDictionary<NSString *, NSNumber *> *));
