/*
 XSCMetalCanvas.m — macOS AppKit NSView shell over the shared XSCMetalRenderer.
 */

#import "XSCMetalCanvas.h"
#import <QuartzCore/QuartzCore.h>

@implementation XSCMetalCanvas {
    XSCMetalRenderer *_renderer;

    CGPoint _lastDragPoint;
    BOOL _isDragging;

    BOOL _showEmptyCTA;
    BOOL _isLoading;
    NSString *_statusText;

    NSButton *_openButton;
    NSTextField *_statusLabel;
    NSImageView *_leftGIFView;
    NSImageView *_rightGIFView;
    XSCDecodedPage *_leftGIFPage;
    XSCDecodedPage *_rightGIFPage;
    MTLClearColor _clearColor;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _renderer = [[XSCMetalRenderer alloc] init];
        _renderer.canvasInset = 12.0;
        _clearColor = MTLClearColorMake(0.12, 0.12, 0.12, 1.0);

        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;

        if ([self.layer isKindOfClass:[CAMetalLayer class]]) {
            [_renderer configureMetalLayer:(CAMetalLayer *)self.layer];
        }
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (CALayer *)makeBackingLayer {
    CAMetalLayer *layer = [CAMetalLayer layer];
    if (_renderer) {
        [_renderer configureMetalLayer:layer];
    } else {
        layer.device = MTLCreateSystemDefaultDevice();
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        layer.framebufferOnly = YES;
        layer.presentsWithTransaction = NO;
    }
    layer.contentsScale = self.window.backingScaleFactor ?: (NSScreen.mainScreen.backingScaleFactor ?: 2.0);
    return layer;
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
           showEmptyCTA:(BOOL)showEmptyCTA
              isLoading:(BOOL)isLoading
             statusText:(nullable NSString *)statusText {
    [_renderer setLeftPage:leftPage rightPage:rightPage];
    _showEmptyCTA = showEmptyCTA;
    _isLoading = isLoading;
    _statusText = [statusText copy];

    [self updateOverlays];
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

- (void)notifyZoomChanged __attribute__((objc_direct)) {
    if (_onZoomChanged) {
        _onZoomChanged(_renderer.zoomMode, self.zoomScale);
    }
}

#pragma mark - View Lifecycle & Rendering

- (void)updateClearColor __attribute__((objc_direct)) {
    NSColor *bg = [NSColor.windowBackgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    _clearColor = bg
        ? MTLClearColorMake(bg.redComponent, bg.greenComponent, bg.blueComponent, 1.0)
        : MTLClearColorMake(0.12, 0.12, 0.12, 1.0);
}

- (BOOL)wantsUpdateLayer {
    return YES;
}

- (void)updateLayer {
    [self renderNow];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window) {
        [self updateClearColor];
        [self renderNow];
    }
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [_renderer clampPanOffsetForBounds:self.bounds];
    [self layoutOverlays];
    [self renderNow];
}

- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    [self renderNow];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self updateClearColor];
    [self renderNow];
}

- (void)renderNow __attribute__((objc_direct)) {
    if (!self.window || !(self.window.occlusionState & NSWindowOcclusionStateVisible)) {
        return;
    }
    CAMetalLayer *ml = (CAMetalLayer *)self.layer;
    if (![ml isKindOfClass:[CAMetalLayer class]]) return;

    CGFloat scale = self.window.backingScaleFactor ?: (NSScreen.mainScreen.backingScaleFactor ?: 2.0);
    [_renderer renderIntoMetalLayer:ml bounds:self.bounds backingScale:scale flipped:NO clearColor:_clearColor];
}

#pragma mark - Overlays

- (void)updateOverlays __attribute__((objc_direct)) {
    if (_showEmptyCTA) {
        if (!_openButton) {
            _openButton = [NSButton buttonWithTitle:@"Open Comic\u2026" target:self action:@selector(handleOpenButton:)];
            _openButton.bezelStyle = NSBezelStyleRounded;
            _openButton.controlSize = NSControlSizeLarge;
            [_openButton sizeToFit];
            [self addSubview:_openButton];
        }
        _openButton.hidden = NO;
    } else if (_openButton) {
        _openButton.hidden = YES;
    }

    NSString *labelText = _statusText ?: (_isLoading ? @"Loading\u2026" : nil);
    if (labelText.length > 0) {
        if (!_statusLabel) {
            _statusLabel = [NSTextField labelWithString:@""];
            _statusLabel.alignment = NSTextAlignmentCenter;
            _statusLabel.textColor = NSColor.secondaryLabelColor;
            _statusLabel.font = [NSFont systemFontOfSize:13.0];
            [self addSubview:_statusLabel];
        }
        _statusLabel.stringValue = labelText;
        [_statusLabel sizeToFit];
        _statusLabel.hidden = NO;
    } else if (_statusLabel) {
        _statusLabel.hidden = YES;
    }

    [self updateGIFOverlay:&_leftGIFView cachedPage:&_leftGIFPage forPage:_renderer.leftPage];
    [self updateGIFOverlay:&_rightGIFView cachedPage:&_rightGIFPage forPage:_renderer.rightPage];
    [self layoutOverlays];
}

- (void)updateGIFOverlay:(NSImageView * __strong *)viewPtr
              cachedPage:(XSCDecodedPage * __strong *)cachedPtr
                 forPage:(nullable XSCDecodedPage *)page __attribute__((objc_direct)) {
    NSData *gifData = (page && page.isAnimatedGIF) ? page.gifData : nil;
    if (gifData) {
        if (*cachedPtr == page && *viewPtr && !(*viewPtr).hidden) {
            return;
        }
        if (!*viewPtr) {
            NSImageView *iv = [[NSImageView alloc] initWithFrame:NSZeroRect];
            iv.animates = YES;
            iv.imageScaling = NSImageScaleProportionallyUpOrDown;
            iv.imageFrameStyle = NSImageFrameNone;
            [self addSubview:iv];
            *viewPtr = iv;
        }
        (*viewPtr).image = [[NSImage alloc] initWithData:gifData];
        (*viewPtr).hidden = NO;
        *cachedPtr = page;
    } else if (*viewPtr) {
        (*viewPtr).image = nil;
        (*viewPtr).hidden = YES;
        *cachedPtr = nil;
    }
}

- (void)layoutOverlays __attribute__((objc_direct)) {
    NSRect b = self.bounds;
    if (_openButton && !_openButton.hidden) {
        NSSize s = _openButton.frame.size;
        _openButton.frame = NSMakeRect(round((b.size.width - s.width) * 0.5),
                                       round((b.size.height - s.height) * 0.5),
                                       s.width, s.height);
    }
    if (_statusLabel && !_statusLabel.hidden) {
        NSSize s = _statusLabel.frame.size;
        CGFloat yOff = (_openButton && !_openButton.hidden) ? -36.0 : 0.0;
        _statusLabel.frame = NSMakeRect(round((b.size.width - s.width) * 0.5),
                                        round((b.size.height - s.height) * 0.5 + yOff),
                                        s.width, s.height);
    }
    [self layoutGIFOverlays];
}

- (void)layoutGIFOverlays __attribute__((objc_direct)) {
    if ((!_leftGIFView || _leftGIFView.hidden) && (!_rightGIFView || _rightGIFView.hidden)) {
        return;
    }
    CGRect leftR = CGRectZero, rightR = CGRectZero;
    [_renderer computeLeftRect:&leftR rightRect:&rightR totalSize:NULL forBounds:self.bounds flipped:NO];
    if (_leftGIFView && !_leftGIFView.hidden) _leftGIFView.frame = leftR;
    if (_rightGIFView && !_rightGIFView.hidden) _rightGIFView.frame = rightR;
}

- (void)handleOpenButton:(id)sender {
    (void)sender;
    if (_onChooseBookRequested) _onChooseBookRequested();
}

#pragma mark - Pinch-Zoom & Panning

- (void)magnifyWithEvent:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if ([_renderer zoomByFactor:(1.0 + event.magnification) anchorInView:p bounds:self.bounds]) {
        [self layoutGIFOverlays];
        [self renderNow];
        [self notifyZoomChanged];
    }
}

