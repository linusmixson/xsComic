#pragma once

#import <UIKit/UIKit.h>
#import "XSCReaderModel.h"

NS_ASSUME_NONNULL_BEGIN

/// Root iPhone & iPad reader view controller.
/// Owns the full-bleed XSCMetalCanvasIOS, auto-hiding translucent HUD,
/// Files-first UIDocumentPicker + security-scoped Recent Books list,
/// page-list & settings sheets, iPad landscape auto-spread, and hardware
/// keyboard commands.
@interface XSCReaderViewController : UIViewController

@property (nonatomic, copy, nullable) void (^onRequestClose)(void);

- (instancetype)initWithModel:(XSCReaderModel *)model;
- (void)openBookURL:(NSURL *)url;
- (void)recordRecentURL:(NSURL *)url;
+ (UIViewController *)makeSettingsControllerWithAutoLandscapeHandler:(void (^ _Nullable)(void))handler;

@end

NS_ASSUME_NONNULL_END
