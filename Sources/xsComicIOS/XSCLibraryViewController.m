/*
 XSCLibraryViewController.m — Native iPhone & iPad comic library grid with
 Series folders, lazy Page-1 covers, progress bars, and Files.app import.
 */

#import "XSCLibraryViewController.h"
#import "XSCReaderViewController.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#pragma mark - Cover Grid Cell

@interface XSCLibraryCell : UICollectionViewCell
@property (nonatomic, copy, nullable) NSString *representedKey;
- (void)configureWithItem:(XSCLibraryItem *)item
                    cover:(nullable UIImage *)cover
                 subtitle:(nullable NSString *)subtitle
                 progress:(CGFloat)progress;
- (void)applyLoadedCover:(nullable UIImage *)cover forKey:(NSString *)key;
- (void)applySubtitle:(nullable NSString *)subtitle progress:(CGFloat)progress forKey:(NSString *)key;
@end

@implementation XSCLibraryCell {
    UIView *_stackBack2;
    UIView *_stackBack1;
    UIView *_coverFrame;
    UIImageView *_coverView;
    UIImageView *_placeholderIcon;
    UIView *_progressTrack;
    UIView *_progressFill;
    NSLayoutConstraint *_progressWidthConstraint;
    UILabel *_badgeLabel;
    UILabel *_titleLabel;
    UILabel *_subtitleLabel;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        UIView *cv = self.contentView;

        _stackBack2 = [[UIView alloc] init];
        _stackBack2.translatesAutoresizingMaskIntoConstraints = NO;
        _stackBack2.backgroundColor = UIColor.tertiarySystemFillColor;
        _stackBack2.layer.cornerRadius = 8.0;
        _stackBack2.hidden = YES;
        [cv addSubview:_stackBack2];

        _stackBack1 = [[UIView alloc] init];
        _stackBack1.translatesAutoresizingMaskIntoConstraints = NO;
        _stackBack1.backgroundColor = UIColor.secondarySystemFillColor;
        _stackBack1.layer.cornerRadius = 9.0;
        _stackBack1.hidden = YES;
        [cv addSubview:_stackBack1];

        _coverFrame = [[UIView alloc] init];
        _coverFrame.translatesAutoresizingMaskIntoConstraints = NO;
        _coverFrame.backgroundColor = UIColor.secondarySystemBackgroundColor;
        _coverFrame.layer.cornerRadius = 10.0;
        _coverFrame.layer.cornerCurve = kCACornerCurveContinuous;
        _coverFrame.layer.borderWidth = 0.5;
        _coverFrame.layer.borderColor = UIColor.separatorColor.CGColor;
        _coverFrame.clipsToBounds = YES;
        [cv addSubview:_coverFrame];

        _coverView = [[UIImageView alloc] init];
        _coverView.translatesAutoresizingMaskIntoConstraints = NO;
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES;
        [_coverFrame addSubview:_coverView];

        _placeholderIcon = [[UIImageView alloc] init];
        _placeholderIcon.translatesAutoresizingMaskIntoConstraints = NO;
        _placeholderIcon.tintColor = UIColor.tertiaryLabelColor;
        _placeholderIcon.contentMode = UIViewContentModeScaleAspectFit;
        [_coverFrame addSubview:_placeholderIcon];

        _progressTrack = [[UIView alloc] init];
        _progressTrack.translatesAutoresizingMaskIntoConstraints = NO;
        _progressTrack.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
        _progressTrack.hidden = YES;
        [_coverFrame addSubview:_progressTrack];

        _progressFill = [[UIView alloc] init];
        _progressFill.translatesAutoresizingMaskIntoConstraints = NO;
        _progressFill.backgroundColor = UIColor.systemBlueColor;
        [_progressTrack addSubview:_progressFill];

        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
        _badgeLabel.textColor = UIColor.whiteColor;
        _badgeLabel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.68];
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.layer.cornerRadius = 6.0;
        _badgeLabel.clipsToBounds = YES;
        _badgeLabel.hidden = YES;
        [_coverFrame addSubview:_badgeLabel];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [cv addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightRegular];
        _subtitleLabel.textColor = UIColor.secondaryLabelColor;
        _subtitleLabel.numberOfLines = 1;
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [cv addSubview:_subtitleLabel];

        _progressWidthConstraint = [_progressFill.widthAnchor constraintEqualToAnchor:_progressTrack.widthAnchor multiplier:0.001];

        [NSLayoutConstraint activateConstraints:@[
            [_coverFrame.topAnchor constraintEqualToAnchor:cv.topAnchor constant:8.0],
            [_coverFrame.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor],
            [_coverFrame.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor],
            [_coverFrame.heightAnchor constraintEqualToAnchor:_coverFrame.widthAnchor multiplier:1.42],

            [_stackBack1.topAnchor constraintEqualToAnchor:_coverFrame.topAnchor constant:-4.0],
            [_stackBack1.leadingAnchor constraintEqualToAnchor:_coverFrame.leadingAnchor constant:7.0],
            [_stackBack1.trailingAnchor constraintEqualToAnchor:_coverFrame.trailingAnchor constant:-7.0],
            [_stackBack1.bottomAnchor constraintEqualToAnchor:_coverFrame.bottomAnchor constant:-10.0],

            [_stackBack2.topAnchor constraintEqualToAnchor:_coverFrame.topAnchor constant:-8.0],
            [_stackBack2.leadingAnchor constraintEqualToAnchor:_coverFrame.leadingAnchor constant:14.0],
            [_stackBack2.trailingAnchor constraintEqualToAnchor:_coverFrame.trailingAnchor constant:-14.0],
            [_stackBack2.bottomAnchor constraintEqualToAnchor:_coverFrame.bottomAnchor constant:-16.0],

            [_coverView.topAnchor constraintEqualToAnchor:_coverFrame.topAnchor],
            [_coverView.leadingAnchor constraintEqualToAnchor:_coverFrame.leadingAnchor],
            [_coverView.trailingAnchor constraintEqualToAnchor:_coverFrame.trailingAnchor],
            [_coverView.bottomAnchor constraintEqualToAnchor:_coverFrame.bottomAnchor],

            [_placeholderIcon.centerXAnchor constraintEqualToAnchor:_coverFrame.centerXAnchor],
            [_placeholderIcon.centerYAnchor constraintEqualToAnchor:_coverFrame.centerYAnchor],
            [_placeholderIcon.widthAnchor constraintEqualToConstant:40.0],
            [_placeholderIcon.heightAnchor constraintEqualToConstant:40.0],

            [_progressTrack.leadingAnchor constraintEqualToAnchor:_coverFrame.leadingAnchor],
            [_progressTrack.trailingAnchor constraintEqualToAnchor:_coverFrame.trailingAnchor],
            [_progressTrack.bottomAnchor constraintEqualToAnchor:_coverFrame.bottomAnchor],
            [_progressTrack.heightAnchor constraintEqualToConstant:4.0],

            [_progressFill.leadingAnchor constraintEqualToAnchor:_progressTrack.leadingAnchor],
            [_progressFill.topAnchor constraintEqualToAnchor:_progressTrack.topAnchor],
            [_progressFill.bottomAnchor constraintEqualToAnchor:_progressTrack.bottomAnchor],
            _progressWidthConstraint,

            [_badgeLabel.trailingAnchor constraintEqualToAnchor:_coverFrame.trailingAnchor constant:-7.0],
            [_badgeLabel.bottomAnchor constraintEqualToAnchor:_coverFrame.bottomAnchor constant:-7.0],
            [_badgeLabel.heightAnchor constraintEqualToConstant:20.0],
            [_badgeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:36.0],

            [_titleLabel.topAnchor constraintEqualToAnchor:_coverFrame.bottomAnchor constant:7.0],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor constant:1.0],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor constant:-1.0],

            [_subtitleLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2.0],
            [_subtitleLabel.leadingAnchor constraintEqualToAnchor:cv.leadingAnchor constant:1.0],
            [_subtitleLabel.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor constant:-1.0],
        ]];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _representedKey = nil;
    _coverView.image = nil;
    _placeholderIcon.hidden = NO;
    _stackBack1.hidden = YES;
    _stackBack2.hidden = YES;
    _badgeLabel.hidden = YES;
    _progressTrack.hidden = YES;
}

