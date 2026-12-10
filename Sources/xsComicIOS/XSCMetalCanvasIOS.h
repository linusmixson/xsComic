#pragma once

#import <UIKit/UIKit.h>
#import "XSCMetalRenderer.h"

NS_ASSUME_NONNULL_BEGIN

/// iOS / iPadOS UIView host over the shared XSCMetalRenderer core.
/// Uses CAMetalLayer directly (+layerClass) for 120 Hz ProMotion rendering,
/// focal-point pinch zoom, pan / swipe page turns, tap zones, double-tap zoom,
/// and a lazy CGImageSource frame-stepper overlay for animated GIFs.
__attribute__((objc_direct_members))
@interface XSCMetalCanvasIOS : UIView

@property (nonatomic, readonly) XSCZoomMode zoomMode;
@property (nonatomic, readonly) CGFloat zoomScale;

@property (nonatomic, copy, nullable) void (^onTapLeft)(void);
@property (nonatomic, copy, nullable) void (^onTapRight)(void);
@property (nonatomic, copy, nullable) void (^onTapCenter)(void);
@property (nonatomic, copy, nullable) void (^onZoomChanged)(XSCZoomMode mode, CGFloat effectiveScale);
@property (nonatomic, copy, nullable) void (^onLongPressPage)(
    XSCDecodedPage *hitPage,
    XSCDecodedPage * _Nullable leftPage,
    XSCDecodedPage * _Nullable rightPage,
    CGPoint locationInCanvas);

- (void)displayLeftPage:(nullable XSCDecodedPage *)leftPage
              rightPage:(nullable XSCDecodedPage *)rightPage
              isLoading:(BOOL)isLoading
             statusText:(nullable NSString *)statusText;

- (void)setFitMode;
- (void)setCustomScale:(CGFloat)scale;
- (void)adjustZoomByFactor:(CGFloat)factor;
- (void)resetPan;
- (void)renderNow;

@end

NS_ASSUME_NONNULL_END
