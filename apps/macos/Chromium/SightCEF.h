// SPDX-License-Identifier: MPL-2.0
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN
/// Starts the loopback development runtime on the AppKit thread. Returns NO if storage setup fails.
FOUNDATION_EXPORT BOOL SightCEFStart(void);
/// Process-private staging directory for Chromium downloads, available while the runtime is active.
FOUNDATION_EXPORT NSURL *_Nullable SightCEFDownloadDirectory(void);
/// Call after all pages have been closed, while AppKit still owns the main loop.
FOUNDATION_EXPORT void SightCEFShutdown(void (^finished)(void));

/// Metadata readers supported by the pinned regular-profile Chromium host.
typedef NS_ENUM(NSInteger, SightCEFStorageKind) {
  SightCEFStorageKindIndexedDB, SightCEFStorageKindServiceWorkers
};

/// An empty profile name selects off-the-record storage. Share one instance per private session.
@interface SightCEFContext : NSObject
- (instancetype)initWithProfile:(NSString *_Nullable)profile;
/// Counts cookies by stored domain. Only explicitly listed domain keys are removed.
- (void)visitCookieDomainsDeleting:(NSSet<NSString *> *)domains
                        completion:(void (^)(NSDictionary<NSString *, NSNumber *> *_Nullable))completion
    NS_SWIFT_NAME(visitCookieDomains(deleting:completion:));
/// Reads regular storage metadata or removes the reviewed identifiers in this context.
/// A nil reply indicates a failure, including unacknowledged or partial worker removal.
- (void)visitStorage:(SightCEFStorageKind)kind deleting:(NSSet<NSString *> *)identifiers
          completion:(void (^)(NSArray<NSDictionary<NSString *, NSString *> *> *_Nullable))completion
    NS_SWIFT_NAME(visitStorage(_:deleting:completion:));
@end

typedef NS_ENUM(NSInteger, SightCEFEvent) {
  SightCEFEventCommitted, SightCEFEventTitle, SightCEFEventLoading, SightCEFEventIdle,
  SightCEFEventFailed, SightCEFEventTerminated
};

typedef NS_ENUM(NSInteger, SightCEFDownloadState) {
  SightCEFDownloadStateTransferring, SightCEFDownloadStateCompleted,
  SightCEFDownloadStateCancelled, SightCEFDownloadStateFailed
};

/// An originating Chromium request. All methods and callbacks use the AppKit thread.
@interface SightCEFDownload : NSObject
- (instancetype)init NS_UNAVAILABLE;
/// Fraction in 0...1, or -1 while the total size is unknown.
@property(nonatomic, readonly) double progress;
@property(nonatomic, copy, nullable) void (^updated)(SightCEFDownloadState);
/// Continue to an absent staging file in an existing private directory.
- (void)startAtURL:(NSURL *)url NS_SWIFT_NAME(start(at:));
- (void)cancel;
@end

/// Owns a native Chromium child view. Close explicitly when its Sight tab is discarded.
@interface SightCEFPage : NSView
- (instancetype)initWithContext:(SightCEFContext *)context;
@property(nonatomic, copy, nullable) void (^changed)(SightCEFEvent, NSString *_Nullable);
/// Explicit web-link navigation from this tab. The flag selects the new tab when true.
@property(nonatomic, copy, nullable) void (^linkTabRequested)(NSURL *, BOOL);
@property(nonatomic, copy, nullable) void (^downloadRequested)(SightCEFDownload *, NSString *);
/// Current main-frame URL while a live, completed fixture document is displayed.
@property(nonatomic, readonly, nullable) NSURL *settledDocumentURL;
@property(nonatomic, readonly) BOOL canGoBack;
@property(nonatomic, readonly) BOOL canGoForward;
- (void)openURL:(NSURL *)url;
- (void)goBack;
- (void)goForward;
/// Reload the current entry, optionally bypassing Chromium’s HTTP cache.
- (void)reloadIgnoringCache:(BOOL)ignoringCache NS_SWIFT_NAME(reload(ignoringCache:));
/// Run Sight’s trusted palette reader for a successful regular fixture document. Never pass site input.
- (void)readPaletteText:(NSString *)reader completion:(void (^)(NSString *_Nullable))completion
    NS_SWIFT_NAME(readPaletteText(_:completion:));
- (void)cancelPaletteText;
/// Search the displayed document without reading its contents into Sight. On the AppKit thread,
/// deliver the match count and one-based active ordinal exactly once (-1, 0 when invalidated).
- (void)findText:(NSString *)text backwards:(BOOL)backwards matchCase:(BOOL)matchCase
      completion:(void (^)(NSInteger, NSInteger))completion
    NS_SWIFT_NAME(findText(_:backwards:matchCase:completion:));
/// Invalidate outstanding requests and remove the renderer's selection and highlights.
- (void)clearPageFind NS_SWIFT_NAME(clearPageFind());
/// Current browser-host output mute on the AppKit thread, or nil without a live document.
@property(nonatomic, readonly, nullable) NSNumber *outputMuteState;
/// Mute this browser's output while its players continue running.
- (void)setOutputMuted:(BOOL)muted;
/// Apply Chromium's native zoom commands to the displayed page on the AppKit thread.
- (void)increasePageZoom NS_SWIFT_NAME(increasePageZoom());
- (void)decreasePageZoom;
- (void)resetPageZoom;
- (void)stop;
- (void)closePage;
@end
NS_ASSUME_NONNULL_END