- (void)setProgressFraction:(CGFloat)progress __attribute__((objc_direct)) {
    if (progress > 0.0) {
        CGFloat clamped = fmin(1.0, fmax(0.02, progress));
        _progressWidthConstraint.active = NO;
        _progressWidthConstraint = [_progressFill.widthAnchor constraintEqualToAnchor:_progressTrack.widthAnchor multiplier:clamped];
        _progressWidthConstraint.active = YES;
        _progressTrack.hidden = NO;
    } else {
        _progressTrack.hidden = YES;
    }
}

- (void)configureWithItem:(XSCLibraryItem *)item
                    cover:(nullable UIImage *)cover
                 subtitle:(nullable NSString *)subtitle
                 progress:(CGFloat)progress {
    BOOL isSeries = (item.kind == XSCLibraryItemKindSeries);
    _titleLabel.text = item.title;
    _subtitleLabel.text = subtitle ?: @"";
    _stackBack1.hidden = !isSeries;
    _stackBack2.hidden = !isSeries;

    if (isSeries) {
        NSString *badge = (item.bookCount == 1)
            ? @" 1 vol "
            : [NSString stringWithFormat:@" %lu vols ", (unsigned long)item.bookCount];
        _badgeLabel.text = badge;
        _badgeLabel.hidden = NO;
        _placeholderIcon.image = [UIImage systemImageNamed:@"books.vertical"];
    } else {
        _badgeLabel.hidden = YES;
        _placeholderIcon.image = [UIImage systemImageNamed:@"book.closed"];
    }

    _coverView.image = cover;
    _placeholderIcon.hidden = (cover != nil);
    [self setProgressFraction:isSeries ? 0.0 : progress];
}

