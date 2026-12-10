/*
 XSCMetalCanvasIOS.m — UIKit CAMetalLayer canvas with ProMotion touch gestures.
 */

#import "XSCMetalCanvasIOS.h"
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>

@interface XSCGIFPlayerIOS : NSObject
@property (nonatomic, readonly) UIImageView *imageView;
- (instancetype)initWithData:(NSData *)data;
- (void)stepWithTimestamp:(CFTimeInterval)ts;
@end

@implementation XSCGIFPlayerIOS {
    CGImageSourceRef _source;
    size_t _frameCount;
    size_t _currentFrame;
    CFTimeInterval _nextFrameTime;
}

- (instancetype)initWithData:(NSData *)data {
    self = [super init];
    if (self) {
        _imageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        _imageView.userInteractionEnabled = NO;
        _source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        _frameCount = _source ? CGImageSourceGetCount(_source) : 0;
        _currentFrame = 0;
        _nextFrameTime = 0.0;
        if (_frameCount > 0) {
            [self showFrame:0];
        }
    }
    return self;
}

- (void)dealloc {
    if (_source) {
        CFRelease(_source);
        _source = NULL;
    }
}

- (CFTimeInterval)delayForFrame:(size_t)idx {
    CFTimeInterval delay = 0.1;
    if (!_source) return delay;
    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(_source, idx, NULL);
    if (props) {
        CFDictionaryRef gif = CFDictionaryGetValue(props, kCGImagePropertyGIFDictionary);
        if (gif) {
            NSNumber *unclamped = (__bridge NSNumber *)CFDictionaryGetValue(gif, kCGImagePropertyGIFUnclampedDelayTime);
            NSNumber *clamped = (__bridge NSNumber *)CFDictionaryGetValue(gif, kCGImagePropertyGIFDelayTime);
            double d = unclamped ? unclamped.doubleValue : (clamped ? clamped.doubleValue : 0.1);
            if (d >= 0.01) delay = d;
        }
        CFRelease(props);
    }
    return delay;
}

- (void)showFrame:(size_t)idx {
    if (!_source || idx >= _frameCount) return;
    CGImageRef img = CGImageSourceCreateImageAtIndex(_source, idx, NULL);
    if (img) {
        _imageView.image = [UIImage imageWithCGImage:img];
        CGImageRelease(img);
    }
}

- (void)stepWithTimestamp:(CFTimeInterval)ts {
    if (_frameCount <= 1) return;
    if (_nextFrameTime == 0.0) {
        _nextFrameTime = ts + [self delayForFrame:_currentFrame];
        return;
    }
    if (ts >= _nextFrameTime) {
        _currentFrame = (_currentFrame + 1) % _frameCount;
        [self showFrame:_currentFrame];
        _nextFrameTime = ts + [self delayForFrame:_currentFrame];
    }
}

@end

@interface XSCDisplayLinkProxy : NSObject
@property (nonatomic, weak) id target;
@property (nonatomic, assign) SEL selector;
- (instancetype)initWithTarget:(id)target selector:(SEL)selector;
- (void)handleTick:(CADisplayLink *)link;
@end

@implementation XSCDisplayLinkProxy

- (instancetype)initWithTarget:(id)target selector:(SEL)selector {
    self = [super init];
    if (self) {
        _target = target;
        _selector = selector;
    }
    return self;
}

