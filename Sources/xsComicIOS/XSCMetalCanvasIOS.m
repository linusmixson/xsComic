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

    // Gesture tracking
    CGFloat _lastPinchScale;
    CGPoint _lastPanPoint;
    BOOL _panIsPageSwipe;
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
    [_renderer setLeftPage:leftPage rightPage:rightPage];
    [self updateStatusLoading:isLoading text:statusText];
    [self updateGIFOverlays];
    [_renderer clampPanOffsetForBounds:self.bounds];
    [self renderNow];
}

- (void)setFitMode {
    _renderer.zoomMode = XSCZoomModeFit;
    _renderer.panOffset = CGPointZero;
    [self layoutGIFOverlays];
    [self renderNow];
    [self notifyZoomChanged];
}

- (void)setCustomScale:(CGFloat)scale {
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
    if (!newWindow && _gifLink) {
        [_gifLink invalidate];
        _gifLink = nil;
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
}

- (void)handleWillResignActive:(NSNotification *)note {
    (void)note;
    _gifLink.paused = YES;
}

- (void)handleWillEnterForeground:(NSNotification *)note {
    (void)note;
    _isInBackground = NO;
    [self updateGIFDisplayLink];
    if (_needsRenderOnForeground || self.window) {
        [self renderNow];
    }
}

- (void)handleDidBecomeActive:(NSNotification *)note {
    (void)note;
    _isInBackground = NO;
    [self updateGIFDisplayLink];
    if (_needsRenderOnForeground) {
        [self renderNow];
    }
}

- (void)renderNow {
    if (!self.window) return;
    if (_isInBackground || UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        _needsRenderOnForeground = YES;
        return;
    }
    _needsRenderOnForeground = NO;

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
    if (gr.state == UIGestureRecognizerStateBegan) {
        _lastPinchScale = 1.0;
        _panIsPageSwipe = NO;
        return;
    }
    if (gr.state == UIGestureRecognizerStateChanged) {
        _panIsPageSwipe = NO;
        CGFloat delta = gr.scale / fmax(0.01, _lastPinchScale);
        _lastPinchScale = gr.scale;
        CGPoint anchor = [gr locationInView:self];
        if ([_renderer zoomByFactor:delta anchorInView:anchor bounds:self.bounds]) {
            // Snap back to Fit mode if pinched below 98% of fit scale.
            CGFloat fit = [_renderer computeFitScaleForBounds:self.bounds];
            if (_renderer.customScale <= fit * 0.98) {
                _renderer.zoomMode = XSCZoomModeFit;
                _renderer.panOffset = CGPointZero;
            }
            [self layoutGIFOverlays];
            [self renderNow];
            [self notifyZoomChanged];
        }
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)gr {
    CGPoint pt = [gr locationInView:self];
    if (gr.state == UIGestureRecognizerStateBegan) {
        _lastPanPoint = pt;
        _panIsPageSwipe = (_renderer.zoomMode == XSCZoomModeFit && gr.numberOfTouches == 1);
        return;
    }
    if (gr.numberOfTouches > 1 || _renderer.zoomMode != XSCZoomModeFit) {
        _panIsPageSwipe = NO;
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
        CGPoint pan = _renderer.panOffset;
        pan.x += (pt.x - _lastPanPoint.x);
        pan.y += (pt.y - _lastPanPoint.y);
        _lastPanPoint = pt;
        _renderer.panOffset = pan;
        [_renderer clampPanOffsetForBounds:self.bounds];
        [self layoutGIFOverlays];
        [self renderNow];
    }
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)gr {
    if (!_renderer.leftPage && !_renderer.rightPage) return;
    if (_renderer.zoomMode == XSCZoomModeCustom) {
        [self setFitMode];
    } else {
        CGPoint anchor = [gr locationInView:self];
        if ([_renderer zoomByFactor:2.5 anchorInView:anchor bounds:self.bounds]) {
            [self layoutGIFOverlays];
            [self renderNow];
            [self notifyZoomChanged];
        }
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