- (void)applyLoadedCover:(nullable UIImage *)cover forKey:(NSString *)key {
    if (![_representedKey isEqualToString:key]) return;
    _coverView.image = cover;
    _placeholderIcon.hidden = (cover != nil);
}

- (void)applySubtitle:(nullable NSString *)subtitle progress:(CGFloat)progress forKey:(NSString *)key {
    if (![_representedKey isEqualToString:key]) return;
    if (subtitle) _subtitleLabel.text = subtitle;
    [self setProgressFraction:progress];
}

@end

#pragma mark - XSCLibraryViewController

typedef NS_ENUM(NSInteger, XSCPickerPurpose) {
    XSCPickerPurposeImportIntoCurrent = 0,
    XSCPickerPurposeImportIntoSeries = 1,
    XSCPickerPurposeOpenInPlace = 2,
};

@interface XSCLibraryViewController () <
    UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout,
    UIDocumentPickerDelegate
>
@end

@implementation XSCLibraryViewController {
    XSCReaderModel *_model;
    XSCLibrary *_library;
    NSURL *_directoryURL;
    BOOL _isRoot;

    UICollectionView *_collectionView;
    UIRefreshControl *_refreshControl;
    UIView *_emptyView;
    UIActivityIndicatorView *_importSpinner;
    UIBarButtonItem *_addBarButton;
    UIBarButtonItem *_spinnerBarButton;

    NSArray<XSCLibraryItem *> *_items;
    XSCPickerPurpose _pickerPurpose;
    NSURL *_pickerDestDir;
}

- (instancetype)initWithModel:(XSCReaderModel *)model
                      library:(XSCLibrary *)library
                 directoryURL:(NSURL *)directoryURL
                        title:(NSString *)title {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _model = model;
        _library = library;
        _directoryURL = directoryURL;
        NSString *rootPath = library.rootURL.URLByStandardizingPath.path ?: @"";
        _isRoot = [directoryURL.URLByStandardizingPath.path isEqualToString:rootPath];
        self.title = title;
        _items = @[];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.largeTitleDisplayMode = _isRoot
        ? UINavigationItemLargeTitleDisplayModeAlways
        : UINavigationItemLargeTitleDisplayModeNever;

    [self buildNavigationItems];
    [self buildCollectionView];
    [self buildEmptyState];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleForegroundNotification:)
                                                 name:UIApplicationWillEnterForegroundNotification
                                               object:nil];
    [self reloadItems];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadItems];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [_collectionView.collectionViewLayout invalidateLayout];
}

- (void)handleForegroundNotification:(NSNotification *)note {
    (void)note;
    [self reloadItems];
}

#pragma mark - Navigation & UI Construction