- (void)handleTick:(CADisplayLink *)link {
    id strongTarget = _target;
    if (!strongTarget) {
        [link invalidate];
        return;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [strongTarget performSelector:_selector withObject:link];
#pragma clang diagnostic pop
}

@end

@interface XSCMetalCanvasIOS () <UIGestureRecognizerDelegate>
@end

@implementation XSCMetalCanvasIOS {
    XSCMetalRenderer *_renderer;

    UILabel *_statusLabel;
    UIActivityIndicatorView *_spinner;

    XSCGIFPlayerIOS *_leftGIF;
    XSCGIFPlayerIOS *_rightGIF;
    XSCDecodedPage *_leftGIFPage;
    XSCDecodedPage *_rightGIFPage;
    CADisplayLink *_gifLink;

    // App lifecycle / background GPU guard & cached clear color
    BOOL _isInBackground;
    BOOL _needsRenderOnForeground;
    MTLClearColor _clearColor;

    // VSync-paced 120Hz ProMotion render link + smooth zoom/pan animations
    CADisplayLink *_renderLink;
    BOOL _needsRender;
    BOOL _animatingZoom;
    CFTimeInterval _animStartTime;
    CFTimeInterval _animDuration;
    CGFloat _animStartScale;
    CGFloat _animTargetScale;
    CGPoint _animStartPan;
    CGPoint _animTargetPan;
    BOOL _animEndInFitMode;
    BOOL _deceleratingPan;
    CGPoint _panVelocity;
    CFTimeInterval _lastDecelTime;

    // Gesture tracking
    BOOL _isPinching;
    BOOL _isPanning;
    CGFloat _lastPinchScale;
    CGPoint _lastPinchAnchor;
    CGPoint _lastPanPoint;
    NSUInteger _lastPanTouchCount;
    BOOL _panNeedsResetAnchor;
    BOOL _panIsPageSwipe;
    BOOL _panStartedAtLeftEdge;
    BOOL _panStartedAtRightEdge;
}

+ (Class)layerClass {
    return [CAMetalLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _renderer = [[XSCMetalRenderer alloc] init];
        _renderer.canvasInset = 0.0;
        _isInBackground = (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground);

        self.backgroundColor = [UIColor systemBackgroundColor];
        self.multipleTouchEnabled = YES;
        [_renderer configureMetalLayer:(CAMetalLayer *)self.layer];
        [self refreshClearColor];
        [self registerForTraitChanges:@[[UITraitUserInterfaceStyle class]]
                           withTarget:self
                               action:@selector(handleAppearanceChange)];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self
               selector:@selector(handleDidEnterBackground:)
                   name:UIApplicationDidEnterBackgroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleWillResignActive:)
                   name:UIApplicationWillResignActiveNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleWillEnterForeground:)
                   name:UIApplicationWillEnterForegroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleDidBecomeActive:)
                   name:UIApplicationDidBecomeActiveNotification
                 object:nil];

        [self installGestures];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_gifLink invalidate];
    _gifLink = nil;
    [_renderLink invalidate];
    _renderLink = nil;
}

- (void)installGestures {
    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(handlePinch:)];
    pinch.delegate = self;
    [self addGestureRecognizer:pinch];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    pan.delegate = self;
    pan.maximumNumberOfTouches = 2;
    [self addGestureRecognizer:pan];

    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    longPress.minimumPressDuration = 0.45;
    longPress.allowableMovement = 14.0;
    longPress.delegate = self;
    [self addGestureRecognizer:longPress];

    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    doubleTap.numberOfTapsRequired = 2;
    doubleTap.delegate = self;
    [self addGestureRecognizer:doubleTap];

    UITapGestureRecognizer *singleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleSingleTap:)];
    singleTap.numberOfTapsRequired = 1;
    singleTap.delegate = self;
    [singleTap requireGestureRecognizerToFail:doubleTap];
    [singleTap requireGestureRecognizerToFail:longPress];
    [self addGestureRecognizer:singleTap];
}

#pragma mark - Public API

- (XSCZoomMode)zoomMode {
    return _renderer.zoomMode;
}

- (CGFloat)zoomScale {
    return [_renderer effectiveScaleForBounds:self.bounds];
}

- (void)displayLeftPage:(nullable XSCDecodedPage *)leftPage
              rightPage:(nullable XSCDecodedPage *)rightPage
              isLoading:(BOOL)isLoading
             statusText:(nullable NSString *)statusText {
    [self cancelAnimations];
    [_renderer setLeftPage:leftPage rightPage:rightPage];
    [self updateStatusLoading:isLoading text:statusText];
    [self updateGIFOverlays];
    [_renderer clampPanOffsetForBounds:self.bounds];
    [self renderNow];
}

- (void)setFitMode {
    [self cancelAnimations];
    _renderer.zoomMode = XSCZoomModeFit;
    _renderer.panOffset = CGPointZero;
    [self layoutGIFOverlays];
    [self renderNow];
    [self notifyZoomChanged];
}

- (void)setCustomScale:(CGFloat)scale {
    [self cancelAnimations];
    _renderer.zoomMode = XSCZoomModeCustom;
    _renderer.customScale = fmin(16.0, fmax(0.1, scale));
    [_renderer clampPanOffsetForBounds:self.bounds];
    [self layoutGIFOverlays];
    [self renderNow];
    [self notifyZoomChanged];
}

