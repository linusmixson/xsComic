#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <IOSurface/IOSurface.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "XSCArchive.h"
#import "XSCImageStore.h"
#import "XSCMetalCanvas.h"
#import "XSCReaderModel.h"

/*
 Pure-AppKit shell for xsComic (arm64, macOS 14+).

 Eliminating SwiftUI/AttributeGraph/NSHostingView cuts cold launch to ~40-70 ms
 and removes ~15-25 MB of idle UI footprint while unlocking two critical
 responsiveness paths:

   1. Parallel Finder launch: `application:openURLs:` fires during launch
      before window construction finishes, starting archive open + page-1
      decode in parallel with NSWindow and NSToolbar setup.

   2. Zero-hop key dispatch: `XSCWindow.sendEvent:` intercepts page-turn keys
      directly before `NSMenu.performKeyEquivalent:` (unless the first
      responder is an NSTextView editing the inline page-jump field). On a
      cache hit, keypress -> XSCReaderModel -> os_unfair_lock cache lookup ->
      CAMetalLayer draw completes synchronously in the same run-loop turn.
 */

static NSString * const kPrefSwapRTLPageTurnKeys = @"swapRTLPageTurnKeys";
static NSString * const kPrefContinueAcrossVolumes = @"continueAcrossVolumes";
static NSString * const kPrefUseAlternateIcon = @"useAlternateIcon";

static NSToolbarIdentifier const kXSCToolbarID = @"XSCToolbar";
static NSToolbarItemIdentifier const kToolbarSidebarID = @"sidebar";
static NSToolbarItemIdentifier const kToolbarOpenID = @"open";
static NSToolbarItemIdentifier const kToolbarDirectionID = @"direction";
static NSToolbarItemIdentifier const kToolbarPageModeID = @"pageMode";
static NSToolbarItemIdentifier const kToolbarPageIndicatorID = @"pageIndicator";
static NSToolbarItemIdentifier const kToolbarZoomOutID = @"zoomOut";
static NSToolbarItemIdentifier const kToolbarZoomLabelID = @"zoomLabel";
static NSToolbarItemIdentifier const kToolbarZoomInID = @"zoomIn";

#pragma mark - Preferences Helpers

static BOOL XSCPrefBool(NSString *key) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:key];
}

static void XSCApplyAppIconAsync(BOOL useAlternate) {
    if (!useAlternate) {
        NSApp.applicationIconImage = nil;
        return;
    }
    // Capture native icon on main thread before dispatching SVG rasterization off-main.
    NSImage *nativeIcon = [NSApp.applicationIconImage copy];
    NSURL *svgURL = [[NSBundle mainBundle] URLForResource:@"AppIcon-Azusa" withExtension:@"svg"];
    if (!nativeIcon || !svgURL) return;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSImage *artwork = [[NSImage alloc] initWithContentsOfURL:svgURL];
        if (!artwork) return;

        NSImage *composited = [NSImage imageWithSize:NSMakeSize(256, 256)
                                             flipped:NO
                                      drawingHandler:^BOOL(NSRect dstRect) {
            [artwork drawInRect:dstRect
                       fromRect:NSZeroRect
                      operation:NSCompositingOperationCopy
                       fraction:1.0];
            [nativeIcon drawInRect:dstRect
                          fromRect:NSZeroRect
                         operation:NSCompositingOperationDestinationIn
                          fraction:1.0];
            return YES;
        }];
        // Force realization off-main by drawing into a bitmap rep.
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL
                          pixelsWide:256
                          pixelsHigh:256
                       bitsPerSample:8
                     samplesPerPixel:4
                            hasAlpha:YES
                            isPlanar:NO
                      colorSpaceName:NSCalibratedRGBColorSpace
                         bytesPerRow:0
                        bitsPerPixel:0];
        if (rep) {
            NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            [NSGraphicsContext saveGraphicsState];
            [NSGraphicsContext setCurrentContext:ctx];
            [composited drawInRect:NSMakeRect(0, 0, 256, 256)
                          fromRect:NSZeroRect
                         operation:NSCompositingOperationCopy
                          fraction:1.0];
            [NSGraphicsContext restoreGraphicsState];
            NSImage *finalIcon = [[NSImage alloc] initWithSize:NSMakeSize(256, 256)];
            [finalIcon addRepresentation:rep];
            composited = finalIcon;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (XSCPrefBool(kPrefUseAlternateIcon)) {
                NSApp.applicationIconImage = composited;
            }
        });
    });
}

#pragma mark - Page & Spread Clipboard Helpers

static CGImageRef _Nullable XSCCreateOrientedCGImageFromPage(XSCDecodedPage * _Nullable page) {
    if (!page || !page.surface) return NULL;
    if (![page pinNonVolatile]) return NULL;

    IOSurfaceRef surf = page.surface;
    if (IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL) != KERN_SUCCESS) {
        return NULL;
    }

    size_t w = page.pixelWidth;
    size_t h = page.pixelHeight;
    size_t bpr = IOSurfaceGetBytesPerRow(surf);
    const void *base = IOSurfaceGetBaseAddress(surf);
    if (!base || w == 0 || h == 0 || bpr == 0) {
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
        return NULL;
    }

    CGColorSpaceRef cs = page.isGrayscale
        ? (CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2) ?: CGColorSpaceCreateDeviceGray())
        : (CGColorSpaceCreateWithName(kCGColorSpaceSRGB) ?: CGColorSpaceCreateDeviceRGB());
    size_t bpp = page.isGrayscale ? 8u : 32u;
    CGBitmapInfo bmi = page.isGrayscale
        ? (CGBitmapInfo)kCGImageAlphaNone
        : ((CGBitmapInfo)kCGImageAlphaPremultipliedFirst | (CGBitmapInfo)kCGBitmapByteOrder32Little);

    uint32_t orient = page.exifOrientation;
    if (orient <= 1u || orient > 8u) {
        // Fast path: upright page — copy surface bytes once into an immutable CFData-backed CGImage.
        NSData *pixelCopy = [NSData dataWithBytes:base length:bpr * h];
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixelCopy);
        CGImageRef img = provider
            ? CGImageCreate(w, h, 8u, bpp, bpr, cs, bmi, provider, NULL, false, kCGRenderingIntentDefault)
            : NULL;
        if (provider) CGDataProviderRelease(provider);
        CGColorSpaceRelease(cs);
        return img;
    }

    // Apply EXIF orientation 2..8 into an upright bitmap context while holding the read lock.
    CGDataProviderRef rawProv = CGDataProviderCreateWithData(NULL, base, bpr * h, NULL);
    CGImageRef rawImg = rawProv
        ? CGImageCreate(w, h, 8u, bpp, bpr, cs, bmi, rawProv, NULL, false, kCGRenderingIntentDefault)
        : NULL;
    if (rawProv) CGDataProviderRelease(rawProv);
    if (!rawImg) {
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
        CGColorSpaceRelease(cs);
        return NULL;
    }

    BOOL swapsAxes = (orient >= 5u && orient <= 8u);
    size_t ow = swapsAxes ? h : w;
    size_t oh = swapsAxes ? w : h;
    size_t outBpr = ow * (page.isGrayscale ? 1u : 4u);
    CGContextRef ctx = CGBitmapContextCreate(NULL, ow, oh, 8u, outBpr, cs, bmi);
    CGImageRef oriented = NULL;
    if (ctx) {
        CGAffineTransform t = CGAffineTransformIdentity;
        switch (orient) {
            case 2u: t = CGAffineTransformMake(-1,  0,  0,  1, (CGFloat)w, 0); break;
            case 3u: t = CGAffineTransformMake(-1,  0,  0, -1, (CGFloat)w, (CGFloat)h); break;
            case 4u: t = CGAffineTransformMake( 1,  0,  0, -1, 0,          (CGFloat)h); break;
            case 5u: t = CGAffineTransformMake( 0, -1, -1,  0, (CGFloat)h, (CGFloat)w); break;
            case 6u: t = CGAffineTransformMake( 0, -1,  1,  0, 0,          (CGFloat)w); break;
            case 7u: t = CGAffineTransformMake( 0,  1,  1,  0, 0,          0); break;
            case 8u: t = CGAffineTransformMake( 0,  1, -1,  0, (CGFloat)h, 0); break;
            default: break;
        }
        CGContextConcatCTM(ctx, t);
        CGContextSetBlendMode(ctx, kCGBlendModeCopy);
        CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), rawImg);
        oriented = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
    }

    CGImageRelease(rawImg);
    IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
    CGColorSpaceRelease(cs);
    return oriented;
}