- (void)buildNavigationItems __attribute__((objc_direct)) {
    __weak typeof(self) weakSelf = self;

    _importSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinnerBarButton = [[UIBarButtonItem alloc] initWithCustomView:_importSpinner];

    if (_isRoot) {
        UIAction *importAct = [UIAction actionWithTitle:@"Import Comics\u2026"
                                                  image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                                             identifier:nil
                                                handler:^(__kindof UIAction *a) {
            (void)a;
            typeof(self) strongSelf = weakSelf;
            if (strongSelf) {
                [strongSelf presentImportPickerIntoDirectory:strongSelf->_directoryURL];
            }
        }];
        UIAction *newSeriesAct = [UIAction actionWithTitle:@"New Series\u2026"
                                                     image:[UIImage systemImageNamed:@"folder.badge.plus"]
                                                identifier:nil
                                                   handler:^(__kindof UIAction *a) {
            (void)a;
            [weakSelf promptCreateSeriesWithCompletion:nil];
        }];
        UIAction *openFilesAct = [UIAction actionWithTitle:@"Open from Files\u2026"
                                                     image:[UIImage systemImageNamed:@"doc"]
                                                identifier:nil
                                                   handler:^(__kindof UIAction *a) {
            (void)a;
            [weakSelf presentOpenInPlacePicker];
        }];
        UIMenu *addMenu = [UIMenu menuWithChildren:@[importAct, newSeriesAct, openFilesAct]];
        _addBarButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"] menu:addMenu];
        _addBarButton.accessibilityLabel = @"Add";

        UIBarButtonItem *settingsBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
                                                                        style:UIBarButtonItemStylePlain
                                                                       target:self
                                                                       action:@selector(presentSettings)];
        settingsBtn.accessibilityLabel = @"Settings";
        self.navigationItem.rightBarButtonItems = @[settingsBtn, _addBarButton];
    } else {
        _addBarButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                      target:self
                                                                      action:@selector(importIntoCurrentTapped)];
        _addBarButton.accessibilityLabel = @"Import into Series";

        UIAction *renameAct = [UIAction actionWithTitle:@"Rename Series"
                                                  image:[UIImage systemImageNamed:@"pencil"]
                                             identifier:nil
                                                handler:^(__kindof UIAction *a) {
            (void)a;
            [weakSelf promptRenameCurrentSeries];
        }];
        UIAction *deleteAct = [UIAction actionWithTitle:@"Delete Series"
                                                  image:[UIImage systemImageNamed:@"trash"]
                                             identifier:nil
                                                handler:^(__kindof UIAction *a) {
            (void)a;
            [weakSelf confirmDeleteCurrentSeries];
        }];
        deleteAct.attributes = UIMenuElementAttributesDestructive;
        UIMenu *moreMenu = [UIMenu menuWithChildren:@[renameAct, deleteAct]];
        UIBarButtonItem *moreBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
                                                                     menu:moreMenu];
        self.navigationItem.rightBarButtonItems = @[moreBtn, _addBarButton];
    }
}

- (void)buildCollectionView __attribute__((objc_direct)) {
    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.minimumInteritemSpacing = 14.0;
    layout.minimumLineSpacing = 20.0;
    layout.sectionInset = UIEdgeInsetsMake(12.0, 16.0, 24.0, 16.0);

    _collectionView = [[UICollectionView alloc] initWithFrame:self.view.bounds collectionViewLayout:layout];
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    _collectionView.backgroundColor = UIColor.systemBackgroundColor;
    _collectionView.alwaysBounceVertical = YES;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    [_collectionView registerClass:[XSCLibraryCell class] forCellWithReuseIdentifier:@"item"];

    _refreshControl = [[UIRefreshControl alloc] init];
    [_refreshControl addTarget:self action:@selector(handlePullToRefresh) forControlEvents:UIControlEventValueChanged];
    _collectionView.refreshControl = _refreshControl;

    [self.view addSubview:_collectionView];
    [NSLayoutConstraint activateConstraints:@[
        [_collectionView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (void)buildEmptyState __attribute__((objc_direct)) {
    _emptyView = [[UIView alloc] init];
    _emptyView.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyView.hidden = YES;
    [self.view addSubview:_emptyView];

    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:48.0 weight:UIImageSymbolWeightLight];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"books.vertical" withConfiguration:symCfg]];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.tintColor = UIColor.tertiaryLabelColor;

    UILabel *headline = [[UILabel alloc] init];
    headline.translatesAutoresizingMaskIntoConstraints = NO;
    headline.text = _isRoot ? @"Your Library is Empty" : @"Empty Series";
    headline.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle3];
    headline.textColor = UIColor.labelColor;
    headline.textAlignment = NSTextAlignmentCenter;

    UILabel *sub = [[UILabel alloc] init];
    sub.translatesAutoresizingMaskIntoConstraints = NO;
    sub.text = _isRoot
        ? @"Import CBZ, CBR, CB7, CBT, or folders — or copy them into the xsComic folder in Files."
        : @"Import volumes into this series or move existing books here from your library.";
    sub.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    sub.textColor = UIColor.secondaryLabelColor;
    sub.textAlignment = NSTextAlignmentCenter;
    sub.numberOfLines = 0;

    UIButtonConfiguration *importCfg = [UIButtonConfiguration filledButtonConfiguration];
    importCfg.title = @"Import Comics\u2026";
    importCfg.image = [UIImage systemImageNamed:@"square.and.arrow.down"];
    importCfg.imagePadding = 8.0;
    importCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    importCfg.contentInsets = NSDirectionalEdgeInsetsMake(12.0, 22.0, 12.0, 22.0);
    UIButton *importBtn = [UIButton buttonWithConfiguration:importCfg primaryAction:nil];
    importBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [importBtn addTarget:self action:@selector(importIntoCurrentTapped) forControlEvents:UIControlEventTouchUpInside];

    NSMutableArray<UIView *> *arranged = [NSMutableArray arrayWithArray:@[icon, headline, sub, importBtn]];
    if (_isRoot) {
        UIButtonConfiguration *openCfg = [UIButtonConfiguration plainButtonConfiguration];
        openCfg.title = @"Open from Files\u2026";
        UIButton *openBtn = [UIButton buttonWithConfiguration:openCfg primaryAction:nil];
        openBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [openBtn addTarget:self action:@selector(presentOpenInPlacePicker) forControlEvents:UIControlEventTouchUpInside];
        [arranged addObject:openBtn];
    }

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:arranged];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12.0;
    [stack setCustomSpacing:20.0 afterView:sub];
    [_emptyView addSubview:stack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_emptyView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_emptyView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_emptyView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_emptyView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],

        [stack.centerXAnchor constraintEqualToAnchor:_emptyView.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:_emptyView.centerYAnchor constant:-20.0],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:_emptyView.leadingAnchor constant:32.0],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:_emptyView.trailingAnchor constant:-32.0],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:360.0],
    ]];
}