- (void)adjustZoomByFactor:(CGFloat)factor {
    CGFloat base = (_renderer.zoomMode == XSCZoomModeCustom)
        ? _renderer.customScale
        : [_renderer computeFitScaleForBounds:self.bounds];
    [self setCustomScale:base * factor];
}

- (void)resetPan {
    [self cancelAnimations];
    _renderer.panOffset = CGPointZero;
    [self layoutGIFOverlays];
    [self renderNow];
}

- (void)notifyZoomChanged {
    if (_onZoomChanged) {
        _onZoomChanged(_renderer.zoomMode, self.zoomScale);
    }
}

#pragma mark - Layout & Rendering

- (void)layoutSubviews {
    [super layoutSubviews];
    [_renderer clampPanOffsetForBounds:self.bounds];
    [self layoutStatusOverlays];
    [self layoutGIFOverlays];
    [self renderNow];
}

- (void)willMoveToWindow:(nullable UIWindow *)newWindow {
    [super willMoveToWindow:newWindow];
    if (!newWindow) {
        if (_gifLink) {
            [_gifLink invalidate];
            _gifLink = nil;
        }
        if (_renderLink) {
            [_renderLink invalidate];
            _renderLink = nil;
        }
        [self cancelAnimations];
    }
}

- (void)refreshClearColor __attribute__((objc_direct)) {
    UIColor *bg = [UIColor.systemBackgroundColor resolvedColorWithTraitCollection:self.traitCollection];
    CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
    [bg getRed:&r green:&g blue:&b alpha:&a];
    _clearColor = MTLClearColorMake(r, g, b, 1.0);
}

- (void)handleAppearanceChange {
    [self refreshClearColor];
    [self renderNow];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        [self refreshClearColor];
        [self updateGIFDisplayLink];
        [self renderNow];
    }
}

- (void)handleDidEnterBackground:(NSNotification *)note {
    (void)note;
    _isInBackground = YES;
    _gifLink.paused = YES;
    _renderLink.paused = YES;
    [self finishOrCancelAnimationsForBackground];
}

- (void)handleWillResignActive:(NSNotification *)note {
    (void)note;
    _gifLink.paused = YES;
    _renderLink.paused = YES;
    [self finishOrCancelAnimationsForBackground];
}

- (void)handleWillEnterForeground:(NSNotification *)note {
    (void)note;
    _isInBackground = NO;
    [self updateGIFDisplayLink];
    if (_needsRenderOnForeground || _needsRender || self.window) {
        [self renderNow];
    }
}

- (void)handleDidBecomeActive:(NSNotification *)note {
    (void)note;
    _isInBackground = NO;
    [self updateGIFDisplayLink];
    if (_needsRenderOnForeground || _needsRender) {
        [self renderNow];
    }
}

- (void)cancelAnimations __attribute__((objc_direct)) {
    _animatingZoom = NO;
    _deceleratingPan = NO;
    _panVelocity = CGPointZero;
}

- (void)finishOrCancelAnimationsForBackground __attribute__((objc_direct)) {
    _isPinching = NO;
    _isPanning = NO;
    _deceleratingPan = NO;
    _panVelocity = CGPointZero;
    if (_animatingZoom) {
        _animatingZoom = NO;
        if (_animEndInFitMode) {
            _renderer.zoomMode = XSCZoomModeFit;
            _renderer.panOffset = CGPointZero;
        } else {
            _renderer.zoomMode = XSCZoomModeCustom;
            _renderer.customScale = _animTargetScale;
            _renderer.panOffset = _animTargetPan;
            [_renderer clampPanOffsetForBounds:self.bounds];
        }
        _needsRenderOnForeground = YES;
    }
}