static CGImageRef _Nullable XSCCreateSpreadCGImage(XSCDecodedPage * _Nullable leftPage,
                                                   XSCDecodedPage * _Nullable rightPage) {
    if (!leftPage && !rightPage) return NULL;
    if (leftPage && !rightPage) return XSCCreateOrientedCGImageFromPage(leftPage);
    if (!leftPage && rightPage) return XSCCreateOrientedCGImageFromPage(rightPage);

    CGImageRef leftCG = XSCCreateOrientedCGImageFromPage(leftPage);
    CGImageRef rightCG = XSCCreateOrientedCGImageFromPage(rightPage);
    if (!leftCG && !rightCG) return NULL;
    if (!leftCG) return rightCG;
    if (!rightCG) return leftCG;

    size_t lw = CGImageGetWidth(leftCG), lh = CGImageGetHeight(leftCG);
    size_t rw = CGImageGetWidth(rightCG), rh = CGImageGetHeight(rightCG);
    size_t totalW = lw + rw;
    size_t totalH = MAX(lh, rh);

    BOOL bothGray = (leftPage.isGrayscale && rightPage.isGrayscale);
    CGColorSpaceRef cs = bothGray
        ? (CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2) ?: CGColorSpaceCreateDeviceGray())
        : (CGColorSpaceCreateWithName(kCGColorSpaceSRGB) ?: CGColorSpaceCreateDeviceRGB());
    CGBitmapInfo bmi = bothGray
        ? (CGBitmapInfo)kCGImageAlphaNone
        : ((CGBitmapInfo)kCGImageAlphaPremultipliedFirst | (CGBitmapInfo)kCGBitmapByteOrder32Little);
    size_t outBpr = totalW * (bothGray ? 1u : 4u);

    CGContextRef ctx = CGBitmapContextCreate(NULL, totalW, totalH, 8u, outBpr, cs, bmi);
    CGImageRef spread = NULL;
    if (ctx) {
        if (lh != rh) {
            if (bothGray) {
                CGContextSetGrayFillColor(ctx, 1.0, 1.0);
            } else {
                CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
            }
            CGContextFillRect(ctx, CGRectMake(0, 0, (CGFloat)totalW, (CGFloat)totalH));
        }
        CGFloat leftY = floor(((CGFloat)totalH - (CGFloat)lh) * 0.5);
        CGFloat rightY = floor(((CGFloat)totalH - (CGFloat)rh) * 0.5);
        CGContextDrawImage(ctx, CGRectMake(0, leftY, (CGFloat)lw, (CGFloat)lh), leftCG);
        CGContextDrawImage(ctx, CGRectMake((CGFloat)lw, rightY, (CGFloat)rw, (CGFloat)rh), rightCG);
        spread = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
    }

    CGColorSpaceRelease(cs);
    CGImageRelease(leftCG);
    CGImageRelease(rightCG);
    return spread;
}

static void XSCCopyPagesToPasteboardAsync(XSCDecodedPage * _Nullable leftPage,
                                          XSCDecodedPage * _Nullable rightPage) {
    if (!leftPage && !rightPage) return;
    NSData *singleGifData = (leftPage && !rightPage && leftPage.isAnimatedGIF)
        ? leftPage.gifData
        : ((!leftPage && rightPage && rightPage.isAnimatedGIF) ? rightPage.gifData : nil);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            CGImageRef cg = XSCCreateSpreadCGImage(leftPage, rightPage);
            if (!cg) return;
            NSMutableData *pngData = [NSMutableData data];
            CGImageDestinationRef dst = CGImageDestinationCreateWithData(
                (__bridge CFMutableDataRef)pngData,
                (__bridge CFStringRef)UTTypePNG.identifier,
                1,
                NULL);
            BOOL ok = NO;
            if (dst) {
                CGImageDestinationAddImage(dst, cg, NULL);
                ok = CGImageDestinationFinalize(dst);
                CFRelease(dst);
            }
            CGImageRelease(cg);
            if (!ok || pngData.length == 0) return;

            dispatch_async(dispatch_get_main_queue(), ^{
                NSPasteboard *pb = [NSPasteboard generalPasteboard];
                [pb clearContents];
                [pb setData:pngData forType:NSPasteboardTypePNG];
                if (singleGifData.length > 0) {
                    [pb setData:singleGifData forType:UTTypeGIF.identifier];
                }
            });
        }
    });
}

static NSButton *XSCMakeSymbolToolbarButton(NSString *symbolName,
                                            NSString *accessibilityDesc,
                                            id target,
                                            SEL action) {
    NSImage *img = [NSImage imageWithSystemSymbolName:symbolName accessibilityDescription:accessibilityDesc];
    NSButton *btn = img
        ? [NSButton buttonWithImage:img target:target action:action]
        : [NSButton buttonWithTitle:accessibilityDesc target:target action:action];
    btn.bezelStyle = NSBezelStyleTexturedRounded;
    return btn;
}

#pragma mark - Dynamic Separator & Direct Key-Handling Window

@interface XSCDividerView : NSView
@end

@implementation XSCDividerView

- (BOOL)wantsUpdateLayer {
    return YES;
}

- (void)updateLayer {
    self.layer.backgroundColor = NSColor.separatorColor.CGColor;
}

@end

// In Release builds (-DXSC_COMPACT_PROTOCOLS=1), omit formal runtime adoption
// of AppKit delegate protocols so the compiler does not emit ~190 unused optional
// protocol method descriptors, selector refs, and type encodings into __TEXT and
// __DATA. AppKit dispatches these delegates strictly via respondsToSelector:.
// Debug and static-analysis builds keep full formal protocol conformance for
// compile-time signature checking.
#if defined(XSC_COMPACT_PROTOCOLS) && XSC_COMPACT_PROTOCOLS
#define XSC_APPKIT_PROTOCOLS(...)
#define XSC_DELEGATE_CAST(proto, obj) ((id<proto>)(obj))
#else
#define XSC_APPKIT_PROTOCOLS(...) , __VA_ARGS__
#define XSC_DELEGATE_CAST(proto, obj) (obj)
#endif