#pragma mark - Data Loading

- (void)reloadItems __attribute__((objc_direct)) {
    _items = [_library itemsInDirectoryURL:_directoryURL];
    _emptyView.hidden = (_items.count > 0);
    [_collectionView reloadData];
    if (_refreshControl.isRefreshing) {
        [_refreshControl endRefreshing];
    }
}

- (void)handlePullToRefresh {
    [self reloadItems];
}

- (void)setImporting:(BOOL)importing __attribute__((objc_direct)) {
    NSMutableArray<UIBarButtonItem *> *items = [self.navigationItem.rightBarButtonItems mutableCopy] ?: [NSMutableArray array];
    if (importing) {
        [_importSpinner startAnimating];
        if (![items containsObject:_spinnerBarButton]) {
            [items addObject:_spinnerBarButton];
        }
    } else {
        [_importSpinner stopAnimating];
        [items removeObject:_spinnerBarButton];
    }
    self.navigationItem.rightBarButtonItems = items;
}

#pragma mark - Reader Presentation

- (void)presentReaderForURL:(NSURL *)url {
    if (!url) return;
    if ([self.presentedViewController isKindOfClass:[XSCReaderViewController class]]) {
        [(XSCReaderViewController *)self.presentedViewController openBookURL:url];
        return;
    }
    XSCReaderViewController *reader = [[XSCReaderViewController alloc] initWithModel:_model];
    reader.modalPresentationStyle = UIModalPresentationFullScreen;
    reader.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    __weak typeof(self) weakSelf = self;
    reader.onRequestClose = ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf dismissViewControllerAnimated:YES completion:^{
            [strongSelf reloadItems];
        }];
    };
    [self presentViewController:reader animated:YES completion:nil];
    [reader openBookURL:url];
}

- (void)presentSettings {
    UIViewController *vc = [XSCReaderViewController makeSettingsControllerWithAutoLandscapeHandler:nil];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Import & Series Actions

- (void)importIntoCurrentTapped {
    [self presentImportPickerIntoDirectory:_directoryURL];
}

- (void)presentImportPickerIntoDirectory:(nullable NSURL *)destDir __attribute__((objc_direct)) {
    if (!destDir) return;
    NSString *curPath = _directoryURL.URLByStandardizingPath.path ?: @"";
    _pickerPurpose = [destDir.URLByStandardizingPath.path isEqualToString:curPath]
        ? XSCPickerPurposeImportIntoCurrent
        : XSCPickerPurposeImportIntoSeries;
    _pickerDestDir = destDir;

    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)presentOpenInPlacePicker {
    _pickerPurpose = XSCPickerPurposeOpenInPlace;
    _pickerDestDir = nil;

    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    if (urls.count == 0) return;

    if (_pickerPurpose == XSCPickerPurposeOpenInPlace) {
        NSURL *first = urls.firstObject;
        if (first) {
            [self presentReaderForURL:first];
        }
        return;
    }

    NSURL *dest = _pickerDestDir ?: _directoryURL;
    [self setImporting:YES];
    __weak typeof(self) weakSelf = self;
    [_library importURLs:urls intoDirectoryURL:dest completion:^(NSUInteger importedCount, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf setImporting:NO];
        [strongSelf reloadItems];
        if (importedCount == 0 && error) {
            [strongSelf showAlertWithTitle:@"Import Failed" message:error.localizedDescription];
        }
    }];
}