- (void)ensureRenderLinkRunning __attribute__((objc_direct)) {
    if (!self.window || _isInBackground ||
        UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        _needsRenderOnForeground = YES;
        return;
    }
    if (!_renderLink) {
        XSCDisplayLinkProxy *proxy = [[XSCDisplayLinkProxy alloc] initWithTarget:self selector:@selector(stepRender:)];
        _renderLink = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(handleTick:)];
        _renderLink.preferredFrameRateRange = CAFrameRateRangeMake(80.0f, 120.0f, 120.0f);
        [_renderLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
    _renderLink.paused = NO;
}

- (void)setNeedsRender __attribute__((objc_direct)) {
    _needsRender = YES;
    [self ensureRenderLinkRunning];
}

- (void)animateZoomToScale:(CGFloat)targetScale
                       pan:(CGPoint)targetPan
              endInFitMode:(BOOL)endInFitMode
                  duration:(CFTimeInterval)duration __attribute__((objc_direct)) {
    CGFloat startScale = [_renderer effectiveScaleForBounds:self.bounds];
    CGPoint startPan = (_renderer.zoomMode == XSCZoomModeFit) ? CGPointZero : _renderer.panOffset;
    if (startScale <= 0.0 || targetScale <= 0.0 || duration <= 0.0) {
        if (endInFitMode) {
            [self setFitMode];
        } else {
            _renderer.zoomMode = XSCZoomModeCustom;
            _renderer.customScale = targetScale;
            _renderer.panOffset = targetPan;
            [_renderer clampPanOffsetForBounds:self.bounds];
            [self layoutGIFOverlays];
            [self renderNow];
            [self notifyZoomChanged];
        }
        return;
    }
    _deceleratingPan = NO;
    _panVelocity = CGPointZero;
    _animatingZoom = YES;
    _animStartTime = 0.0;
    _animDuration = duration;
    _animStartScale = startScale;
    _animTargetScale = targetScale;
    _animStartPan = startPan;
    _animTargetPan = targetPan;
    _animEndInFitMode = endInFitMode;
    _needsRender = YES;
    [self ensureRenderLinkRunning];
}

- (void)stepRender:(CADisplayLink *)link {
    if (!self.window || _isInBackground ||
        UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        _renderLink.paused = YES;
        _needsRenderOnForeground = YES;
        return;
    }

    BOOL finishedZoomAnim = NO;
    if (_animatingZoom) {
        if (_animStartTime <= 0.0) {
            _animStartTime = link.timestamp;
        }
        CFTimeInterval elapsed = fmax(0.0, link.targetTimestamp - _animStartTime);
        double t = fmin(1.0, elapsed / fmax(1e-3, _animDuration));
        double inv = 1.0 - t;
        double e = 1.0 - inv * inv * inv; // cubic ease-out

        if (t >= 1.0) {
            _animatingZoom = NO;
            finishedZoomAnim = YES;
            if (_animEndInFitMode) {
                _renderer.zoomMode = XSCZoomModeFit;
                _renderer.panOffset = CGPointZero;
            } else {
                _renderer.zoomMode = XSCZoomModeCustom;
                _renderer.customScale = _animTargetScale;
                _renderer.panOffset = _animTargetPan;
                [_renderer clampPanOffsetForBounds:self.bounds];
            }
        } else {
            CGFloat ratio = _animTargetScale / fmax(1e-4, _animStartScale);
            CGFloat curScale = _animStartScale * (CGFloat)pow((double)ratio, e);
            CGFloat panFrac = (fabs(_animTargetScale - _animStartScale) > 1e-4)
                ? (curScale - _animStartScale) / (_animTargetScale - _animStartScale)
                : (CGFloat)e;
            _renderer.zoomMode = XSCZoomModeCustom;
            _renderer.customScale = curScale;
            _renderer.panOffset = CGPointMake(
                _animStartPan.x + (_animTargetPan.x - _animStartPan.x) * panFrac,
                _animStartPan.y + (_animTargetPan.y - _animStartPan.y) * panFrac);
            [_renderer clampPanOffsetForBounds:self.bounds];
        }
        _needsRender = YES;
    }

    if (_deceleratingPan) {
        CFTimeInterval dt = (_lastDecelTime > 0.0)
            ? fmin(0.05, fmax(1e-4, link.timestamp - _lastDecelTime))
            : fmin(0.033, fmax(1.0 / 120.0, link.targetTimestamp - link.timestamp));
        _lastDecelTime = link.timestamp;

        CGPoint pan = _renderer.panOffset;
        pan.x += _panVelocity.x * (CGFloat)dt;
        pan.y += _panVelocity.y * (CGFloat)dt;
        _renderer.panOffset = pan;
        [_renderer clampPanOffsetForBounds:self.bounds];
        CGPoint clamped = _renderer.panOffset;
        if (fabs(clamped.x - pan.x) > 0.5) _panVelocity.x = 0.0;
        if (fabs(clamped.y - pan.y) > 0.5) _panVelocity.y = 0.0;

        CGFloat decay = (CGFloat)exp(-5.0 * dt);
        _panVelocity.x *= decay;
        _panVelocity.y *= decay;
        if (hypot(_panVelocity.x, _panVelocity.y) < 12.0) {
            _deceleratingPan = NO;
            _panVelocity = CGPointZero;
        }
        _needsRender = YES;
    }

    if (_needsRender) {
        _needsRender = NO;
        [self layoutGIFOverlays];
        [self renderNow];
    }

    if (finishedZoomAnim) {
        [self notifyZoomChanged];
    }

    if (!_needsRender && !_animatingZoom && !_deceleratingPan && !_isPinching && !_isPanning) {
        _renderLink.paused = YES;
    }
}

- (void)renderNow {
    if (!self.window) return;
    if (_isInBackground || UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        _needsRenderOnForeground = YES;
        return;
    }
    _needsRenderOnForeground = NO;
    _needsRender = NO;

    CAMetalLayer *ml = (CAMetalLayer *)self.layer;
    CGFloat scale = self.traitCollection.displayScale;
    if (scale <= 0.0) {
        scale = self.window.windowScene.screen.scale;
    }
    if (scale <= 0.0) {
        scale = 2.0;
    }

    [_renderer renderIntoMetalLayer:ml bounds:self.bounds backingScale:scale flipped:YES clearColor:_clearColor];
}

#pragma mark - Status & Animated GIF Overlays

- (void)updateStatusLoading:(BOOL)isLoading text:(nullable NSString *)statusText {
    if (isLoading) {
        if (!_spinner) {
            _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            _spinner.hidesWhenStopped = YES;
            [self addSubview:_spinner];
        }
        [_spinner startAnimating];
    } else {
        [_spinner stopAnimating];
    }

    if (statusText.length > 0) {
        if (!_statusLabel) {
            _statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
            _statusLabel.textAlignment = NSTextAlignmentCenter;
            _statusLabel.textColor = UIColor.secondaryLabelColor;
            _statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            _statusLabel.numberOfLines = 0;
            [self addSubview:_statusLabel];
        }
        _statusLabel.text = statusText;
        _statusLabel.hidden = NO;
    } else if (_statusLabel) {
        _statusLabel.hidden = YES;
    }
    [self layoutStatusOverlays];
}

- (void)layoutStatusOverlays {
    CGRect b = self.bounds;
    if (_spinner) {
        _spinner.center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b) - 18.0);
    }
    if (_statusLabel && !_statusLabel.hidden) {
        CGSize maxS = CGSizeMake(fmax(120.0, b.size.width - 48.0), 120.0);
        CGSize fit = [_statusLabel sizeThatFits:maxS];
        _statusLabel.frame = CGRectMake(round((b.size.width - fit.width) * 0.5),
                                        round(CGRectGetMidY(b) + 8.0),
                                        fit.width, fit.height);
    }
}