@class XSCWindowController;

@interface XSCPageNumberField : NSTextField
@property (nonatomic, copy, nullable) void (^onFocusRequested)(void);
@end

@implementation XSCPageNumberField

- (BOOL)mouseDownCanMoveWindow {
    return NO;
}

- (void)mouseDown:(NSEvent *)event {
    if (!self.enabled) return;
    BOOL wasEditing = (self.currentEditor != nil);
    if (!wasEditing && self.onFocusRequested) {
        self.onFocusRequested();
    }
    [super mouseDown:event];
    if (!wasEditing && self.currentEditor) {
        [self.currentEditor selectAll:nil];
    }
}

@end

@interface XSCWindow : NSWindow
@property (nonatomic, weak, nullable) XSCWindowController *keyController;
@end

#pragma mark - Reader Window Controller

@interface XSCWindowController : NSWindowController <
    XSCReaderModelDelegate
    XSC_APPKIT_PROTOCOLS(
        NSWindowDelegate,
        NSToolbarDelegate,
        NSTableViewDataSource,
        NSTableViewDelegate,
        NSTextFieldDelegate
    )
>
- (instancetype)initWithModel:(XSCReaderModel *)model;
- (BOOL)handleDirectKeyEvent:(NSEvent *)event __attribute__((objc_direct));
- (void)chooseBook:(nullable id)sender;
- (void)turnLeft:(nullable id)sender;
- (void)turnRight:(nullable id)sender;
- (void)toggleDirection:(nullable id)sender;
- (void)togglePageMode:(nullable id)sender;
- (void)beginPageJump:(nullable id)sender;
- (void)zoomToWindow:(nullable id)sender;
- (void)zoomActualSize:(nullable id)sender;
- (void)zoomIn:(nullable id)sender;
- (void)zoomOut:(nullable id)sender;
- (void)toggleSidebar:(nullable id)sender;
@end

@implementation XSCWindow

- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown) {
        if (![self.firstResponder isKindOfClass:[NSTextView class]]) {
            XSCWindowController *controller = self.keyController;
            if (controller && [controller handleDirectKeyEvent:event]) {
                return;
            }
        }
    }
    [super sendEvent:event];
}

@end

@implementation XSCWindowController {
    XSCReaderModel *_model;
    XSCMetalCanvas *_canvas;

    // Sidebar
    NSScrollView *_sidebarScroll;
    NSTableView *_sidebarTable;
    XSCDividerView *_sidebarDivider;
    NSLayoutConstraint *_sidebarWidthConstraint;
    NSLayoutConstraint *_sidebarDividerWidthConstraint;
    BOOL _showsSidebar;
    BOOL _updatingSidebarSelection;
    uint64_t _lastSidebarBookID;
    NSUInteger _lastPresentedIndex;

    // Toolbar controls
    NSSegmentedControl *_directionSegment;
    NSSegmentedControl *_pageModeSegment;
    NSStackView *_pageIndicatorContainer;
    XSCPageNumberField *_pageField;
    NSLayoutConstraint *_pageFieldWidthConstraint;
    NSTextField *_pageTotalLabel;
    BOOL _isEditingPageJump;
    NSButton *_zoomLabelButton;

    // Currently displayed pages (for Cmd-C page / spread copy)
    XSCDecodedPage *_displayedLeftPage;
    XSCDecodedPage *_displayedRightPage;

    NSString *_lastShownError;
}

- (instancetype)initWithModel:(XSCReaderModel *)model {
    NSRect frame = NSMakeRect(0, 0, 1024, 768);
    NSWindowStyleMask style = NSWindowStyleMaskTitled
        | NSWindowStyleMaskClosable
        | NSWindowStyleMaskMiniaturizable
        | NSWindowStyleMaskResizable;
    XSCWindow *window = [[XSCWindow alloc] initWithContentRect:frame
                                                     styleMask:style
                                                       backing:NSBackingStoreBuffered
                                                         defer:NO];
    window.title = @"xsComic";
    window.contentMinSize = NSMakeSize(640, 480);
    [window center];
    window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;

    self = [super initWithWindow:window];
    if (self) {
        _model = model;
        window.delegate = XSC_DELEGATE_CAST(NSWindowDelegate, self);
        window.keyController = self;
        [self buildContentHierarchy];
        [self buildToolbar];
        _model.delegate = self;
    }
    return self;
}

#pragma mark - NSWindowDelegate (Full-Screen Auto-Hide Toolbar)

- (NSApplicationPresentationOptions)window:(NSWindow *)window
      willUseFullScreenPresentationOptions:(NSApplicationPresentationOptions)proposedOptions {
    (void)window;
    return proposedOptions
        | NSApplicationPresentationFullScreen
        | NSApplicationPresentationAutoHideMenuBar
        | NSApplicationPresentationAutoHideDock
        | NSApplicationPresentationAutoHideToolbar;
}

