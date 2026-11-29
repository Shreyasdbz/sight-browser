// SPDX-License-Identifier: MPL-2.0
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN
/// Starts the loopback development runtime on the AppKit thread. Returns NO if storage setup fails.
FOUNDATION_EXPORT BOOL SightCEFStart(void);
/// Call after all pages have been closed, while AppKit still owns the main loop.
FOUNDATION_EXPORT void SightCEFShutdown(void (^finished)(void));

/// An empty profile name selects off-the-record storage. Share one instance per private session.
@interface SightCEFContext : NSObject
- (instancetype)initWithProfile:(NSString *_Nullable)profile;
@end

typedef NS_ENUM(NSInteger, SightCEFEvent) {
  SightCEFEventCommitted, SightCEFEventTitle, SightCEFEventLoading, SightCEFEventIdle,
  SightCEFEventFailed, SightCEFEventTerminated
};

/// Owns a native Chromium child view. Close explicitly when its Sight tab is discarded.
@interface SightCEFPage : NSView
- (instancetype)initWithContext:(SightCEFContext *)context;
@property(nonatomic, copy, nullable) void (^changed)(SightCEFEvent, NSString *_Nullable);
@property(nonatomic, readonly) BOOL canGoBack;
@property(nonatomic, readonly) BOOL canGoForward;
- (void)openURL:(NSURL *)url;
- (void)goBack;
- (void)goForward;
- (void)reloadPage;
/// Apply Chromium's native zoom commands to the displayed page on the AppKit thread.
- (void)increasePageZoom NS_SWIFT_NAME(increasePageZoom());
- (void)decreasePageZoom;
- (void)resetPageZoom;
- (void)stop;
- (void)closePage;
@end
NS_ASSUME_NONNULL_END