- (void)promptCreateSeriesWithCompletion:(void (^ _Nullable)(NSURL *seriesURL))completion __attribute__((objc_direct)) {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"New Series"
                                                                message:@"Enter a name for this series folder."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Series name";
        tf.autocapitalizationType = UITextAutocapitalizationTypeWords;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAC = ac;
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Create" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *act) {
        typeof(self) strongSelf = weakSelf;
        UIAlertController *strongAC = weakAC;
        if (!strongSelf || !strongAC) return;
        NSString *name = strongAC.textFields.firstObject.text ?: @"";
        NSError *err = nil;
        NSURL *created = [strongSelf->_library createSeriesNamed:name error:&err];
        if (!created) {
            [strongSelf showAlertWithTitle:@"Couldn\u2019t Create Series"
                                   message:err.localizedDescription ?: @"Invalid series name."];
            return;
        }
        [strongSelf reloadItems];
        if (completion) completion(created);
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptMoveBook:(XSCLibraryItem *)bookItem sourceView:(UIView *)sourceView __attribute__((objc_direct)) {
    NSArray<XSCLibraryItem *> *seriesList = [_library allSeries];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Move to Series"
                                                                   message:bookItem.title
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    NSString *currentParent = bookItem.url.URLByDeletingLastPathComponent.URLByStandardizingPath.path ?: @"";

    for (XSCLibraryItem *series in seriesList) {
        if ([series.url.URLByStandardizingPath.path isEqualToString:currentParent]) continue;
        [sheet addAction:[UIAlertAction actionWithTitle:series.title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *a) {
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            NSError *err = nil;
            if (![strongSelf->_library moveBookAtURL:bookItem.url toDirectoryURL:series.url model:strongSelf->_model error:&err]) {
                [strongSelf showAlertWithTitle:@"Move Failed" message:err.localizedDescription ?: @"Could not move book."];
            }
            [strongSelf reloadItems];
        }]];
    }

    if (!_isRoot) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Remove from Series (Library Root)"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *a) {
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            NSError *err = nil;
            if (![strongSelf->_library moveBookAtURL:bookItem.url toDirectoryURL:strongSelf->_library.rootURL model:strongSelf->_model error:&err]) {
                [strongSelf showAlertWithTitle:@"Move Failed" message:err.localizedDescription ?: @"Could not move book."];
            }
            [strongSelf reloadItems];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"New Series\u2026"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *a) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf promptCreateSeriesWithCompletion:^(NSURL *seriesURL) {
            NSError *err = nil;
            if (![strongSelf->_library moveBookAtURL:bookItem.url toDirectoryURL:seriesURL model:strongSelf->_model error:&err]) {
                [strongSelf showAlertWithTitle:@"Move Failed" message:err.localizedDescription ?: @"Could not move book."];
            }
            [strongSelf reloadItems];
        }];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (pop) {
        pop.sourceView = sourceView;
        pop.sourceRect = sourceView.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptRenameItem:(XSCLibraryItem *)item __attribute__((objc_direct)) {
    BOOL isSeries = (item.kind == XSCLibraryItemKindSeries);
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:(isSeries ? @"Rename Series" : @"Rename Book")
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = item.title;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAC = ac;
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Rename" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        typeof(self) strongSelf = weakSelf;
        UIAlertController *strongAC = weakAC;
        if (!strongSelf || !strongAC) return;
        NSString *newName = strongAC.textFields.firstObject.text ?: @"";
        NSError *err = nil;
        if (![strongSelf->_library renameItemAtURL:item.url toName:newName model:strongSelf->_model error:&err]) {
            [strongSelf showAlertWithTitle:@"Rename Failed" message:err.localizedDescription ?: @"Could not rename item."];
        }
        [strongSelf reloadItems];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)confirmDeleteItem:(XSCLibraryItem *)item __attribute__((objc_direct)) {
    BOOL isSeries = (item.kind == XSCLibraryItemKindSeries);
    NSString *msg = isSeries
        ? [NSString stringWithFormat:@"Delete \u201c%@\u201d and all %lu volume%@ inside it?",
           item.title, (unsigned long)item.bookCount, (item.bookCount == 1 ? @"" : @"s")]
        : [NSString stringWithFormat:@"Delete \u201c%@\u201d from your xsComic library?", item.title];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:(isSeries ? @"Delete Series" : @"Delete Book")
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSError *err = nil;
        if (![strongSelf->_library deleteItemAtURL:item.url error:&err]) {
            [strongSelf showAlertWithTitle:@"Delete Failed" message:err.localizedDescription ?: @"Could not delete item."];
        }
        [strongSelf reloadItems];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptRenameCurrentSeries __attribute__((objc_direct)) {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Rename Series"
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = self.title;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAC = ac;
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Rename" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        typeof(self) strongSelf = weakSelf;
        UIAlertController *strongAC = weakAC;
        if (!strongSelf || !strongAC) return;
        NSString *newName = strongAC.textFields.firstObject.text ?: @"";
        NSError *err = nil;
        NSURL *renamed = [strongSelf->_library renameItemAtURL:strongSelf->_directoryURL
                                                        toName:newName
                                                         model:strongSelf->_model
                                                         error:&err];
        if (!renamed) {
            [strongSelf showAlertWithTitle:@"Rename Failed" message:err.localizedDescription ?: @"Could not rename series."];
            return;
        }
        strongSelf->_directoryURL = renamed;
        strongSelf.title = renamed.lastPathComponent ?: newName;
        [strongSelf reloadItems];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)confirmDeleteCurrentSeries __attribute__((objc_direct)) {
    NSString *msg = [NSString stringWithFormat:@"Delete \u201c%@\u201d and all %lu volume%@ inside it?",
                     self.title ?: @"this series",
                     (unsigned long)_items.count,
                     (_items.count == 1 ? @"" : @"s")];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Delete Series"
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSError *err = nil;
        if ([strongSelf->_library deleteItemAtURL:strongSelf->_directoryURL error:&err]) {
            [strongSelf.navigationController popViewControllerAnimated:YES];
        } else {
            [strongSelf showAlertWithTitle:@"Delete Failed" message:err.localizedDescription ?: @"Could not delete series."];
        }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message __attribute__((objc_direct)) {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#pragma mark - UICollectionViewDataSource & Delegate

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)collectionView; (void)section;
    return (NSInteger)_items.count;
}

- (void)subtitleAndProgressForBookURL:(NSURL *)url
                            pageCount:(NSUInteger)pageCount
                          outSubtitle:(NSString * _Nullable * _Nonnull)outSubtitle
                          outProgress:(CGFloat *)outProgress __attribute__((objc_direct)) {
    NSNumber *savedIdx = [_model savedPageIndexForURL:url];
    NSUInteger idx = savedIdx ? savedIdx.unsignedIntegerValue : 0;
    if (idx > 0 && pageCount > 0) {
        NSUInteger clamped = (idx < pageCount) ? idx : (pageCount - 1);
        *outSubtitle = [NSString stringWithFormat:@"Page %lu / %lu", (unsigned long)(clamped + 1), (unsigned long)pageCount];
        *outProgress = (CGFloat)(clamped + 1) / (CGFloat)pageCount;
    } else if (idx > 0) {
        *outSubtitle = [NSString stringWithFormat:@"Page %lu", (unsigned long)(idx + 1)];
        *outProgress = 0.0;
    } else if (pageCount > 0) {
        *outSubtitle = [NSString stringWithFormat:@"%lu pages", (unsigned long)pageCount];
        *outProgress = 0.0;
    } else {
        *outSubtitle = @"";
        *outProgress = 0.0;
    }
}

- (__kindof UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                           cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    XSCLibraryCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"item" forIndexPath:indexPath];
    XSCLibraryItem *item = _items[(NSUInteger)indexPath.item];
    NSURL *coverURL = item.coverBookURL;
    NSString *cellKey = [XSCReaderModel persistenceKeyForURL:item.url] ?: item.url.path ?: item.title;
    cell.representedKey = cellKey;

    UIImage *cachedCover = coverURL ? [_library cachedCoverForBookURL:coverURL] : nil;
    NSString *subtitle = nil;
    CGFloat progress = 0.0;

    if (item.kind == XSCLibraryItemKindSeries) {
        subtitle = (item.bookCount == 1)
            ? @"1 volume"
            : [NSString stringWithFormat:@"%lu volumes", (unsigned long)item.bookCount];
    } else {
        NSUInteger cachedCount = [_library cachedPageCountForBookURL:item.url];
        [self subtitleAndProgressForBookURL:item.url
                                  pageCount:cachedCount
                                outSubtitle:&subtitle
                                outProgress:&progress];
    }

    [cell configureWithItem:item cover:cachedCover subtitle:subtitle progress:progress];

    if (coverURL && (!cachedCover || (item.kind == XSCLibraryItemKindBook && [_library cachedPageCountForBookURL:coverURL] == 0))) {
        __weak XSCLibraryCell *weakCell = cell;
        __weak typeof(self) weakSelf = self;
        [_library loadCoverForBookURL:coverURL completion:^(UIImage * _Nullable image, NSUInteger pageCount) {
            XSCLibraryCell *strongCell = weakCell;
            typeof(self) strongSelf = weakSelf;
            if (!strongCell || !strongSelf) return;
            [strongCell applyLoadedCover:image forKey:cellKey];
            if (item.kind == XSCLibraryItemKindBook && pageCount > 0) {
                NSString *updatedSub = nil;
                CGFloat updatedProg = 0.0;
                [strongSelf subtitleAndProgressForBookURL:item.url
                                                pageCount:pageCount
                                              outSubtitle:&updatedSub
                                              outProgress:&updatedProg];
                [strongCell applySubtitle:updatedSub progress:updatedProg forKey:cellKey];
            }
        }];
    }

    return cell;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)indexPath;
    UICollectionViewFlowLayout *fl = (UICollectionViewFlowLayout *)collectionViewLayout;
    CGFloat availableW = collectionView.bounds.size.width - fl.sectionInset.left - fl.sectionInset.right;
    NSInteger cols = 2;
    if (availableW >= 1000.0) cols = 5;
    else if (availableW >= 720.0) cols = 4;
    else if (availableW >= 480.0) cols = 3;

    CGFloat totalGap = fl.minimumInteritemSpacing * (CGFloat)(cols - 1);
    CGFloat cellW = floor((availableW - totalGap) / (CGFloat)cols);
    CGFloat coverH = ceil(cellW * 1.42) + 8.0;
    CGFloat textH = 56.0;
    return CGSizeMake(fmax(100.0, cellW), coverH + textH);
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)collectionView;
    XSCLibraryItem *item = _items[(NSUInteger)indexPath.item];
    if (item.kind == XSCLibraryItemKindSeries) {
        XSCLibraryViewController *seriesVC = [[XSCLibraryViewController alloc] initWithModel:_model
                                                                                     library:_library
                                                                                directoryURL:item.url
                                                                                       title:item.title];
        [self.navigationController pushViewController:seriesVC animated:YES];
    } else {
        [self presentReaderForURL:item.url];
    }
}