- (void)buildContentHierarchy __attribute__((objc_direct)) {
    NSView *root = self.window.contentView;

    // Sidebar table (150pt collapsible)
    _sidebarTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    _sidebarTable.headerView = nil;
    _sidebarTable.rowHeight = 24.0;
    _sidebarTable.intercellSpacing = NSMakeSize(0, 2);
    _sidebarTable.allowsMultipleSelection = YES;
    _sidebarTable.allowsEmptySelection = YES;
    _sidebarTable.backgroundColor = [NSColor clearColor];
    _sidebarTable.dataSource = XSC_DELEGATE_CAST(NSTableViewDataSource, self);
    _sidebarTable.delegate = XSC_DELEGATE_CAST(NSTableViewDelegate, self);
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"page"];
    col.resizingMask = NSTableColumnAutoresizingMask;
    [_sidebarTable addTableColumn:col];

    _sidebarScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _sidebarScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _sidebarScroll.documentView = _sidebarTable;
    _sidebarScroll.hasVerticalScroller = YES;
    _sidebarScroll.autohidesScrollers = YES;
    _sidebarScroll.drawsBackground = NO;
    _sidebarScroll.hidden = YES;

    _sidebarDivider = [[XSCDividerView alloc] initWithFrame:NSZeroRect];
    _sidebarDivider.translatesAutoresizingMaskIntoConstraints = NO;
    _sidebarDivider.wantsLayer = YES;
    _sidebarDivider.hidden = YES;

    // Metal page canvas
    _canvas = [[XSCMetalCanvas alloc] initWithFrame:root.bounds];
    _canvas.translatesAutoresizingMaskIntoConstraints = NO;

    __weak typeof(self) weakSelf = self;
    _canvas.onZoomChanged = ^(XSCZoomMode mode, CGFloat effectiveScale) {
        [weakSelf updateZoomLabelForMode:mode scale:effectiveScale];
    };
    _canvas.onOpenURLsDropped = ^(NSArray<NSURL *> *urls) {
        if (urls.firstObject) {
            [weakSelf openBookURL:urls.firstObject];
        }
    };
    _canvas.onChooseBookRequested = ^{
        [weakSelf chooseBook:nil];
    };
    _canvas.onCopyPageRequested = ^(XSCDecodedPage *page) {
        [weakSelf copySinglePage:page];
    };
    _canvas.onCopySpreadRequested = ^{
        [weakSelf copy:nil];
    };

    [root addSubview:_sidebarScroll];
    [root addSubview:_sidebarDivider];
    [root addSubview:_canvas];

    _sidebarWidthConstraint = [_sidebarScroll.widthAnchor constraintEqualToConstant:0.0];
    _sidebarDividerWidthConstraint = [_sidebarDivider.widthAnchor constraintEqualToConstant:0.0];

    [NSLayoutConstraint activateConstraints:@[
        [_sidebarScroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [_sidebarScroll.topAnchor constraintEqualToAnchor:root.topAnchor],
        [_sidebarScroll.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        _sidebarWidthConstraint,

        [_sidebarDivider.leadingAnchor constraintEqualToAnchor:_sidebarScroll.trailingAnchor],
        [_sidebarDivider.topAnchor constraintEqualToAnchor:root.topAnchor],
        [_sidebarDivider.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        _sidebarDividerWidthConstraint,

        [_canvas.leadingAnchor constraintEqualToAnchor:_sidebarDivider.trailingAnchor],
        [_canvas.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [_canvas.topAnchor constraintEqualToAnchor:root.topAnchor],
        [_canvas.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
    ]];
}

- (void)buildToolbar __attribute__((objc_direct)) {
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:kXSCToolbarID];
    toolbar.delegate = XSC_DELEGATE_CAST(NSToolbarDelegate, self);
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    toolbar.allowsUserCustomization = NO;
    self.window.toolbar = toolbar;
}

- (void)openBookURL:(NSURL *)url __attribute__((objc_direct)) {
    [_model openURL:url];
}

#pragma mark - Direct Key Handling (Zero-Hop Fast Path)

- (BOOL)handleDirectKeyEvent:(NSEvent *)event __attribute__((objc_direct)) {
    NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    NSString *chars = event.charactersIgnoringModifiers;
    if (chars.length == 0) return NO;
    unichar ch = [chars characterAtIndex:0];

    // Allow Cmd+= as an alias for Zoom In (alongside Cmd++).
    if (mods == NSEventModifierFlagCommand && ch == '=') {
        [self zoomIn:nil];
        return YES;
    }

    // Ignore other Cmd/Ctrl/Option shortcuts so menu commands work normally.
    if (mods & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) {
        return NO;
    }

    BOOL swapRTL = XSCPrefBool(kPrefSwapRTLPageTurnKeys);
    BOOL continueVols = XSCPrefBool(kPrefContinueAcrossVolumes);

    switch (ch) {
        case NSLeftArrowFunctionKey:
            [_model turnPageForKey:XSCPageTurnKeyLeft
               swapRTLPageTurnKeys:swapRTL
             continueAcrossVolumes:continueVols];
            return YES;
        case NSRightArrowFunctionKey:
            [_model turnPageForKey:XSCPageTurnKeyRight
               swapRTLPageTurnKeys:swapRTL
             continueAcrossVolumes:continueVols];
            return YES;
        case ' ':
            if (mods & NSEventModifierFlagShift) {
                [_model goBackwardContinueAcrossVolumes:continueVols];
            } else {
                [_model goForwardContinueAcrossVolumes:continueVols];
            }
            return YES;
        case NSPageDownFunctionKey:
            [_model goForwardContinueAcrossVolumes:continueVols];
            return YES;
        case NSPageUpFunctionKey:
            [_model goBackwardContinueAcrossVolumes:continueVols];
            return YES;
        case NSHomeFunctionKey:
            [_model jumpToOneBasedPageNumber:1];
            return YES;
        case NSEndFunctionKey:
            if (_model.book && _model.book.pageCount > 0) {
                [_model jumpToOneBasedPageNumber:(NSInteger)_model.book.pageCount];
            }
            return YES;
        default:
            return NO;
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
    if (menuItem.action == @selector(beginPageJump:)) {
        return (_model.book != nil && _model.book.pageCount > 0);
    }
    if (menuItem.action == @selector(copy:)) {
        return (_displayedLeftPage != nil || _displayedRightPage != nil);
    }
    return YES;
}

#pragma mark - Actions

- (void)copy:(id)sender {
    (void)sender;
    if (!_displayedLeftPage && !_displayedRightPage) return;
    XSCCopyPagesToPasteboardAsync(_displayedLeftPage, _displayedRightPage);
}

- (void)copySinglePage:(XSCDecodedPage *)page __attribute__((objc_direct)) {
    if (!page) return;
    XSCCopyPagesToPasteboardAsync(page, nil);
}

- (void)chooseBook:(id)sender {
    (void)sender;
    NSWindow *win = self.window;
    if (!win || win.attachedSheet != nil) return;

    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.title = @"Open Comic Book";
    panel.prompt = @"Open";
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = NO;

    NSArray<NSString *> *exts = @[@"cb7", @"cbr", @"cbt", @"cbz", @"7z", @"rar", @"tar", @"zip"];
    NSMutableArray<UTType *> *types = [NSMutableArray arrayWithCapacity:exts.count + 1];
    [types addObject:UTTypeFolder];
    for (NSString *ext in exts) {
        UTType *t = [UTType typeWithFilenameExtension:ext];
        if (t) [types addObject:t];
    }
    panel.allowedContentTypes = types;

    [panel beginSheetModalForWindow:win completionHandler:^(NSModalResponse result) {
        NSURL *chosenURL = panel.URL;
        if (result == NSModalResponseOK && chosenURL) {
            [self->_model openURL:chosenURL];
        }
    }];
}

- (void)turnLeft:(id)sender {
    (void)sender;
    [_model turnPageForKey:XSCPageTurnKeyLeft
       swapRTLPageTurnKeys:XSCPrefBool(kPrefSwapRTLPageTurnKeys)
     continueAcrossVolumes:XSCPrefBool(kPrefContinueAcrossVolumes)];
}

- (void)turnRight:(id)sender {
    (void)sender;
    [_model turnPageForKey:XSCPageTurnKeyRight
       swapRTLPageTurnKeys:XSCPrefBool(kPrefSwapRTLPageTurnKeys)
     continueAcrossVolumes:XSCPrefBool(kPrefContinueAcrossVolumes)];
}

- (void)toggleDirection:(id)sender {
    (void)sender;
    [_model toggleDirection];
}

- (void)directionSegmentChanged:(NSSegmentedControl *)sender {
    XSCReadingDirection target = (sender.selectedSegment == 1)
        ? XSCReadingDirectionRTL
        : XSCReadingDirectionLTR;
    if (_model.direction != target) {
        [_model toggleDirection];
    }
}

- (void)togglePageMode:(id)sender {
    (void)sender;
    [_model togglePageMode];
}

- (void)pageModeSegmentChanged:(NSSegmentedControl *)sender {
    XSCPageMode target = (sender.selectedSegment == 1)
        ? XSCPageModeDouble
        : XSCPageModeSingle;
    if (_model.pageMode != target) {
        [_model togglePageMode];
    }
}

- (void)zoomToWindow:(id)sender {
    (void)sender;
    [_canvas setFitMode];
    [self updateZoomLabelForMode:_canvas.zoomMode scale:_canvas.zoomScale];
}

- (void)zoomActualSize:(id)sender {
    (void)sender;
    [_canvas setCustomScale:1.0];
    [self updateZoomLabelForMode:_canvas.zoomMode scale:_canvas.zoomScale];
}

- (void)zoomLabelClicked:(id)sender {
    (void)sender;
    if (_canvas.zoomMode == XSCZoomModeFit) {
        [self zoomActualSize:nil];
    } else {
        [self zoomToWindow:nil];
    }
}

- (void)zoomIn:(id)sender {
    (void)sender;
    [_canvas adjustZoomByFactor:1.25];
    [self updateZoomLabelForMode:_canvas.zoomMode scale:_canvas.zoomScale];
}

- (void)zoomOut:(id)sender {
    (void)sender;
    [_canvas adjustZoomByFactor:0.8];
    [self updateZoomLabelForMode:_canvas.zoomMode scale:_canvas.zoomScale];
}

- (void)toggleSidebar:(id)sender {
    (void)sender;
    _showsSidebar = !_showsSidebar;
    _sidebarScroll.hidden = !_showsSidebar;
    _sidebarDivider.hidden = !_showsSidebar;
    _sidebarWidthConstraint.constant = _showsSidebar ? 150.0 : 0.0;
    _sidebarDividerWidthConstraint.constant = _showsSidebar ? 1.0 : 0.0;
    if (_showsSidebar) {
        [self syncSidebarSelection];
    }
}

#pragma mark - Inline Page Jump Editor

- (NSString *)pageNumeratorText __attribute__((objc_direct)) {
    XSCBook *book = _model.book;
    if (!book || book.pageCount == 0) return @"";
    NSUInteger start = _model.currentIndex + 1;
    NSUInteger step = (_model.pageMode == XSCPageModeDouble) ? 2 : 1;
    NSUInteger end = MIN(_model.currentIndex + step, book.pageCount);
    if (start == end) {
        return [NSString stringWithFormat:@"%lu", (unsigned long)start];
    }
    return [NSString stringWithFormat:@"%lu\u2013%lu", (unsigned long)start, (unsigned long)end];
}

- (void)updatePageFieldWidth __attribute__((objc_direct)) {
    NSFont *font = _pageField.font;
    if (!_pageField || !_pageFieldWidthConstraint || !font) return;
    NSDictionary *attrs = @{NSFontAttributeName: font};
    NSString *curText = _pageField.stringValue ?: @"";
    CGFloat curW = ceil([curText sizeWithAttributes:attrs].width) + 4.0;
    if (_isEditingPageJump) {
        NSUInteger total = _model.book ? _model.book.pageCount : 0;
        NSString *maxStr = [NSString stringWithFormat:@"%lu", (unsigned long)MAX(total, 100u)];
        CGFloat editW = ceil([maxStr sizeWithAttributes:attrs].width) + 10.0;
        _pageFieldWidthConstraint.constant = MAX(curW, editW);
    } else {
        _pageFieldWidthConstraint.constant = MAX(14.0, curW);
    }
}

- (void)syncPageIndicatorFields __attribute__((objc_direct)) {
    XSCBook *book = _model.book;
    BOOL hasPages = (book != nil && book.pageCount > 0);
    _pageIndicatorContainer.hidden = !hasPages;
    _pageField.enabled = hasPages;
    if (!hasPages) {
        _pageField.stringValue = @"";
        _pageTotalLabel.stringValue = @"";
        return;
    }
    if (!_isEditingPageJump) {
        _pageField.stringValue = [self pageNumeratorText];
    }
    _pageTotalLabel.stringValue = [NSString stringWithFormat:@"/ %lu", (unsigned long)book.pageCount];
    [self updatePageFieldWidth];
}

- (void)preparePageFieldForEditing __attribute__((objc_direct)) {
    if (!_model.book || _model.book.pageCount == 0) return;
    _isEditingPageJump = YES;
    _pageField.stringValue = [NSString stringWithFormat:@"%lu",
                              (unsigned long)(_model.currentIndex + 1)];
    [self updatePageFieldWidth];
}

- (void)beginPageJump:(id)sender {
    (void)sender;
    if (!_model.book || _model.book.pageCount == 0) return;
    [self preparePageFieldForEditing];
    [self.window makeFirstResponder:_pageField];
    if (_pageField.currentEditor) {
        [_pageField.currentEditor selectAll:nil];
    } else {
        [_pageField selectText:nil];
    }
}

- (void)endPageJumpEditing __attribute__((objc_direct)) {
    _isEditingPageJump = NO;
    [self syncPageIndicatorFields];
    NSResponder *fr = self.window.firstResponder;
    if ([fr isKindOfClass:[NSTextView class]]
        && [(NSTextView *)fr delegate] == (id)_pageField) {
        [self.window makeFirstResponder:nil];
    }
}

- (void)controlTextDidBeginEditing:(NSNotification *)obj {
    if (obj.object == _pageField && !_isEditingPageJump) {
        [self preparePageFieldForEditing];
        if (_pageField.currentEditor) {
            [_pageField.currentEditor selectAll:nil];
        }
    }
}

- (void)controlTextDidChange:(NSNotification *)obj {
    if (obj.object == _pageField && _isEditingPageJump) {
        [self updatePageFieldWidth];
    }
}

- (BOOL)control:(NSControl *)control
       textView:(NSTextView *)textView
doCommandBySelector:(SEL)commandSelector {
    (void)control;
    (void)textView;
    if (commandSelector == @selector(insertNewline:)) {
        NSString *trimmed = [_pageField.stringValue
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSScanner *scanner = [NSScanner scannerWithString:trimmed];
        NSInteger pageNum = 0;
        if (trimmed.length > 0
            && [scanner scanInteger:&pageNum]
            && scanner.isAtEnd
            && [_model jumpToOneBasedPageNumber:pageNum]) {
            [self endPageJumpEditing];
        } else {
            NSBeep();
            if (_pageField.currentEditor) {
                [_pageField.currentEditor selectAll:nil];
            }
        }
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
        [self endPageJumpEditing];
        return YES;
    }
    return NO;
}

- (void)controlTextDidEndEditing:(NSNotification *)obj {
    (void)obj;
    if (_isEditingPageJump) {
        _isEditingPageJump = NO;
        [self syncPageIndicatorFields];
    }
}

#pragma mark - XSCReaderModelDelegate

- (void)readerModel:(XSCReaderModel *)model
     displayLeftPage:(XSCDecodedPage *)leftPage
           rightPage:(XSCDecodedPage *)rightPage
        showEmptyCTA:(BOOL)showEmptyCTA
           isLoading:(BOOL)isLoading
          statusText:(NSString *)statusText {
    (void)model;
    _displayedLeftPage = leftPage;
    _displayedRightPage = rightPage;
    [_canvas displayLeftPage:leftPage
                   rightPage:rightPage
                showEmptyCTA:showEmptyCTA
                   isLoading:isLoading
                  statusText:statusText];
}

- (void)readerModelDidUpdateState:(XSCReaderModel *)model {
    self.window.title = model.book ? model.book.displayTitle : @"xsComic";
    self.window.representedURL = model.book ? model.book.sourceURL : nil;

    _directionSegment.selectedSegment = (model.direction == XSCReadingDirectionRTL) ? 1 : 0;
    _pageModeSegment.selectedSegment = (model.pageMode == XSCPageModeDouble) ? 1 : 0;

    if (_isEditingPageJump && model.book.bookID != _lastSidebarBookID) {
        [self endPageJumpEditing];
    } else {
        [self syncPageIndicatorFields];
    }

    uint64_t bookID = model.book ? model.book.bookID : 0;
    BOOL bookChanged = (bookID != _lastSidebarBookID);
    BOOL indexChanged = (model.currentIndex != _lastPresentedIndex);
    if (bookChanged) {
        _lastSidebarBookID = bookID;
        [_sidebarTable reloadData];
    }
    if (bookChanged || indexChanged) {
        _lastPresentedIndex = model.currentIndex;
        [_canvas resetPan];
    }
    if (_showsSidebar) {
        [self syncSidebarSelection];
    }

    NSString *errMsg = model.errorMessage;
    NSWindow *win = self.window;
    if (errMsg && ![errMsg isEqualToString:_lastShownError]) {
        _lastShownError = [errMsg copy];
        if (win) {
            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"Couldn\u2019t Open Book";
            alert.informativeText = errMsg;
            alert.alertStyle = NSAlertStyleWarning;
            [alert addButtonWithTitle:@"OK"];
            [alert beginSheetModalForWindow:win completionHandler:nil];
        }
    } else if (!errMsg) {
        _lastShownError = nil;
    }
}

- (void)syncSidebarSelection __attribute__((objc_direct)) {
    if (!_model.book || _model.book.pageCount == 0) {
        _updatingSidebarSelection = YES;
        [_sidebarTable deselectAll:nil];
        _updatingSidebarSelection = NO;
        return;
    }
    NSUInteger step = (_model.pageMode == XSCPageModeDouble) ? 2 : 1;
    NSUInteger len = MIN(step, _model.book.pageCount - _model.currentIndex);
    NSIndexSet *rows = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(_model.currentIndex, len)];
    _updatingSidebarSelection = YES;
    [_sidebarTable selectRowIndexes:rows byExtendingSelection:NO];
    [_sidebarTable scrollRowToVisible:(NSInteger)_model.currentIndex];
    _updatingSidebarSelection = NO;
}

- (void)updateZoomLabelForMode:(XSCZoomMode)mode scale:(CGFloat)scale __attribute__((objc_direct)) {
    if (!_zoomLabelButton) return;
    if (mode == XSCZoomModeFit) {
        _zoomLabelButton.title = @"Fit";
    } else {
        long pct = lrint(scale * 100.0);
        _zoomLabelButton.title = (pct == 100)
            ? @"1:1"
            : [NSString stringWithFormat:@"%ld%%", pct];
    }
}

#pragma mark - NSTableViewDataSource / Delegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return (NSInteger)(_model.book ? _model.book.pageCount : 0);
}

- (NSView *)tableView:(NSTableView *)tableView
   viewForTableColumn:(NSTableColumn *)tableColumn
                  row:(NSInteger)row {
    (void)tableColumn;
    static NSUserInterfaceItemIdentifier const cellID = @"PageRow";
    NSTextField *label = [tableView makeViewWithIdentifier:cellID owner:self];
    if (!label) {
        label = [NSTextField labelWithString:@""];
        label.identifier = cellID;
        label.font = [NSFont monospacedDigitSystemFontOfSize:12.0 weight:NSFontWeightRegular];
        label.lineBreakMode = NSLineBreakByTruncatingTail;
    }
    label.stringValue = [NSString stringWithFormat:@"Page %ld", (long)(row + 1)];
    return label;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    (void)notification;
    if (_updatingSidebarSelection) return;
    NSInteger row = _sidebarTable.selectedRow;
    if (row >= 0) {
        [_model jumpToOneBasedPageNumber:(row + 1)];
        [self.window makeFirstResponder:_canvas];
    }
}

#pragma mark - NSToolbarDelegate

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    (void)toolbar;
    return @[
        kToolbarSidebarID,
        kToolbarOpenID,
        NSToolbarFlexibleSpaceItemIdentifier,
        kToolbarDirectionID,
        kToolbarPageModeID,
        kToolbarPageIndicatorID,
        NSToolbarFlexibleSpaceItemIdentifier,
        kToolbarZoomOutID,
        kToolbarZoomLabelID,
        kToolbarZoomInID,
    ];
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar
     itemForItemIdentifier:(NSToolbarItemIdentifier)itemIdentifier
 willBeInsertedIntoToolbar:(BOOL)flag {
    (void)toolbar;
    (void)flag;
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];

    if ([itemIdentifier isEqualToString:kToolbarSidebarID]) {
        item.view = XSCMakeSymbolToolbarButton(@"sidebar.left", @"Sidebar", self, @selector(toggleSidebar:));
        item.toolTip = @"Toggle page sidebar";
    } else if ([itemIdentifier isEqualToString:kToolbarOpenID]) {
        item.view = XSCMakeSymbolToolbarButton(@"folder", @"Open", self, @selector(chooseBook:));
        item.toolTip = @"Open comic book";
    } else if ([itemIdentifier isEqualToString:kToolbarDirectionID]) {
        _directionSegment = [NSSegmentedControl segmentedControlWithLabels:@[@"LTR", @"RTL"]
                                                              trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                    target:self
                                                                    action:@selector(directionSegmentChanged:)];
        _directionSegment.selectedSegment = 0;
        item.view = _directionSegment;
        item.toolTip = @"Reading direction";
    } else if ([itemIdentifier isEqualToString:kToolbarPageModeID]) {
        NSImage *single = [NSImage imageWithSystemSymbolName:@"rectangle"
                                    accessibilityDescription:@"Single Page"];
        NSImage *dbl = [NSImage imageWithSystemSymbolName:@"rectangle.split.2x1"
                                 accessibilityDescription:@"Double Page"];
        if (single && dbl) {
            _pageModeSegment = [NSSegmentedControl segmentedControlWithImages:@[single, dbl]
                                                                 trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                       target:self
                                                                       action:@selector(pageModeSegmentChanged:)];
        } else {
            _pageModeSegment = [NSSegmentedControl segmentedControlWithLabels:@[@"1P", @"2P"]
                                                                 trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                       target:self
                                                                       action:@selector(pageModeSegmentChanged:)];
        }
        _pageModeSegment.selectedSegment = 0;
        item.view = _pageModeSegment;
        item.toolTip = @"Page mode";
    } else if ([itemIdentifier isEqualToString:kToolbarPageIndicatorID]) {
        _pageField = [[XSCPageNumberField alloc] initWithFrame:NSZeroRect];
        _pageField.translatesAutoresizingMaskIntoConstraints = NO;
        _pageField.editable = YES;
        _pageField.selectable = YES;
        _pageField.bezeled = NO;
        _pageField.drawsBackground = NO;
        _pageField.focusRingType = NSFocusRingTypeNone;
        _pageField.alignment = NSTextAlignmentRight;
        _pageField.font = [NSFont monospacedDigitSystemFontOfSize:12.0 weight:NSFontWeightRegular];
        _pageField.placeholderString = @"";
        _pageField.usesSingleLineMode = YES;
        _pageField.cell.scrollable = YES;
        _pageField.delegate = XSC_DELEGATE_CAST(NSTextFieldDelegate, self);
        __weak typeof(self) weakSelf = self;
        _pageField.onFocusRequested = ^{
            [weakSelf preparePageFieldForEditing];
        };
        _pageFieldWidthConstraint = [_pageField.widthAnchor constraintEqualToConstant:18.0];
        _pageFieldWidthConstraint.active = YES;

        _pageTotalLabel = [NSTextField labelWithString:@""];
        _pageTotalLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _pageTotalLabel.font = [NSFont monospacedDigitSystemFontOfSize:12.0 weight:NSFontWeightRegular];
        _pageTotalLabel.textColor = NSColor.secondaryLabelColor;
        [_pageTotalLabel setContentHuggingPriority:NSLayoutPriorityRequired
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
        [_pageTotalLabel setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                                  forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSClickGestureRecognizer *totalClick = [[NSClickGestureRecognizer alloc]
            initWithTarget:self action:@selector(beginPageJump:)];
        [_pageTotalLabel addGestureRecognizer:totalClick];

        _pageIndicatorContainer = [NSStackView stackViewWithViews:@[_pageField, _pageTotalLabel]];
        _pageIndicatorContainer.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        _pageIndicatorContainer.alignment = NSLayoutAttributeFirstBaseline;
        _pageIndicatorContainer.spacing = 4.0;
        _pageIndicatorContainer.edgeInsets = NSEdgeInsetsMake(0, 10, 0, 10);
        _pageIndicatorContainer.hidden = YES;

        item.view = _pageIndicatorContainer;
        item.toolTip = @"Click page number or press \u21e7\u2318G to go to page";
    } else if ([itemIdentifier isEqualToString:kToolbarZoomOutID]) {
        item.view = XSCMakeSymbolToolbarButton(@"minus", @"Zoom Out", self, @selector(zoomOut:));
        item.toolTip = @"Zoom Out";
    } else if ([itemIdentifier isEqualToString:kToolbarZoomLabelID]) {
        _zoomLabelButton = [NSButton buttonWithTitle:@"Fit"
                                              target:self
                                              action:@selector(zoomLabelClicked:)];
        _zoomLabelButton.bezelStyle = NSBezelStyleTexturedRounded;
        _zoomLabelButton.font = [NSFont monospacedDigitSystemFontOfSize:12.0 weight:NSFontWeightRegular];
        _zoomLabelButton.frame = NSMakeRect(0, 0, 56, 24);
        item.view = _zoomLabelButton;
        item.toolTip = @"Toggle Fit / Actual Size";
    } else if ([itemIdentifier isEqualToString:kToolbarZoomInID]) {
        item.view = XSCMakeSymbolToolbarButton(@"plus", @"Zoom In", self, @selector(zoomIn:));
        item.toolTip = @"Zoom In";
    }
    return item;
}

@end

#pragma mark - Lazy Preferences Window Controller

@interface XSCPrefsController : NSWindowController
@end

@implementation XSCPrefsController

- (instancetype)init {
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 420, 140)
                                                styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"Settings";
    [win center];
    self = [super initWithWindow:win];
    if (self) {
        NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        stack.orientation = NSUserInterfaceLayoutOrientationVertical;
        stack.alignment = NSLayoutAttributeLeading;
        stack.spacing = 12.0;

        NSButton *swapBtn = [self checkboxWithTitle:@"Swap left and right page-turn keys in RTL mode"
                                                key:kPrefSwapRTLPageTurnKeys
                                             action:@selector(toggleSwapRTL:)];
        NSButton *contBtn = [self checkboxWithTitle:@"Continue into adjacent volumes"
                                                key:kPrefContinueAcrossVolumes
                                             action:@selector(toggleContinueVolumes:)];
        NSButton *iconBtn = [self checkboxWithTitle:@"Use alternate app icon"
                                                key:kPrefUseAlternateIcon
                                             action:@selector(toggleAlternateIcon:)];

        [stack addArrangedSubview:swapBtn];
        [stack addArrangedSubview:contBtn];
        [stack addArrangedSubview:iconBtn];

        NSView *content = win.contentView;
        [content addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20.0],
            [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20.0],
            [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:20.0],
            [stack.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:-20.0],
        ]];
    }
    return self;
}

- (NSButton *)checkboxWithTitle:(NSString *)title key:(NSString *)key action:(SEL)action __attribute__((objc_direct)) {
    NSButton *btn = [NSButton checkboxWithTitle:title target:self action:action];
    btn.state = XSCPrefBool(key) ? NSControlStateValueOn : NSControlStateValueOff;
    return btn;
}

- (void)toggleSwapRTL:(NSButton *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:(sender.state == NSControlStateValueOn)
                                            forKey:kPrefSwapRTLPageTurnKeys];
}

