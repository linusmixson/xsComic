/*
 main_ios.m — Pure UIKit UIApplicationDelegate & UIWindowSceneDelegate entry point.

 Hosts XSCLibraryViewController inside a native UINavigationController at the root
 and opens any launch URL directly into XSCReaderViewController.
 */

#import <UIKit/UIKit.h>
#import "XSCLibrary.h"
#import "XSCLibraryViewController.h"
#import "XSCReaderModel.h"

@interface XSCSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong, nullable) UIWindow *window;
@end

@implementation XSCSceneDelegate {
    XSCReaderModel *_model;
    UINavigationController *_navController;
    XSCLibraryViewController *_libraryVC;
}

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)connectionOptions {
    (void)session;
    if (![scene isKindOfClass:[UIWindowScene class]]) return;

    _model = [[XSCReaderModel alloc] init];
    XSCLibrary *library = [XSCLibrary sharedLibrary];
    _libraryVC = [[XSCLibraryViewController alloc] initWithModel:_model
                                                         library:library
                                                    directoryURL:library.rootURL
                                                           title:@"Library"];
    _navController = [[UINavigationController alloc] initWithRootViewController:_libraryVC];
    _navController.navigationBar.prefersLargeTitles = YES;

    UIWindowScene *winScene = (UIWindowScene *)scene;
    UIWindow *win = [[UIWindow alloc] initWithWindowScene:winScene];
    win.rootViewController = _navController;
    self.window = win;
    [win makeKeyAndVisible];

    NSURL *launchURL = connectionOptions.URLContexts.anyObject.URL;
    if (!launchURL) {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        for (NSUInteger i = 1; i < args.count; i++) {
            NSString *arg = args[i];
            if (![arg hasPrefix:@"-"] && [NSFileManager.defaultManager fileExistsAtPath:arg]) {
                launchURL = [NSURL fileURLWithPath:arg];
                break;
            }
        }
    }
    if (launchURL) {
        [_libraryVC presentReaderForURL:launchURL];
    }
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    (void)scene;
    NSURL *url = URLContexts.anyObject.URL;
    if (url && _libraryVC) {
        UIViewController *top = _navController.topViewController;
        if ([top isKindOfClass:[XSCLibraryViewController class]]) {
            [(XSCLibraryViewController *)top presentReaderForURL:url];
        } else {
            [_libraryVC presentReaderForURL:url];
        }
    }
}

- (void)sceneWillResignActive:(UIScene *)scene {
    (void)scene;
    [_model flushSavedState];
}

- (void)sceneDidEnterBackground:(UIScene *)scene {
    (void)scene;
    [_model flushSavedState];
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    (void)scene;
    [_model flushSavedState];
}

@end

@interface XSCAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation XSCAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        @"swapRTLPageTurnKeys": @NO,
        @"continueAcrossVolumes": @YES,
        @"autoDoublePageLandscape": @YES,
    }];
    return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application
    configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                                   options:(UISceneConnectionOptions *)options {
    (void)application;
    (void)options;
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default"
                                                              sessionRole:connectingSceneSession.role];
    cfg.delegateClass = [XSCSceneDelegate class];
    return cfg;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([XSCAppDelegate class]));
    }
}
