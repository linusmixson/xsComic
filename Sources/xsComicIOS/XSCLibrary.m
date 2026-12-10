/*
 XSCLibrary.m — Folder-backed iOS comic library with Series grouping and
 lazy, disk-cached Page-1 cover thumbnails.
 */

#import "XSCLibrary.h"
#import "XSCArchive.h"
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString * const kXSCLibraryErrorDomain = @"XSCLibraryErrorDomain";
static NSString * const kXSCPageCountCacheKey = @"libraryPageCountsByKey";
static const CGFloat kXSCCoverMaxPixelSize = 420.0;

static NSError *XSCMakeLibraryError(NSString *msg) {
    return [NSError errorWithDomain:kXSCLibraryErrorDomain
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static NSString *XSCSanitizeName(NSString *rawName) {
    NSString *trimmed = [rawName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) return @"";
    NSString *cleaned = [trimmed stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    cleaned = [cleaned stringByReplacingOccurrencesOfString:@":" withString:@"-"];
    while ([cleaned hasPrefix:@"."]) {
        cleaned = [cleaned substringFromIndex:1];
    }
    return [cleaned stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSString *XSCDisplayTitleForURL(NSURL *url, BOOL isDirectory) {
    NSString *name = url.lastPathComponent ?: @"Untitled";
    if (isDirectory) return name;
    NSString *stem = name.stringByDeletingPathExtension;
    return stem.length > 0 ? stem : name;
}

static NSComparisonResult XSCCompareURLNames(NSURL *a, NSURL *b) {
    const char *as = a.lastPathComponent.UTF8String ?: "";
    const char *bs = b.lastPathComponent.UTF8String ?: "";
    return [XSCBook naturalCompareBytes:as length:strlen(as) withBytes:bs length:strlen(bs)];
}

static NSString *XSCSha256Hex(NSString *input) {
    NSData *d = [input dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, digest);
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    static const char kHex[] = "0123456789abcdef";
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        hex[i * 2] = kHex[digest[i] >> 4];
        hex[i * 2 + 1] = kHex[digest[i] & 0xF];
    }
    hex[CC_SHA256_DIGEST_LENGTH * 2] = '\0';
    return [NSString stringWithUTF8String:hex];
}

static NSURL *XSCUniqueDestinationURL(NSURL *destDir, NSString *filename, BOOL isDir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *cand = [destDir URLByAppendingPathComponent:filename isDirectory:isDir];
    if (![fm fileExistsAtPath:cand.path ?: @""]) return cand;

    NSString *ext = isDir ? @"" : filename.pathExtension;
    NSString *stem = (ext.length > 0) ? filename.stringByDeletingPathExtension : filename;
    for (NSUInteger i = 2; i < 10000; i++) {
        NSString *alt = (ext.length > 0)
            ? [NSString stringWithFormat:@"%@ %lu.%@", stem, (unsigned long)i, ext]
            : [NSString stringWithFormat:@"%@ %lu", stem, (unsigned long)i];
        cand = [destDir URLByAppendingPathComponent:alt isDirectory:isDir];
        if (![fm fileExistsAtPath:cand.path ?: @""]) return cand;
    }
    return [destDir URLByAppendingPathComponent:[NSUUID UUID].UUIDString isDirectory:isDir];
}

static BOOL XSCDirectoryContainsArchivesOrSubdirs(NSURL *dirURL, NSArray<NSURL *> * _Nullable * _Nullable outBooks) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSURL *> *children = [fm contentsOfDirectoryAtURL:dirURL
                                   includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                                                      options:NSDirectoryEnumerationSkipsHiddenFiles
                                                        error:nil];
    BOOL hasImage = NO;
    BOOL hasArchiveOrSubdir = NO;
    NSMutableArray<NSURL *> *books = outBooks ? [NSMutableArray array] : nil;

    for (NSURL *child in children) {
        NSNumber *isDirNum = nil;
        [child getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
        BOOL isDir = isDirNum.boolValue;
        if (isDir) {
            hasArchiveOrSubdir = YES;
            if (books) [books addObject:child];
        } else if ([XSCBook isSupportedArchiveExtension:child.pathExtension ?: @""]) {
            hasArchiveOrSubdir = YES;
            if (books) [books addObject:child];
        } else if ([XSCBook isSupportedImageExtension:child.pathExtension ?: @""]) {
            hasImage = YES;
        }
    }

    if (outBooks && books) {
        [books sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            return XSCCompareURLNames(a, b);
        }];
        *outBooks = books;
    }

    // Empty folder -> Series; folder with archives/subfolders -> Series;
    // folder with ONLY images -> single image-folder Book.
    if (!hasArchiveOrSubdir && hasImage) {
        return NO;
    }
    return YES;
}

#pragma mark - XSCLibraryItem

@interface XSCLibraryItem ()
- (instancetype)initWithKind:(XSCLibraryItemKind)kind
                       title:(NSString *)title
                         url:(NSURL *)url
                coverBookURL:(nullable NSURL *)coverBookURL
                   bookCount:(NSUInteger)bookCount __attribute__((objc_direct));
@end

@implementation XSCLibraryItem

- (instancetype)initWithKind:(XSCLibraryItemKind)kind
                       title:(NSString *)title
                         url:(NSURL *)url
                coverBookURL:(nullable NSURL *)coverBookURL
                   bookCount:(NSUInteger)bookCount {
    self = [super init];
    if (self) {
        _kind = kind;
        _title = [title copy];
        _url = url;
        _coverBookURL = coverBookURL;
        _bookCount = bookCount;
    }
    return self;
}

@end

#pragma mark - XSCLibrary

@implementation XSCLibrary {
    NSURL *_coverCacheDir;
    NSCache<NSString *, UIImage *> *_memCovers;
    NSMutableDictionary<NSString *, NSNumber *> *_pageCounts;
    NSMutableDictionary<NSString *, NSMutableArray<void (^)(UIImage * _Nullable, NSUInteger)> *> *_inFlight;
    dispatch_queue_t _coverQueue;
    dispatch_queue_t _importQueue;
}

+ (instancetype)sharedLibrary {
    static XSCLibrary *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[XSCLibrary alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSURL *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        if (!docs) {
            docs = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
        }
        _rootURL = docs;
        [fm createDirectoryAtURL:_rootURL withIntermediateDirectories:YES attributes:nil error:nil];

        NSURL *caches = [fm URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject
            ?: [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
        _coverCacheDir = [caches URLByAppendingPathComponent:@"xsComicCovers" isDirectory:YES];
        [fm createDirectoryAtURL:_coverCacheDir withIntermediateDirectories:YES attributes:nil error:nil];

        _memCovers = [[NSCache alloc] init];
        _memCovers.countLimit = 120;

        _pageCounts = [NSMutableDictionary dictionary];
        NSDictionary *savedCounts = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kXSCPageCountCacheKey];
        if ([savedCounts isKindOfClass:[NSDictionary class]]) {
            [savedCounts enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
                (void)stop;
                if ([k isKindOfClass:[NSString class]] && [v isKindOfClass:[NSNumber class]]) {
                    self->_pageCounts[(NSString *)k] = (NSNumber *)v;
                }
            }];
        }

        _inFlight = [NSMutableDictionary dictionary];
        _coverQueue = dispatch_queue_create("com.xscomic.ios.covers", DISPATCH_QUEUE_SERIAL);
        _importQueue = dispatch_queue_create("com.xscomic.ios.import", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (NSArray<XSCLibraryItem *> *)itemsInDirectoryURL:(NSURL *)dirURL {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSURL *> *entries = [fm contentsOfDirectoryAtURL:dirURL
                                  includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                                                     options:NSDirectoryEnumerationSkipsHiddenFiles
                                                       error:nil];
    if (entries.count == 0) return @[];

    NSString *rootPath = _rootURL.URLByStandardizingPath.path ?: @"";
    BOOL isRoot = [dirURL.URLByStandardizingPath.path isEqualToString:rootPath];
    NSMutableArray<XSCLibraryItem *> *series = [NSMutableArray array];
    NSMutableArray<XSCLibraryItem *> *books = [NSMutableArray array];

    for (NSURL *u in entries) {
        NSString *name = u.lastPathComponent;
        if (!name || [name isEqualToString:@"Inbox"]) continue;

        NSNumber *isDirNum = nil;
        [u getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
        BOOL isDir = isDirNum.boolValue;

        if (isDir) {
            NSArray<NSURL *> *childBooks = nil;
            if (isRoot && XSCDirectoryContainsArchivesOrSubdirs(u, &childBooks)) {
                XSCLibraryItem *item = [[XSCLibraryItem alloc] initWithKind:XSCLibraryItemKindSeries
                                                                      title:XSCDisplayTitleForURL(u, YES)
                                                                        url:u
                                                               coverBookURL:childBooks.firstObject
                                                                  bookCount:childBooks.count];
                [series addObject:item];
            } else {
                // Image folder book (or nested folder inside a series)
                XSCLibraryItem *item = [[XSCLibraryItem alloc] initWithKind:XSCLibraryItemKindBook
                                                                      title:XSCDisplayTitleForURL(u, YES)
                                                                        url:u
                                                               coverBookURL:u
                                                                  bookCount:1];
                [books addObject:item];
            }
        } else if ([XSCBook isSupportedArchiveExtension:u.pathExtension ?: @""]) {
            XSCLibraryItem *item = [[XSCLibraryItem alloc] initWithKind:XSCLibraryItemKindBook
                                                                  title:XSCDisplayTitleForURL(u, NO)
                                                                    url:u
                                                           coverBookURL:u
                                                              bookCount:1];
            [books addObject:item];
        }
    }

    NSComparator cmp = ^NSComparisonResult(XSCLibraryItem *a, XSCLibraryItem *b) {
        return XSCCompareURLNames(a.url, b.url);
    };
    [series sortUsingComparator:cmp];
    [books sortUsingComparator:cmp];

    NSMutableArray<XSCLibraryItem *> *all = [NSMutableArray arrayWithCapacity:series.count + books.count];
    [all addObjectsFromArray:series];
    [all addObjectsFromArray:books];
    return all;
}

- (NSArray<XSCLibraryItem *> *)allSeries {
    NSArray<XSCLibraryItem *> *rootItems = [self itemsInDirectoryURL:_rootURL];
    NSMutableArray<XSCLibraryItem *> *series = [NSMutableArray array];
    for (XSCLibraryItem *item in rootItems) {
        if (item.kind == XSCLibraryItemKindSeries) {
            [series addObject:item];
        }
    }
    return series;
}

- (nullable NSURL *)createSeriesNamed:(NSString *)rawName
                                error:(NSError * _Nullable * _Nullable)error {
    NSString *name = XSCSanitizeName(rawName);
    if (name.length == 0) {
        if (error) *error = XSCMakeLibraryError(@"Please enter a valid series name.");
        return nil;
    }
    NSURL *dirURL = [_rootURL URLByAppendingPathComponent:name isDirectory:YES];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:dirURL.path ?: @""]) {
        if (error) *error = XSCMakeLibraryError(@"A series or book with that name already exists.");
        return nil;
    }
    if (![fm createDirectoryAtURL:dirURL withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }
    return dirURL;
}

- (void)importURLs:(NSArray<NSURL *> *)urls
  intoDirectoryURL:(NSURL *)destDir
        completion:(void (^)(NSUInteger importedCount, NSError * _Nullable error))completion {
    if (urls.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(0, nil);
        });
        return;
    }

    NSArray<NSURL *> *urlsCopy = [urls copy];
    dispatch_async(_importQueue, ^{
        @autoreleasepool {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSFileCoordinator *coord = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
            NSUInteger count = 0;
            NSError *lastErr = nil;

            for (NSURL *src in urlsCopy) {
                BOOL scoped = [src startAccessingSecurityScopedResource];
                __block NSError *copyErr = nil;
                __block BOOL copied = NO;
                NSError *coordErr = nil;

                [coord coordinateReadingItemAtURL:src
                                          options:0
                                            error:&coordErr
                                       byAccessor:^(NSURL *newURL) {
                    NSNumber *isDirNum = nil;
                    [newURL getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
                    BOOL isDir = isDirNum.boolValue;
                    if (!isDir && ![XSCBook isSupportedArchiveExtension:newURL.pathExtension ?: @""]) {
                        copyErr = XSCMakeLibraryError(@"Unsupported file format.");
                        return;
                    }
                    NSString *fileName = newURL.lastPathComponent ?: @"Comic";
                    NSURL *dst = XSCUniqueDestinationURL(destDir, fileName, isDir);
                    copied = [fm copyItemAtURL:newURL toURL:dst error:&copyErr];
                }];

                if (scoped) [src stopAccessingSecurityScopedResource];

                if (copied) {
                    count++;
                } else {
                    lastErr = copyErr ?: coordErr;
                }
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(count, (count > 0) ? nil : lastErr);
            });
        }
    });
}

- (void)migrateCachedMetadataFromKey:(NSString *)oldKey toKey:(NSString *)newKey __attribute__((objc_direct)) {
    if (oldKey.length == 0 || newKey.length == 0 || [oldKey isEqualToString:newKey]) return;
    UIImage *img = [_memCovers objectForKey:oldKey];
    if (img) {
        [_memCovers setObject:img forKey:newKey];
        [_memCovers removeObjectForKey:oldKey];
    }
    NSNumber *cnt = _pageCounts[oldKey];
    if (cnt) {
        _pageCounts[newKey] = cnt;
        [_pageCounts removeObjectForKey:oldKey];
        [[NSUserDefaults standardUserDefaults] setObject:[_pageCounts copy] forKey:kXSCPageCountCacheKey];
    }
    NSURL *oldThumb = [_coverCacheDir URLByAppendingPathComponent:[XSCSha256Hex(oldKey) stringByAppendingString:@".jpg"]];
    NSURL *newThumb = [_coverCacheDir URLByAppendingPathComponent:[XSCSha256Hex(newKey) stringByAppendingString:@".jpg"]];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:oldThumb.path ?: @""] && ![fm fileExistsAtPath:newThumb.path ?: @""]) {
        [fm moveItemAtURL:oldThumb toURL:newThumb error:nil];
    }
}

- (nullable NSURL *)moveBookAtURL:(NSURL *)srcURL
                   toDirectoryURL:(NSURL *)destDir
                            model:(XSCReaderModel *)model
                            error:(NSError * _Nullable * _Nullable)error {
    NSString *srcParent = srcURL.URLByDeletingLastPathComponent.URLByStandardizingPath.path;
    NSString *dstParent = destDir.URLByStandardizingPath.path;
    if (srcParent && dstParent && [srcParent isEqualToString:dstParent]) {
        return srcURL;
    }

    NSNumber *isDirNum = nil;
    [srcURL getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
    BOOL isDir = isDirNum.boolValue;
    NSString *name = srcURL.lastPathComponent ?: @"Comic";
    NSURL *dstURL = XSCUniqueDestinationURL(destDir, name, isDir);

    NSString *oldKey = [XSCReaderModel persistenceKeyForURL:srcURL];
    if (![[NSFileManager defaultManager] moveItemAtURL:srcURL toURL:dstURL error:error]) {
        return nil;
    }

    NSString *newKey = [XSCReaderModel persistenceKeyForURL:dstURL];
    if (oldKey) {
        [model migrateSavedStateFromKey:oldKey toURL:dstURL];
        if (newKey) {
            [self migrateCachedMetadataFromKey:oldKey toKey:newKey];
        }
    }
    return dstURL;
}

- (nullable NSURL *)renameItemAtURL:(NSURL *)srcURL
                             toName:(NSString *)rawName
                              model:(XSCReaderModel *)model
                              error:(NSError * _Nullable * _Nullable)error {
    NSString *clean = XSCSanitizeName(rawName);
    if (clean.length == 0) {
        if (error) *error = XSCMakeLibraryError(@"Please enter a valid name.");
        return nil;
    }

    NSNumber *isDirNum = nil;
    [srcURL getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
    BOOL isDir = isDirNum.boolValue;

    NSString *ext = isDir ? @"" : srcURL.pathExtension;
    NSString *finalName = (ext.length > 0 && ![clean.pathExtension.lowercaseString isEqualToString:ext.lowercaseString])
        ? [clean stringByAppendingPathExtension:ext]
        : clean;

    NSURL *parent = srcURL.URLByDeletingLastPathComponent;
    NSURL *dstURL = [parent URLByAppendingPathComponent:finalName isDirectory:isDir];
    NSString *srcStdPath = srcURL.URLByStandardizingPath.path ?: @"";
    if ([dstURL.URLByStandardizingPath.path isEqualToString:srcStdPath]) {
        return srcURL;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:dstURL.path ?: @""]) {
        if (error) *error = XSCMakeLibraryError(@"An item with that name already exists.");
        return nil;
    }

    // Collect children before moving if renaming a Series folder so saved progress migrates cleanly.
    NSArray<NSURL *> *oldChildren = nil;
    if (isDir) {
        oldChildren = [fm contentsOfDirectoryAtURL:srcURL
                        includingPropertiesForKeys:nil
                                           options:NSDirectoryEnumerationSkipsHiddenFiles
                                             error:nil];
    }

    NSString *oldKey = [XSCReaderModel persistenceKeyForURL:srcURL];
    if (![fm moveItemAtURL:srcURL toURL:dstURL error:error]) {
        return nil;
    }

    if (isDir && oldChildren.count > 0) {
        for (NSURL *oldChild in oldChildren) {
            NSString *childName = oldChild.lastPathComponent;
            if (!childName) continue;
            NSURL *newChild = [dstURL URLByAppendingPathComponent:childName];
            NSString *oldChildKey = [XSCReaderModel persistenceKeyForURL:oldChild];
            NSString *newChildKey = [XSCReaderModel persistenceKeyForURL:newChild];
            if (oldChildKey) {
                [model migrateSavedStateFromKey:oldChildKey toURL:newChild];
                if (newChildKey) {
                    [self migrateCachedMetadataFromKey:oldChildKey toKey:newChildKey];
                }
            }
        }
    } else if (oldKey) {
        NSString *newKey = [XSCReaderModel persistenceKeyForURL:dstURL];
        [model migrateSavedStateFromKey:oldKey toURL:dstURL];
        if (newKey) {
            [self migrateCachedMetadataFromKey:oldKey toKey:newKey];
        }
    }
    return dstURL;
}

- (BOOL)deleteItemAtURL:(NSURL *)url error:(NSError * _Nullable * _Nullable)error {
    NSString *key = [XSCReaderModel persistenceKeyForURL:url];
    BOOL ok = [[NSFileManager defaultManager] removeItemAtURL:url error:error];
    if (ok && key) {
        [_memCovers removeObjectForKey:key];
        [_pageCounts removeObjectForKey:key];
        [[NSUserDefaults standardUserDefaults] setObject:[_pageCounts copy] forKey:kXSCPageCountCacheKey];
        NSURL *thumb = [_coverCacheDir URLByAppendingPathComponent:[XSCSha256Hex(key) stringByAppendingString:@".jpg"]];
        [[NSFileManager defaultManager] removeItemAtURL:thumb error:nil];
    }
    return ok;
}

#pragma mark - Lazy Cover Thumbnails & Page Counts

- (nullable UIImage *)cachedCoverForBookURL:(NSURL *)bookURL {
    NSString *key = [XSCReaderModel persistenceKeyForURL:bookURL];
    if (!key) return nil;
    return [_memCovers objectForKey:key];
}

- (NSUInteger)cachedPageCountForBookURL:(NSURL *)bookURL {
    NSString *key = [XSCReaderModel persistenceKeyForURL:bookURL];
    if (!key) return 0;
    return _pageCounts[key].unsignedIntegerValue;
}

- (void)loadCoverForBookURL:(NSURL *)bookURL
                 completion:(void (^)(UIImage * _Nullable image, NSUInteger pageCount))completion {
    NSString *key = [XSCReaderModel persistenceKeyForURL:bookURL];
    if (!key) {
        if (completion) completion(nil, 0);
        return;
    }

    UIImage *memHit = [_memCovers objectForKey:key];
    NSUInteger cachedCount = _pageCounts[key].unsignedIntegerValue;
    if (memHit && cachedCount > 0) {
        if (completion) completion(memHit, cachedCount);
        return;
    }

    NSMutableArray *waiters = _inFlight[key];
    if (waiters) {
        if (completion) [waiters addObject:[completion copy]];
        return;
    }
    waiters = [NSMutableArray array];
    if (completion) [waiters addObject:[completion copy]];
    _inFlight[key] = waiters;

    NSURL *thumbURL = [_coverCacheDir URLByAppendingPathComponent:[XSCSha256Hex(key) stringByAppendingString:@".jpg"]];
    __weak typeof(self) weakSelf = self;
    dispatch_async(_coverQueue, ^{
        @autoreleasepool {
            UIImage *img = nil;
            NSUInteger pageCount = cachedCount;

            // 1. Check disk thumbnail cache first
            NSData *diskData = [NSData dataWithContentsOfURL:thumbURL];
            if (diskData.length > 0 && pageCount > 0) {
                img = [UIImage imageWithData:diskData];
            }

            // 2. Otherwise open the book, grab Page 0 thumbnail via ImageIO
            if (!img || pageCount == 0) {
                XSCBook *book = [XSCBook openURL:bookURL cancelFlag:NULL error:nil];
                if (book && book.pageCount > 0) {
                    pageCount = book.pageCount;
                    if (!img) {
                        NSData *raw = [book copyPageDataAtIndex:0 error:nil];
                        if (raw.length > 0) {
                            CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)raw, NULL);
                            if (src) {
                                NSDictionary *opts = @{
                                    (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                                    (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
                                    (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(kXSCCoverMaxPixelSize),
                                };
                                CGImageRef thumbCG = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
                                CFRelease(src);
                                if (thumbCG) {
                                    img = [UIImage imageWithCGImage:thumbCG];
                                    CGImageRelease(thumbCG);
                                    NSData *jpeg = UIImageJPEGRepresentation(img, 0.82);
                                    if (jpeg.length > 0) {
                                        [jpeg writeToURL:thumbURL atomically:YES];
                                    }
                                }
                            }
                        }
                    }
                }
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf) return;
                if (img) {
                    [strongSelf->_memCovers setObject:img forKey:key];
                }
                if (pageCount > 0 && strongSelf->_pageCounts[key].unsignedIntegerValue != pageCount) {
                    strongSelf->_pageCounts[key] = @(pageCount);
                    [[NSUserDefaults standardUserDefaults] setObject:[strongSelf->_pageCounts copy]
                                                              forKey:kXSCPageCountCacheKey];
                }
                NSArray<void (^)(UIImage * _Nullable, NSUInteger)> *cbs = strongSelf->_inFlight[key];
                [strongSelf->_inFlight removeObjectForKey:key];
                for (void (^cb)(UIImage * _Nullable, NSUInteger) in cbs) {
                    cb(img, pageCount);
                }
            });
        }
    });
}

@end