- (void)toggleContinueVolumes:(NSButton *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:(sender.state == NSControlStateValueOn)
                                            forKey:kPrefContinueAcrossVolumes];
}

- (void)toggleAlternateIcon:(NSButton *)sender {
    BOOL enabled = (sender.state == NSControlStateValueOn);
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kPrefUseAlternateIcon];
    XSCApplyAppIconAsync(enabled);
}

@end

#pragma mark - App Delegate & Main Menu

#if defined(XSC_COMPACT_PROTOCOLS) && XSC_COMPACT_PROTOCOLS
@interface XSCAppDelegate : NSObject
#else
@interface XSCAppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
#endif
@end

@implementation XSCAppDelegate {
    XSCReaderModel *_model;
    XSCWindowController *_windowController;
    XSCPrefsController *_prefsController;
    NSMenu *_openRecentMenu;
}

- (XSCReaderModel *)ensureModel __attribute__((objc_direct)) {
    if (!_model) {
        _model = [[XSCReaderModel alloc] init];
    }
    return _model;
}

- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    (void)application;
    NSURL *firstURL = urls.firstObject;
    if (firstURL) {
        // Start archive open + page-1 decode IMMEDIATELY in parallel with window construction!
        [[self ensureModel] openURL:firstURL];
    }
    if (_windowController) {
        [_windowController showWindow:nil];
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        kPrefSwapRTLPageTurnKeys: @NO,
        kPrefContinueAcrossVolumes: @YES,
        kPrefUseAlternateIcon: @NO,
    }];

    [self ensureModel];
    _windowController = [[XSCWindowController alloc] initWithModel:_model];
    [self buildMainMenu];

    [_windowController showWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];

    if (!_model.book && !_model.isLoading) {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        for (NSUInteger i = 1; i < args.count; i++) {
            NSString *arg = args[i];
            if (![arg hasPrefix:@"-"] && [NSFileManager.defaultManager fileExistsAtPath:arg]) {
                [_model openURL:[NSURL fileURLWithPath:arg]];
                break;
            }
        }
    }

    if (XSCPrefBool(kPrefUseAlternateIcon)) {
        XSCApplyAppIconAsync(YES);
    }
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    if (!flag && _windowController) {
        [_windowController showWindow:nil];
    }
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [_model flushSavedState];
}