- (nullable UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
              contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath
                                                   point:(CGPoint)point {
    (void)point;
    XSCLibraryItem *item = _items[(NSUInteger)indexPath.item];
    UIView *sourceView = [collectionView cellForItemAtIndexPath:indexPath] ?: collectionView;
    __weak typeof(self) weakSelf = self;

    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu * _Nullable(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
        if (item.kind == XSCLibraryItemKindSeries) {
            [actions addObject:[UIAction actionWithTitle:@"Import Comics\u2026"
                                                   image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf presentImportPickerIntoDirectory:item.url];
            }]];
            [actions addObject:[UIAction actionWithTitle:@"Rename Series"
                                                   image:[UIImage systemImageNamed:@"pencil"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf promptRenameItem:item];
            }]];
            UIAction *del = [UIAction actionWithTitle:@"Delete Series"
                                                image:[UIImage systemImageNamed:@"trash"]
                                           identifier:nil
                                              handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf confirmDeleteItem:item];
            }];
            del.attributes = UIMenuElementAttributesDestructive;
            [actions addObject:del];
        } else {
            [actions addObject:[UIAction actionWithTitle:@"Move to Series\u2026"
                                                   image:[UIImage systemImageNamed:@"folder"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf promptMoveBook:item sourceView:sourceView];
            }]];
            [actions addObject:[UIAction actionWithTitle:@"Rename"
                                                   image:[UIImage systemImageNamed:@"pencil"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf promptRenameItem:item];
            }]];
            UIAction *del = [UIAction actionWithTitle:@"Delete"
                                                image:[UIImage systemImageNamed:@"trash"]
                                           identifier:nil
                                              handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf confirmDeleteItem:item];
            }];
            del.attributes = UIMenuElementAttributesDestructive;
            [actions addObject:del];
        }
        return [UIMenu menuWithTitle:item.title children:actions];
    }];
}

@end