- (void)scrollWheel:(NSEvent *)event {
    if (_renderer.zoomMode != XSCZoomModeCustom) {
        [super scrollWheel:event];
        return;
    }
    CGFloat mult = event.hasPreciseScrollingDeltas ? 1.0 : 12.0;
    CGPoint pan = _renderer.panOffset;
    pan.x += event.scrollingDeltaX * mult;
    pan.y -= event.scrollingDeltaY * mult;
    _renderer.panOffset = pan;
    [_renderer clampPanOffsetForBounds:self.bounds];
    [self layoutGIFOverlays];
    [self renderNow];
}

- (void)mouseDown:(NSEvent *)event {
    if ([self.window.firstResponder isKindOfClass:[NSTextView class]]) {
        [self.window makeFirstResponder:nil];
    }
    if (_renderer.zoomMode == XSCZoomModeCustom) {
        _isDragging = YES;
        _lastDragPoint = [self convertPoint:event.locationInWindow fromView:nil];
    } else {
        [super mouseDown:event];
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_isDragging || _renderer.zoomMode != XSCZoomModeCustom) {
        [super mouseDragged:event];
        return;
    }
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    CGPoint pan = _renderer.panOffset;
    pan.x += (p.x - _lastDragPoint.x);
    pan.y += (p.y - _lastDragPoint.y);
    _renderer.panOffset = pan;
    _lastDragPoint = p;
    [_renderer clampPanOffsetForBounds:self.bounds];
    [self layoutGIFOverlays];
    [self renderNow];
}