- (void)openRecentBook:(NSMenuItem *)sender {
    NSURL *url = [sender.representedObject isKindOfClass:[NSURL class]]
        ? (NSURL *)sender.representedObject
        : nil;
    if (!url) return;
    [[self ensureModel] openURL:url];
    if (_windowController) {
        [_windowController showWindow:nil];
    }
}

- (void)clearRecentBooks:(id)sender {
    (void)sender;
    [[self ensureModel] clearRecentBooks];
    [[NSDocumentController sharedDocumentController] clearRecentDocuments:nil];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu != _openRecentMenu) return;
    [menu removeAllItems];

    NSArray<NSURL *> *recents = [[self ensureModel] recentBookURLs];
    NSCountedSet<NSString *> *nameCounts = [NSCountedSet setWithCapacity:recents.count];
    for (NSURL *url in recents) {
        NSString *name = url.lastPathComponent ?: url.path ?: @"";
        [nameCounts addObject:name];
    }

    for (NSURL *url in recents) {
        NSString *name = url.lastPathComponent ?: url.path ?: @"Untitled";
        NSString *title = name;
        if ([nameCounts countForObject:name] > 1) {
            NSString *parent = url.URLByDeletingLastPathComponent.lastPathComponent;
            if (parent.length > 0 && ![parent isEqualToString:@"/"]) {
                title = [NSString stringWithFormat:@"%@ \u2014 %@", name, parent];
            }
        }
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title
                                                      action:@selector(openRecentBook:)
                                               keyEquivalent:@""];
        item.target = self;
        item.representedObject = url;
        item.enabled = YES;
        [menu addItem:item];
    }

    if (recents.count > 0) {
        [menu addItem:[NSMenuItem separatorItem]];
    }
    NSMenuItem *clearItem = [[NSMenuItem alloc] initWithTitle:@"Clear Menu"
                                                       action:@selector(clearRecentBooks:)
                                                keyEquivalent:@""];
    clearItem.target = self;
    clearItem.enabled = (recents.count > 0);
    [menu addItem:clearItem];
}

