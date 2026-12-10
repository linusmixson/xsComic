#pragma once

#import <UIKit/UIKit.h>
#import "XSCReaderModel.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, XSCLibraryItemKind) {
    XSCLibraryItemKindSeries = 0,
    XSCLibraryItemKindBook = 1,
};

__attribute__((objc_direct_members))
@interface XSCLibraryItem : NSObject

@property (nonatomic, readonly) XSCLibraryItemKind kind;
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly) NSURL *url;
@property (nonatomic, readonly, nullable) NSURL *coverBookURL;
@property (nonatomic, readonly) NSUInteger bookCount; // for series

@end

/// Folder-backed comic library rooted in the app's Documents directory (visible
/// in Files.app under "On My iPhone -> xsComic"). Top-level subfolders containing
/// archives (or empty folders) are treated as Series; subfolders containing images
/// directly are treated as single image-folder books.
__attribute__((objc_direct_members))
@interface XSCLibrary : NSObject

@property (nonatomic, readonly) NSURL *rootURL;

+ (instancetype)sharedLibrary;

/// Scans `dirURL` (defaults to `rootURL`) and returns Series (sorted naturally)
/// followed by standalone Books (sorted naturally).
- (NSArray<XSCLibraryItem *> *)itemsInDirectoryURL:(NSURL *)dirURL;

/// Lists all top-level Series items in `rootURL` (for "Move to Series...").
- (NSArray<XSCLibraryItem *> *)allSeries;

/// Creates a new Series subfolder under `rootURL`.
- (nullable NSURL *)createSeriesNamed:(NSString *)rawName
                                error:(NSError * _Nullable * _Nullable)error;

/// Copies files or folders from Files.app into `destDir` on a background queue.
/// Completion is invoked on the main queue.
- (void)importURLs:(NSArray<NSURL *> *)urls
  intoDirectoryURL:(NSURL *)destDir
        completion:(void (^)(NSUInteger importedCount, NSError * _Nullable error))completion;

/// Moves a book into `destDir` (either a Series folder or `rootURL`) and migrates
/// its saved page and reading-direction state in `model`.
- (nullable NSURL *)moveBookAtURL:(NSURL *)srcURL
                   toDirectoryURL:(NSURL *)destDir
                            model:(XSCReaderModel *)model
                            error:(NSError * _Nullable * _Nullable)error;

/// Renames a book (preserving its file extension) or Series folder, migrating
/// saved reading state in `model` for the item (or all books inside a Series).
- (nullable NSURL *)renameItemAtURL:(NSURL *)srcURL
                             toName:(NSString *)rawName
                              model:(XSCReaderModel *)model
                              error:(NSError * _Nullable * _Nullable)error;

/// Deletes a book or Series folder from the library.
- (BOOL)deleteItemAtURL:(NSURL *)url error:(NSError * _Nullable * _Nullable)error;

/// Returns a cached cover thumbnail immediately if resident in RAM, or nil.
- (nullable UIImage *)cachedCoverForBookURL:(NSURL *)bookURL;

/// Returns the cached total page count for `bookURL`, or 0 if not yet indexed.
- (NSUInteger)cachedPageCountForBookURL:(NSURL *)bookURL;

/// Loads or generates a Page-1 cover thumbnail and page count off-main.
/// Completion is always invoked on the main queue.
- (void)loadCoverForBookURL:(NSURL *)bookURL
                 completion:(void (^)(UIImage * _Nullable image, NSUInteger pageCount))completion;

@end

NS_ASSUME_NONNULL_END
