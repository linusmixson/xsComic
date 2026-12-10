#pragma once

#import <UIKit/UIKit.h>
#import "XSCLibrary.h"
#import "XSCReaderModel.h"

NS_ASSUME_NONNULL_BEGIN

/// Native iOS / iPadOS Library & Series cover-grid controller backed by XSCLibrary.
/// Root instance displays `library.rootURL` ("Library"); tapping a Series pushes a
/// child instance scoped to that Series folder.
@interface XSCLibraryViewController : UIViewController

- (instancetype)initWithModel:(XSCReaderModel *)model
                      library:(XSCLibrary *)library
                 directoryURL:(NSURL *)directoryURL
                        title:(NSString *)title;

/// Presents the full-screen reader immediately for `url` (used for Files.app "Open In...").
- (void)presentReaderForURL:(NSURL *)url;

@end

NS_ASSUME_NONNULL_END