- (void)chooseBook:(id)sender {
    if (_windowController) {
        [_windowController showWindow:nil];
        [_windowController chooseBook:sender];
    }
}

- (void)showPreferences:(id)sender {
    (void)sender;
    if (!_prefsController) {
        _prefsController = [[XSCPrefsController alloc] init];
    }
    [_prefsController showWindow:nil];
}

- (void)buildMainMenu __attribute__((objc_direct)) {
    NSMenu *mainMenu = [[NSMenu alloc] init];

    // App menu
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"xsComic"];
    [appMenu addItemWithTitle:@"About xsComic"
                       action:@selector(orderFrontStandardAboutPanel:)
                keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *prefs = [appMenu addItemWithTitle:@"Settings\u2026"
                                           action:@selector(showPreferences:)
                                    keyEquivalent:@","];
    prefs.target = self;
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Hide xsComic"
                       action:@selector(hide:)
                keyEquivalent:@"h"];
    NSMenuItem *hideOthers = [appMenu addItemWithTitle:@"Hide Others"
                                                action:@selector(hideOtherApplications:)
                                         keyEquivalent:@"h"];
    hideOthers.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    [appMenu addItemWithTitle:@"Show All"
                       action:@selector(unhideAllApplications:)
                keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit xsComic"
                       action:@selector(terminate:)
                keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    [mainMenu addItem:appItem];

    // File menu
    NSMenuItem *fileItem = [[NSMenuItem alloc] init];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    [fileMenu addItemWithTitle:@"Open\u2026"
                        action:@selector(chooseBook:)
                 keyEquivalent:@"o"];
    NSMenuItem *recentItem = [[NSMenuItem alloc] initWithTitle:@"Open Recent"
                                                        action:nil
                                                 keyEquivalent:@""];
    _openRecentMenu = [[NSMenu alloc] initWithTitle:@"Open Recent"];
    _openRecentMenu.delegate = XSC_DELEGATE_CAST(NSMenuDelegate, self);
    _openRecentMenu.autoenablesItems = NO;
    recentItem.submenu = _openRecentMenu;
    [fileMenu addItem:recentItem];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"Close"
                        action:@selector(performClose:)
                 keyEquivalent:@"w"];
    fileItem.submenu = fileMenu;
    [mainMenu addItem:fileItem];

    // Edit menu
    NSMenuItem *editItem = [[NSMenuItem alloc] init];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    editItem.submenu = editMenu;
    [mainMenu addItem:editItem];

    // Reading menu
    NSMenuItem *readItem = [[NSMenuItem alloc] init];
    NSMenu *readMenu = [[NSMenu alloc] initWithTitle:@"Reading"];

    unichar leftCh = NSLeftArrowFunctionKey;
    NSMenuItem *leftItem = [readMenu addItemWithTitle:@"Left"
                                               action:@selector(turnLeft:)
                                        keyEquivalent:[NSString stringWithCharacters:&leftCh length:1]];
    leftItem.keyEquivalentModifierMask = 0;

    unichar rightCh = NSRightArrowFunctionKey;
    NSMenuItem *rightItem = [readMenu addItemWithTitle:@"Right"
                                                action:@selector(turnRight:)
                                         keyEquivalent:[NSString stringWithCharacters:&rightCh length:1]];
    rightItem.keyEquivalentModifierMask = 0;

    [readMenu addItem:[NSMenuItem separatorItem]];
    [readMenu addItemWithTitle:@"Toggle Reading Direction"
                        action:@selector(toggleDirection:)
                 keyEquivalent:@"d"];
    [readMenu addItemWithTitle:@"Toggle Page Mode"
                        action:@selector(togglePageMode:)
                 keyEquivalent:@"p"];
    NSMenuItem *jumpItem = [readMenu addItemWithTitle:@"Go to Page\u2026"
                                               action:@selector(beginPageJump:)
                                        keyEquivalent:@"g"];
    jumpItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;

    [readMenu addItem:[NSMenuItem separatorItem]];
    [readMenu addItemWithTitle:@"Zoom to Window"
                        action:@selector(zoomToWindow:)
                 keyEquivalent:@"0"];
    [readMenu addItemWithTitle:@"Actual Size"
                        action:@selector(zoomActualSize:)
                 keyEquivalent:@"1"];
    [readMenu addItemWithTitle:@"Zoom In"
                        action:@selector(zoomIn:)
                 keyEquivalent:@"+"];
    [readMenu addItemWithTitle:@"Zoom Out"
                        action:@selector(zoomOut:)
                 keyEquivalent:@"-"];
    readItem.submenu = readMenu;
    [mainMenu addItem:readItem];

    // View menu
    NSMenuItem *viewItem = [[NSMenuItem alloc] init];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
    NSMenuItem *sidebarItem = [viewMenu addItemWithTitle:@"Toggle Sidebar"
                                                  action:@selector(toggleSidebar:)
                                           keyEquivalent:@"s"];
    sidebarItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    [viewMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *fsItem = [viewMenu addItemWithTitle:@"Enter Full Screen"
                                             action:@selector(toggleFullScreen:)
                                      keyEquivalent:@"f"];
    fsItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    viewItem.submenu = viewMenu;
    [mainMenu addItem:viewItem];

    // Window menu
    NSMenuItem *winItem = [[NSMenuItem alloc] init];
    NSMenu *winMenu = [[NSMenu alloc] initWithTitle:@"Window"];
    [winMenu addItemWithTitle:@"Minimize"
                       action:@selector(performMiniaturize:)
                keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"Zoom"
                       action:@selector(performZoom:)
                keyEquivalent:@""];
    winItem.submenu = winMenu;
    [mainMenu addItem:winItem];

    NSApp.mainMenu = mainMenu;
    NSApp.windowsMenu = winMenu;
}

@end

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        XSCAppDelegate *delegate = [[XSCAppDelegate alloc] init];
        app.delegate = XSC_DELEGATE_CAST(NSApplicationDelegate, delegate);
        [app run];
    }
    return 0;
}
