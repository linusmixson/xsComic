#pragma once

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import "XSCImageStore.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, XSCZoomMode) {
    XSCZoomModeFit = 0,
    XSCZoomModeCustom = 1,
};

/// Platform-neutral Metal rendering core shared between macOS (XSCMetalCanvas)
/// and iOS/iPadOS (XSCMetalCanvasIOS).
///
/// Owns MTLDevice, MTLCommandQueue, the compiled inline MSL EWA Gaussian (linear light) / EXIF 1..8
/// pipeline, zero-copy IOSurface -> MTLTexture binding, and all fit/spread/zoom/pan
/// geometry math. Uses CoreGraphics types only (zero AppKit / UIKit imports).
__attribute__((objc_direct_members))
@interface XSCMetalRenderer : NSObject

@property (nonatomic, readonly, nullable) id<MTLDevice> device;
@property (nonatomic, readonly, nullable) XSCDecodedPage *leftPage;
@property (nonatomic, readonly, nullable) XSCDecodedPage *rightPage;

@property (nonatomic, assign) XSCZoomMode zoomMode;
@property (nonatomic, assign) CGFloat customScale;
@property (nonatomic, assign) CGPoint panOffset;
@property (nonatomic, assign) CGFloat canvasInset; // default 12pt on macOS, 0pt on iOS

/// Configures a CAMetalLayer with this renderer's device and BGRA8Unorm format.
- (void)configureMetalLayer:(CAMetalLayer *)layer;

/// Replaces displayed pages and updates zero-copy IOSurface MTLTextures as needed.
- (void)setLeftPage:(nullable XSCDecodedPage *)leftPage
          rightPage:(nullable XSCDecodedPage *)rightPage;

/// Computes the exact scale that fits the current single page or 2-page spread inside `bounds`.
- (CGFloat)computeFitScaleForBounds:(CGRect)bounds;

/// Effective zoom scale (customScale in Custom mode, or fitted scale in Fit mode).
- (CGFloat)effectiveScaleForBounds:(CGRect)bounds;

/// Computes page rects in view coordinates (bottom-left origin if `flipped == NO`,
/// top-left origin if `flipped == YES`) plus total spread size.
- (void)computeLeftRect:(nullable CGRect *)outLeft
              rightRect:(nullable CGRect *)outRight
              totalSize:(nullable CGSize *)outTotal
              forBounds:(CGRect)bounds
                flipped:(BOOL)flipped;

/// Clamps `panOffset` so zoomed content cannot be panned offscreen.
- (void)clampPanOffsetForBounds:(CGRect)bounds;

/// Applies a focal-point anchored zoom delta around `anchorInView` (in `bounds` coordinates).
/// Returns YES if scale changed.
- (BOOL)zoomByFactor:(CGFloat)factor
        anchorInView:(CGPoint)anchorInView
              bounds:(CGRect)bounds;

/// Renders the current spread into `layer` synchronously (< 0.2 ms CPU on Apple Silicon).
/// `bounds` is in points; `flipped` should be YES on UIKit (top-left origin) and NO on AppKit.
- (void)renderIntoMetalLayer:(CAMetalLayer *)layer
                      bounds:(CGRect)bounds
                backingScale:(CGFloat)backingScale
                     flipped:(BOOL)flipped
                  clearColor:(MTLClearColor)clearColor;

@end

NS_ASSUME_NONNULL_END