- (void)updateGIFOverlays {
    [self syncGIFPlayer:&_leftGIF cachedPage:&_leftGIFPage forPage:_renderer.leftPage];
    [self syncGIFPlayer:&_rightGIF cachedPage:&_rightGIFPage forPage:_renderer.rightPage];
    [self updateGIFDisplayLink];
    [self layoutGIFOverlays];
}

- (void)updateGIFDisplayLink {
    BOOL needsLink = (self.window != nil) && (_leftGIF != nil || _rightGIF != nil);
    if (needsLink) {
        if (!_gifLink) {
            XSCDisplayLinkProxy *proxy = [[XSCDisplayLinkProxy alloc] initWithTarget:self selector:@selector(stepGIFs:)];
            _gifLink = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(handleTick:)];
            [_gifLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
        _gifLink.paused = _isInBackground || (UIApplication.sharedApplication.applicationState != UIApplicationStateActive);
    } else if (_gifLink) {
        [_gifLink invalidate];
        _gifLink = nil;
    }
}

- (void)syncGIFPlayer:(XSCGIFPlayerIOS * __strong *)playerPtr
           cachedPage:(XSCDecodedPage * __strong *)cachedPtr
              forPage:(nullable XSCDecodedPage *)page {
    if (page && page.isAnimatedGIF && page.gifData) {
        if (*cachedPtr == page && *playerPtr) return;
        if (*playerPtr) [(*playerPtr).imageView removeFromSuperview];
        XSCGIFPlayerIOS *p = [[XSCGIFPlayerIOS alloc] initWithData:page.gifData];
        [self addSubview:p.imageView];
        *playerPtr = p;
        *cachedPtr = page;
    } else {
        if (*playerPtr) {
            [(*playerPtr).imageView removeFromSuperview];
            *playerPtr = nil;
        }
        *cachedPtr = nil;
    }
}

- (void)stepGIFs:(CADisplayLink *)link {
    [_leftGIF stepWithTimestamp:link.timestamp];
    [_rightGIF stepWithTimestamp:link.timestamp];
}

- (void)layoutGIFOverlays {
    if (!_leftGIF && !_rightGIF) return;
    CGRect leftR = CGRectZero, rightR = CGRectZero;
    [_renderer computeLeftRect:&leftR rightRect:&rightR totalSize:NULL forBounds:self.bounds flipped:YES];
    if (_leftGIF) _leftGIF.imageView.frame = leftR;
    if (_rightGIF) _rightGIF.imageView.frame = rightR;
}

#pragma mark - Touch Gestures

- (void)handlePinch:(UIPinchGestureRecognizer *)gr {
    if (!_renderer.leftPage && !_renderer.rightPage) return;

    if (gr.state == UIGestureRecognizerStateBegan) {
        [self cancelAnimations];
        _isPinching = YES;
        _isPanning = NO;
        _panIsPageSwipe = NO;
        _panStartedAtLeftEdge = NO;
        _panStartedAtRightEdge = NO;
        _panNeedsResetAnchor = YES;
        _lastPinchScale = fmax(0.01, gr.scale);
        _lastPinchAnchor = [gr locationInView:self];
        [self ensureRenderLinkRunning];
        return;
    }
    if (gr.state == UIGestureRecognizerStateChanged) {
        _isPinching = YES;
        _panIsPageSwipe = NO;
        _panNeedsResetAnchor = YES;
        CGFloat scale = fmax(0.01, gr.scale);
        if (gr.numberOfTouches < 2) {
            _lastPinchScale = scale;
            return;
        }
        CGFloat delta = scale / fmax(0.01, _lastPinchScale);
        _lastPinchScale = scale;
        CGPoint prevAnchor = _lastPinchAnchor;
        CGPoint anchor = [gr locationInView:self];
        _lastPinchAnchor = anchor;

        CGFloat fit = [_renderer computeFitScaleForBounds:self.bounds];
        if (fit <= 0.0) return;
        if (_renderer.zoomMode == XSCZoomModeFit && delta <= 1.0) {
            return;
        }

        CGFloat oldScale = (_renderer.zoomMode == XSCZoomModeFit) ? fit : _renderer.customScale;
        CGFloat newScale = fmin(16.0, fmax(fit, oldScale * fmax(0.05, delta)));
        if (newScale <= fit + 1e-4) {
            if (_renderer.zoomMode != XSCZoomModeFit) {
                _renderer.zoomMode = XSCZoomModeFit;
                _renderer.panOffset = CGPointZero;
                [self setNeedsRender];
            }
            return;
        }

        CGFloat ratio = newScale / fmax(1e-4, oldScale);
        CGFloat cx = self.bounds.size.width * 0.5;
        CGFloat cy = self.bounds.size.height * 0.5;
        CGFloat dx0 = prevAnchor.x - cx;
        CGFloat dy0 = prevAnchor.y - cy;
        CGFloat dx1 = anchor.x - cx;
        CGFloat dy1 = anchor.y - cy;
        CGPoint oldPan = (_renderer.zoomMode == XSCZoomModeFit) ? CGPointZero : _renderer.panOffset;

        _renderer.zoomMode = XSCZoomModeCustom;
        _renderer.customScale = newScale;
        _renderer.panOffset = CGPointMake(dx1 - (dx0 - oldPan.x) * ratio,
                                          dy1 - (dy0 - oldPan.y) * ratio);
        [_renderer clampPanOffsetForBounds:self.bounds];
        [self setNeedsRender];
        return;
    }
    if (gr.state == UIGestureRecognizerStateEnded || gr.state == UIGestureRecognizerStateCancelled) {
        _isPinching = NO;
        _panNeedsResetAnchor = YES;
        if (_renderer.zoomMode == XSCZoomModeCustom) {
            CGFloat fit = [_renderer computeFitScaleForBounds:self.bounds];
            if (_renderer.customScale <= fit * 1.06) {
                [self animateZoomToScale:fit pan:CGPointZero endInFitMode:YES duration:0.18];
                return;
            }
        }
        [self notifyZoomChanged];
        if (!_needsRender && !_animatingZoom && !_deceleratingPan && !_isPanning) {
            _renderLink.paused = YES;
        }
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)gr {
    CGPoint pt = [gr locationInView:self];
    if (gr.state == UIGestureRecognizerStateBegan) {
        [self cancelAnimations];
        _lastPanPoint = pt;
        _lastPanTouchCount = gr.numberOfTouches;
        _panNeedsResetAnchor = NO;
        _panStartedAtLeftEdge = NO;
        _panStartedAtRightEdge = NO;
        if (_isPinching || gr.numberOfTouches != 1) {
            _panIsPageSwipe = NO;
            return;
        }
        if (_renderer.zoomMode == XSCZoomModeFit) {
            _panIsPageSwipe = YES;
        } else {
            CGSize total = CGSizeZero;
            [_renderer computeLeftRect:NULL rightRect:NULL totalSize:&total forBounds:self.bounds flipped:YES];
            CGFloat maxX = fmax(0.0, (total.width - self.bounds.size.width) * 0.5);
            CGFloat maxY = fmax(0.0, (total.height - self.bounds.size.height) * 0.5);
            if (maxX <= 1.0 && maxY <= 1.0) {
                _panIsPageSwipe = YES;
            } else {
                _panIsPageSwipe = NO;
                _isPanning = YES;
                _panStartedAtLeftEdge = (_renderer.panOffset.x >= maxX - 2.0);
                _panStartedAtRightEdge = (_renderer.panOffset.x <= -maxX + 2.0);
                [self ensureRenderLinkRunning];
            }
        }
        return;
    }
    if (_isPinching || gr.numberOfTouches > 1) {
        _isPanning = NO;
        _panIsPageSwipe = NO;
        _panStartedAtLeftEdge = NO;
        _panStartedAtRightEdge = NO;
        _panNeedsResetAnchor = YES;
        return;
    }
    if (_panIsPageSwipe) {
        if (gr.state == UIGestureRecognizerStateEnded) {
            CGPoint t = [gr translationInView:self];
            CGPoint v = [gr velocityInView:self];
            if (fabs(t.x) > fabs(t.y) * 1.1 && (fabs(t.x) > 48.0 || fabs(v.x) > 420.0)) {
                // Swipe left (t.x < 0) advances rightward; swipe right (t.x > 0) turns leftward.
                if (t.x < 0) {
                    if (_onTapRight) _onTapRight();
                } else {
                    if (_onTapLeft) _onTapLeft();
                }
            }
        }
        return;
    }

    if (gr.state == UIGestureRecognizerStateChanged) {
        if (_panNeedsResetAnchor || gr.numberOfTouches != _lastPanTouchCount) {
            _lastPanPoint = pt;
            _lastPanTouchCount = gr.numberOfTouches;
            _panNeedsResetAnchor = NO;
            _isPanning = YES;
            [self ensureRenderLinkRunning];
            return;
        }
        _isPanning = YES;
        CGPoint pan = _renderer.panOffset;
        pan.x += (pt.x - _lastPanPoint.x);
        pan.y += (pt.y - _lastPanPoint.y);
        _lastPanPoint = pt;
        _renderer.panOffset = pan;
        [_renderer clampPanOffsetForBounds:self.bounds];
        [self setNeedsRender];
        return;
    }

    if (gr.state == UIGestureRecognizerStateEnded) {
        _isPanning = NO;
        // When zoomed in and already at a horizontal edge, allow a deliberate swipe past
        // the edge to turn the page rather than feeling stuck.
        CGPoint t = [gr translationInView:self];
        CGPoint v = [gr velocityInView:self];
        if (fabs(t.x) > fabs(t.y) * 1.3 && (fabs(t.x) > 64.0 || fabs(v.x) > 520.0)) {
            if (t.x < 0 && _panStartedAtRightEdge) {
                if (_onTapRight) _onTapRight();
                return;
            } else if (t.x > 0 && _panStartedAtLeftEdge) {
                if (_onTapLeft) _onTapLeft();
                return;
            }
        }
        if (_renderer.zoomMode == XSCZoomModeCustom && !_panNeedsResetAnchor && hypot(v.x, v.y) > 80.0) {
            _deceleratingPan = YES;
            _panVelocity = v;
            _lastDecelTime = 0.0;
            [self ensureRenderLinkRunning];
            return;
        }
        if (!_needsRender && !_animatingZoom && !_deceleratingPan && !_isPinching) {
            _renderLink.paused = YES;
        }
        return;
    }

    if (gr.state == UIGestureRecognizerStateCancelled || gr.state == UIGestureRecognizerStateFailed) {
        _isPanning = NO;
        _panIsPageSwipe = NO;
        _panNeedsResetAnchor = YES;
        if (!_needsRender && !_animatingZoom && !_deceleratingPan && !_isPinching) {
            _renderLink.paused = YES;
        }
    }
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)gr {
    if (!_renderer.leftPage && !_renderer.rightPage) return;
    [self cancelAnimations];
    CGFloat fit = [_renderer computeFitScaleForBounds:self.bounds];
    if (fit <= 0.0) return;

    if (_renderer.zoomMode == XSCZoomModeCustom) {
        [self animateZoomToScale:fit pan:CGPointZero endInFitMode:YES duration:0.22];
    } else {
        CGPoint anchor = [gr locationInView:self];
        CGFloat targetScale = fmin(16.0, fit * 2.5);
        CGFloat ratio = targetScale / fit;
        CGFloat dx = anchor.x - self.bounds.size.width * 0.5;
        CGFloat dy = anchor.y - self.bounds.size.height * 0.5;
        CGPoint rawPan = CGPointMake(dx * (1.0 - ratio), dy * (1.0 - ratio));
        // Clamp target pan against the target scale bounds.
        _renderer.zoomMode = XSCZoomModeCustom;
        _renderer.customScale = targetScale;
        _renderer.panOffset = rawPan;
        [_renderer clampPanOffsetForBounds:self.bounds];
        CGPoint clampedTargetPan = _renderer.panOffset;
        // Restore Fit state as animation start.
        _renderer.zoomMode = XSCZoomModeFit;
        _renderer.panOffset = CGPointZero;
        [self animateZoomToScale:targetScale pan:clampedTargetPan endInFitMode:NO duration:0.24];
    }
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    if (!_onLongPressPage) return;

    XSCDecodedPage *left = _renderer.leftPage;
    XSCDecodedPage *right = _renderer.rightPage;
    if (!left && !right) return;

    CGPoint pt = [gr locationInView:self];
    XSCDecodedPage *hit = nil;
    if (left && right) {
        CGRect leftR = CGRectZero, rightR = CGRectZero;
        [_renderer computeLeftRect:&leftR rightRect:&rightR totalSize:NULL forBounds:self.bounds flipped:YES];
        if (CGRectContainsPoint(leftR, pt)) {
            hit = left;
        } else if (CGRectContainsPoint(rightR, pt)) {
            hit = right;
        } else {
            hit = (pt.x < CGRectGetMidX(self.bounds)) ? left : right;
        }
    } else {
        hit = left ?: right;
    }
    if (!hit) return;

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];
    _onLongPressPage(hit, left, right, pt);
}

- (void)handleSingleTap:(UITapGestureRecognizer *)gr {
    CGPoint pt = [gr locationInView:self];
    CGFloat w = fmax(1.0, self.bounds.size.width);
    CGFloat frac = pt.x / w;
    if (frac < 0.25) {
        if (_onTapLeft) _onTapLeft();
    } else if (frac > 0.75) {
        if (_onTapRight) _onTapRight();
    } else {
        if (_onTapCenter) _onTapCenter();
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    (void)gestureRecognizer;
    return ![touch.view isKindOfClass:[UIControl class]];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b {
    return ([a isKindOfClass:[UIPinchGestureRecognizer class]] && [b isKindOfClass:[UIPanGestureRecognizer class]]) ||
           ([b isKindOfClass:[UIPinchGestureRecognizer class]] && [a isKindOfClass:[UIPanGestureRecognizer class]]);
}

@end
