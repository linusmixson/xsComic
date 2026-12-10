#pragma once

#import <AppKit/AppKit.h>
#import "XSCMetalRenderer.h"

NS_ASSUME_NONNULL_BEGIN

/// macOS AppKit NSView wrapper around the shared XSCMetalRenderer core.
/// Hosts a CAMetalLayer, forwards trackpad pinch/scroll/drag gestures and
/// file drag-and-drop, and manages lazy AppKit overlays for empty state,
/// loading text, and multi-frame animated GIFs.
__attribute__((objc_direct_members))
@interface XSCMetalCanvas : NSView

@property (nonatomic, readonly) XSCZoomMode zoomMode;
@property (nonatomic, readonly) CGFloat zoomScale;

@property (nonatomic, copy, nullable) void (^onZoomChanged)(XSCZoomMode mode, CGFloat effectiveScale);
@property (nonatomic, copy, nullable) void (^onOpenURLsDropped)(NSArray<NSURL *> *urls);
@property (nonatomic, copy, nullable) void (^onChooseBookRequested)(void);
@property (nonatomic, copy, nullable) void (^onCopyPageRequested)(XSCDecodedPage *page);
@property (nonatomic, copy, nullable) void (^onCopySpreadRequested)(void);

- (void)displayLeftPage:(nullable XSCDecodedPage *)leftPage
              rightPage:(nullable XSCDecodedPage *)rightPage
           showEmptyCTA:(BOOL)showEmptyCTA
              isLoading:(BOOL)isLoading
             statusText:(nullable NSString *)statusText;

- (void)setFitMode;
- (void)setCustomScale:(CGFloat)scale;
- (void)adjustZoomByFactor:(CGFloat)factor;
- (void)resetPan;

@end

NS_ASSUME_NONNULL_END