- (void)mouseUp:(NSEvent *)event {
    _isDragging = NO;
    [super mouseUp:event];
}

#pragma mark - Context Menu (Single-Page Copy)

- (nullable NSMenu *)menuForEvent:(NSEvent *)event {
    if (!_renderer.leftPage && !_renderer.rightPage) {
        return nil;
    }
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    CGRect leftR = CGRectZero, rightR = CGRectZero;
    [_renderer computeLeftRect:&leftR rightRect:&rightR totalSize:NULL forBounds:self.bounds flipped:NO];

    XSCDecodedPage *hitPage = nil;
    if (_renderer.leftPage && CGRectContainsPoint(leftR, p)) {
        hitPage = _renderer.leftPage;
    } else if (_renderer.rightPage && CGRectContainsPoint(rightR, p)) {
        hitPage = _renderer.rightPage;
    }
    if (!hitPage) {
        return nil;
    }

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    NSMenuItem *copyPageItem = [[NSMenuItem alloc] initWithTitle:@"Copy Page"
                                                          action:@selector(handleContextCopyPage:)
                                                   keyEquivalent:@""];
    copyPageItem.target = self;
    copyPageItem.representedObject = hitPage;
    [menu addItem:copyPageItem];

    if (_renderer.leftPage && _renderer.rightPage && _onCopySpreadRequested) {
        NSMenuItem *copySpreadItem = [[NSMenuItem alloc] initWithTitle:@"Copy Spread"
                                                                action:@selector(handleContextCopySpread:)
                                                         keyEquivalent:@""];
        copySpreadItem.target = self;
        [menu addItem:copySpreadItem];
    }
    return menu;
}

- (void)handleContextCopyPage:(NSMenuItem *)sender {
    XSCDecodedPage *page = [sender.representedObject isKindOfClass:[XSCDecodedPage class]]
        ? (XSCDecodedPage *)sender.representedObject
        : nil;
    if (page && _onCopyPageRequested) {
        _onCopyPageRequested(page);
    }
}

- (void)handleContextCopySpread:(id)sender {
    (void)sender;
    if (_onCopySpreadRequested) {
        _onCopySpreadRequested();
    }
}

#pragma mark - Drag & Drop

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSPasteboard *pb = sender.draggingPasteboard;
    if ([pb canReadObjectForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]) {
        return NSDragOperationCopy;
    }
    return NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSPasteboard *pb = sender.draggingPasteboard;
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[[NSURL class]]
                                               options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (urls.count > 0 && _onOpenURLsDropped) {
        _onOpenURLsDropped(urls);
        return YES;
    }
    return NO;
}

@end
