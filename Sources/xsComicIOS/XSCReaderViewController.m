/*
 XSCReaderViewController.m — Native iPhone & iPad reader view controller.

 Follows a Files-first, zero-copy model: books open directly in-place via
 security-scoped URLs from UIDocumentPickerViewController or "Open In…", with
 up to 10 recent bookmarks stored in NSUserDefaults for one-tap reopening.
 */

#import "XSCReaderViewController.h"
#import "XSCMetalCanvasIOS.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString * const kPrefSwapRTL = @"swapRTLPageTurnKeys";
static NSString * const kPrefContinueVolumes = @"continueAcrossVolumes";
static NSString * const kPrefAutoLandscapeSpread = @"autoDoublePageLandscape";
static NSString * const kPrefRecentBookmarks = @"recentBookBookmarks";
static const NSUInteger kMaxRecentBooks = 10;

static BOOL XSCPrefBool(NSString *key) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:key];
}

#pragma mark - Page List Sheet

@interface XSCPageListController : UITableViewController
- (instancetype)initWithPageCount:(NSUInteger)count
                     currentIndex:(NSUInteger)currentIndex
                         onSelect:(void (^)(NSUInteger oneBasedPage))onSelect;
@end

@implementation XSCPageListController {
    NSUInteger _pageCount;
    NSUInteger _currentIndex;
    void (^_onSelect)(NSUInteger);
}

- (instancetype)initWithPageCount:(NSUInteger)count
                     currentIndex:(NSUInteger)currentIndex
                         onSelect:(void (^)(NSUInteger))onSelect {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _pageCount = count;
        _currentIndex = currentIndex;
        _onSelect = [onSelect copy];
        self.title = @"Pages";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self.tableView registerClass:[UITableViewCell class] forCellReuseIdentifier:@"page"];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(closeSheet)];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (_pageCount > 0 && _currentIndex < _pageCount) {
        NSIndexPath *ip = [NSIndexPath indexPathForRow:(NSInteger)_currentIndex inSection:0];
        [self.tableView scrollToRowAtIndexPath:ip atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
    }
}

- (void)closeSheet {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return (NSInteger)_pageCount;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"page" forIndexPath:indexPath];
    NSUInteger idx = (NSUInteger)indexPath.row;
    cell.textLabel.text = [NSString stringWithFormat:@"Page %lu", (unsigned long)(idx + 1)];
    cell.textLabel.font = [UIFont monospacedDigitSystemFontOfSize:16.0 weight:(idx == _currentIndex ? UIFontWeightSemibold : UIFontWeightRegular)];
    cell.accessoryType = (idx == _currentIndex) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSUInteger page = (NSUInteger)indexPath.row + 1;
    void (^cb)(NSUInteger) = _onSelect;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb(page);
    }];
}

@end

#pragma mark - Settings Sheet

@interface XSCSettingsController : UITableViewController
@property (nonatomic, copy, nullable) void (^onAutoLandscapeChanged)(void);
@end

@implementation XSCSettingsController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = @"Settings";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(closeSheet)];
}

- (void)closeSheet {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad) ? 3 : 2;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UISwitch *sw = [[UISwitch alloc] init];
    sw.tag = indexPath.row;
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];

    if (indexPath.row == 0) {
        cell.textLabel.text = @"Swap left/right turns in RTL";
        sw.on = XSCPrefBool(kPrefSwapRTL);
    } else if (indexPath.row == 1) {
        cell.textLabel.text = @"Continue into adjacent volumes";
        sw.on = XSCPrefBool(kPrefContinueVolumes);
    } else {
        cell.textLabel.text = @"Two-page spread in iPad landscape";
        sw.on = XSCPrefBool(kPrefAutoLandscapeSpread);
    }
    cell.accessoryView = sw;
    return cell;
}

- (void)switchChanged:(UISwitch *)sender {
    NSString *key = kPrefSwapRTL;
    if (sender.tag == 1) key = kPrefContinueVolumes;
    else if (sender.tag == 2) key = kPrefAutoLandscapeSpread;
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:key];
    if (sender.tag == 2 && _onAutoLandscapeChanged) {
        _onAutoLandscapeChanged();
    }
}

@end

#pragma mark - Reader View Controller

@interface XSCReaderViewController () <
    XSCReaderModelDelegate,
    UIDocumentPickerDelegate,
    UITableViewDataSource,
    UITableViewDelegate
>
@end

@implementation XSCReaderViewController {
    XSCReaderModel *_model;
    XSCMetalCanvasIOS *_canvas;

    // Empty / Recents view
    UIView *_emptyContainer;
    UITableView *_recentsTable;
    NSMutableArray<NSDictionary<NSString *, id> *> *_recentItems; // {name, bookmark, pathKey?}

    // Translucent floating HUD
    UIVisualEffectView *_topBar;
    UIVisualEffectView *_bottomBar;
    UIButton *_backButton;
    UIButton *_openButton;
    UILabel *_titleLabel;
    UIButton *_pageModeButton;
    UIButton *_directionButton;
    UISlider *_pageSlider;
    UIButton *_pageIndicatorButton;
    BOOL _hudVisible;
    BOOL _isScrubbing;

    // Currently displayed decoded pages (for Share sheet & keyboard shortcut)
    XSCDecodedPage *_displayedLeftPage;
    XSCDecodedPage *_displayedRightPage;

    // Track last book/page to reset pan on turns & track manual iPad spread override
    uint64_t _lastBookID;
    NSUInteger _lastPageIndex;
    BOOL _userOverrodePageMode;
    CGSize _lastLayoutSize;
    NSString *_lastShownError;
}

- (instancetype)initWithModel:(XSCReaderModel *)model {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _model = model;
        _hudVisible = YES;
        _recentItems = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    [self loadRecentBookmarks];
    [self buildCanvas];
    [self buildEmptyState];
    [self buildHUD];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryWarningNotification:)
                                                 name:UIApplicationDidReceiveMemoryWarningNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleFlushStateNotification:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleFlushStateNotification:)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];

    _model.delegate = self;
    [self applyAutoLandscapeSpreadIfNeededForSize:self.view.bounds.size];
}

- (BOOL)prefersStatusBarHidden {
    return !_hudVisible && (_model.book != nil);
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return !_hudVisible && (_model.book != nil);
}

- (UIStatusBarAnimation)preferredStatusBarUpdateAnimation {
    return UIStatusBarAnimationFade;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize sz = self.view.bounds.size;
    if (!CGSizeEqualToSize(sz, _lastLayoutSize)) {
        _lastLayoutSize = sz;
        [self applyAutoLandscapeSpreadIfNeededForSize:sz];
    }
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:^(__unused id<UIViewControllerTransitionCoordinatorContext> ctx) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_lastLayoutSize = size;
        [strongSelf applyAutoLandscapeSpreadIfNeededForSize:size];
        [strongSelf->_canvas renderNow];
    } completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> ctx) {
        typeof(self) strongSelf = weakSelf;
        if (strongSelf) {
            [strongSelf->_canvas renderNow];
        }
    }];
}

- (void)applyAutoLandscapeSpreadIfNeededForSize:(CGSize)size {
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) return;
    if (!XSCPrefBool(kPrefAutoLandscapeSpread) || _userOverrodePageMode) return;
    XSCPageMode desired = (size.width > size.height) ? XSCPageModeDouble : XSCPageModeSingle;
    if (_model.pageMode != desired) {
        [_model togglePageMode];
    }
}

- (void)handleMemoryWarningNotification:(NSNotification *)note {
    (void)note;
    [_model.imageStore handleMemoryWarning];
}

- (void)handleFlushStateNotification:(NSNotification *)note {
    (void)note;
    [_model flushSavedState];
}

#pragma mark - UI Construction

- (void)buildCanvas {
    _canvas = [[XSCMetalCanvasIOS alloc] initWithFrame:self.view.bounds];
    _canvas.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_canvas];

    [NSLayoutConstraint activateConstraints:@[
        [_canvas.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_canvas.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_canvas.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_canvas.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    __weak typeof(self) weakSelf = self;
    _canvas.onTapLeft = ^{
        [weakSelf turnKey:XSCPageTurnKeyLeft];
    };
    _canvas.onTapRight = ^{
        [weakSelf turnKey:XSCPageTurnKeyRight];
    };
    _canvas.onTapCenter = ^{
        [weakSelf toggleHUD];
    };
    _canvas.onLongPressPage = ^(XSCDecodedPage *hitPage,
                                XSCDecodedPage * _Nullable leftPage,
                                XSCDecodedPage * _Nullable rightPage,
                                CGPoint locationInCanvas) {
        [weakSelf handleLongPressShareForHitPage:hitPage
                                        leftPage:leftPage
                                       rightPage:rightPage
                                      atLocation:locationInCanvas];
    };
}

- (void)buildEmptyState {
    _emptyContainer = [[UIView alloc] init];
    _emptyContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_emptyContainer];

    UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
    cfg.title = @"Open Comic\u2026";
    cfg.image = [UIImage systemImageNamed:@"folder"];
    cfg.imagePadding = 8.0;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 22, 12, 22);
    UIButton *openBtn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    openBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [openBtn addTarget:self action:@selector(presentDocumentPicker) forControlEvents:UIControlEventTouchUpInside];

    UILabel *sub = [[UILabel alloc] init];
    sub.translatesAutoresizingMaskIntoConstraints = NO;
    sub.text = @"Open CBZ, CBT, CBR, CB7, or an image folder from Files";
    sub.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    sub.textColor = UIColor.secondaryLabelColor;
    sub.textAlignment = NSTextAlignmentCenter;
    sub.numberOfLines = 0;

    _recentsTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _recentsTable.translatesAutoresizingMaskIntoConstraints = NO;
    _recentsTable.backgroundColor = UIColor.clearColor;
    _recentsTable.dataSource = self;
    _recentsTable.delegate = self;

    [_emptyContainer addSubview:openBtn];
    [_emptyContainer addSubview:sub];
    [_emptyContainer addSubview:_recentsTable];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_emptyContainer.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_emptyContainer.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_emptyContainer.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16.0],

        [openBtn.topAnchor constraintEqualToAnchor:_emptyContainer.topAnchor constant:24.0],
        [openBtn.centerXAnchor constraintEqualToAnchor:_emptyContainer.centerXAnchor],

        [sub.topAnchor constraintEqualToAnchor:openBtn.bottomAnchor constant:10.0],
        [sub.leadingAnchor constraintEqualToAnchor:_emptyContainer.leadingAnchor constant:24.0],
        [sub.trailingAnchor constraintEqualToAnchor:_emptyContainer.trailingAnchor constant:-24.0],

        [_recentsTable.topAnchor constraintEqualToAnchor:sub.bottomAnchor constant:12.0],
        [_recentsTable.leadingAnchor constraintEqualToAnchor:_emptyContainer.leadingAnchor],
        [_recentsTable.trailingAnchor constraintEqualToAnchor:_emptyContainer.trailingAnchor],
        [_recentsTable.bottomAnchor constraintEqualToAnchor:_emptyContainer.bottomAnchor],
    ]];
}

- (UIButton *)hudIconButton:(NSString *)symbolName action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *sym = [UIImageSymbolConfiguration configurationWithPointSize:17.0 weight:UIImageSymbolWeightMedium];
    [btn setImage:[UIImage systemImageNamed:symbolName withConfiguration:sym] forState:UIControlStateNormal];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [btn.widthAnchor constraintGreaterThanOrEqualToConstant:36.0],
        [btn.heightAnchor constraintEqualToConstant:36.0],
    ]];
    return btn;
}

- (void)buildHUD {
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];

    // Top bar
    _topBar = [[UIVisualEffectView alloc] initWithEffect:blur];
    _topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_topBar];

    _backButton = [self hudIconButton:@"chevron.left" action:@selector(closeBookTapped)];
    _backButton.accessibilityLabel = @"Library";
    _backButton.hidden = YES;
    _openButton = [self hudIconButton:@"folder" action:@selector(presentDocumentPicker)];
    _openButton.accessibilityLabel = @"Open Comic";
    _pageModeButton = [self hudIconButton:@"rectangle" action:@selector(togglePageModeTapped)];
    _pageModeButton.accessibilityLabel = @"Page Mode";

    _directionButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _directionButton.translatesAutoresizingMaskIntoConstraints = NO;
    _directionButton.titleLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    [_directionButton setTitle:@"LTR" forState:UIControlStateNormal];
    _directionButton.accessibilityLabel = @"Reading Direction";
    [_directionButton addTarget:self action:@selector(toggleDirectionTapped) forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [_directionButton.widthAnchor constraintGreaterThanOrEqualToConstant:40.0],
        [_directionButton.heightAnchor constraintEqualToConstant:36.0],
    ]];

    UIButton *settingsBtn = [self hudIconButton:@"gearshape" action:@selector(presentSettings)];
    settingsBtn.accessibilityLabel = @"Settings";

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.text = @"xsComic";
    _titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *topStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _backButton, _openButton, _titleLabel, _directionButton, _pageModeButton, settingsBtn
    ]];
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    topStack.axis = UILayoutConstraintAxisHorizontal;
    topStack.alignment = UIStackViewAlignmentCenter;
    topStack.spacing = 8.0;
    [_topBar.contentView addSubview:topStack];

    // Bottom bar
    _bottomBar = [[UIVisualEffectView alloc] initWithEffect:blur];
    _bottomBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_bottomBar];

    UIButton *listBtn = [self hudIconButton:@"list.bullet" action:@selector(presentPageList)];

    _pageSlider = [[UISlider alloc] init];
    _pageSlider.translatesAutoresizingMaskIntoConstraints = NO;
    _pageSlider.minimumValue = 1.0;
    _pageSlider.maximumValue = 1.0;
    _pageSlider.value = 1.0;
    [_pageSlider addTarget:self action:@selector(sliderValueChanged:) forControlEvents:UIControlEventValueChanged];
    [_pageSlider addTarget:self action:@selector(sliderTouchEnded:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];

    _pageIndicatorButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _pageIndicatorButton.translatesAutoresizingMaskIntoConstraints = NO;
    _pageIndicatorButton.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    [_pageIndicatorButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_pageIndicatorButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_pageIndicatorButton setTitle:@"" forState:UIControlStateNormal];
    [_pageIndicatorButton addTarget:self action:@selector(presentPageJumpAlert) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *botStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        listBtn, _pageSlider, _pageIndicatorButton
    ]];
    botStack.translatesAutoresizingMaskIntoConstraints = NO;
    botStack.axis = UILayoutConstraintAxisHorizontal;
    botStack.alignment = UIStackViewAlignmentCenter;
    botStack.spacing = 10.0;
    [_bottomBar.contentView addSubview:botStack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_topBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_topBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_topBar.topAnchor constraintEqualToAnchor:self.view.topAnchor],

        [_emptyContainer.topAnchor constraintEqualToAnchor:_topBar.bottomAnchor constant:8.0],

        [topStack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12.0],
        [topStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0],
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:4.0],
        [topStack.bottomAnchor constraintEqualToAnchor:_topBar.contentView.bottomAnchor constant:-6.0],

        [_bottomBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_bottomBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_bottomBar.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [botStack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12.0],
        [botStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0],
        [botStack.topAnchor constraintEqualToAnchor:_bottomBar.contentView.topAnchor constant:6.0],
        [botStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-6.0],
    ]];
}

#pragma mark - Actions & Navigation

- (void)openBookURL:(NSURL *)url {
    if (!url) return;
    [_model openURL:url];
}

- (void)closeBookTapped {
    [_model closeBook];
    if (_onRequestClose) {
        _onRequestClose();
    }
}

- (void)turnKey:(XSCPageTurnKey)key {
    [_model turnPageForKey:key
       swapRTLPageTurnKeys:XSCPrefBool(kPrefSwapRTL)
     continueAcrossVolumes:XSCPrefBool(kPrefContinueVolumes)];
}

- (void)toggleHUD {
    if (!_model.book) return;
    _hudVisible = !_hudVisible;
    _topBar.userInteractionEnabled = _hudVisible;
    _bottomBar.userInteractionEnabled = _hudVisible;
    [UIView animateWithDuration:0.2 animations:^{
        self->_topBar.alpha = self->_hudVisible ? 1.0 : 0.0;
        self->_bottomBar.alpha = self->_hudVisible ? 1.0 : 0.0;
        [self setNeedsStatusBarAppearanceUpdate];
    }];
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
}

- (void)togglePageModeTapped {
    _userOverrodePageMode = YES;
    [_model togglePageMode];
}

- (void)toggleDirectionTapped {
    [_model toggleDirection];
}

- (void)sliderValueChanged:(UISlider *)slider {
    _isScrubbing = YES;
    NSInteger page = (NSInteger)lrintf(slider.value);
    NSUInteger total = _model.book ? _model.book.pageCount : 0;
    [_pageIndicatorButton setTitle:[NSString stringWithFormat:@"%ld / %lu", (long)page, (unsigned long)total]
                          forState:UIControlStateNormal];
}

- (void)sliderTouchEnded:(UISlider *)slider {
    _isScrubbing = NO;
    NSInteger page = (NSInteger)lrintf(slider.value);
    [_model jumpToOneBasedPageNumber:page];
}

- (void)presentPageJumpAlert {
    if (!_model.book || _model.book.pageCount == 0) return;
    NSUInteger total = _model.book.pageCount;
    NSUInteger currentOneBased = _model.currentIndex + 1;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Jump to Page"
                                                                message:[NSString stringWithFormat:@"Enter a page number (1\u2013%lu)", (unsigned long)total]
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%lu", (unsigned long)currentOneBased];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAC = ac;
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Go" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *act) {
        UIAlertController *strongAC = weakAC;
        typeof(self) strongSelf = weakSelf;
        if (!strongAC || !strongSelf) return;
        NSString *txt = strongAC.textFields.firstObject.text;
        NSInteger page = txt.integerValue;
        [strongSelf->_model jumpToOneBasedPageNumber:page];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)presentPageList {
    if (!_model.book || _model.book.pageCount == 0) return;
    __weak typeof(self) weakSelf = self;
    XSCPageListController *vc = [[XSCPageListController alloc] initWithPageCount:_model.book.pageCount
                                                                    currentIndex:_model.currentIndex
                                                                        onSelect:^(NSUInteger oneBased) {
        typeof(self) strongSelf = weakSelf;
        if (strongSelf) {
            [strongSelf->_model jumpToOneBasedPageNumber:(NSInteger)oneBased];
        }
    }];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

+ (UIViewController *)makeSettingsControllerWithAutoLandscapeHandler:(void (^ _Nullable)(void))handler {
    XSCSettingsController *vc = [[XSCSettingsController alloc] init];
    vc.onAutoLandscapeChanged = handler;
    return vc;
}

- (void)presentSettings {
    __weak typeof(self) weakSelf = self;
    UIViewController *vc = [XSCReaderViewController makeSettingsControllerWithAutoLandscapeHandler:^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_userOverrodePageMode = NO;
        [strongSelf applyAutoLandscapeSpreadIfNeededForSize:strongSelf.view.bounds.size];
    }];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)presentDocumentPicker {
    // Use UTTypeItem so every .cbz/.cbr/.cbt/.cb7/.zip/.tar/.rar/.7z and image folder
    // is selectable regardless of which UTI another app or File Provider assigned to it.
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *picked = urls.firstObject;
    if (picked) {
        [self openBookURL:picked];
    }
}

#pragma mark - Press-and-Hold Share Sheet

- (void)handleLongPressShareForHitPage:(XSCDecodedPage *)hitPage
                              leftPage:(nullable XSCDecodedPage *)leftPage
                             rightPage:(nullable XSCDecodedPage *)rightPage
                            atLocation:(CGPoint)locationInCanvas {
    if (self.presentedViewController) return;

    if (leftPage && rightPage) {
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:nil
                                                                       message:nil
                                                                preferredStyle:UIAlertControllerStyleActionSheet];
        __weak typeof(self) weakSelf = self;
        [sheet addAction:[UIAlertAction actionWithTitle:@"Share Page"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *act) {
            [weakSelf shareLeftPage:hitPage rightPage:nil atLocation:locationInCanvas];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"Share Spread"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *act) {
            [weakSelf shareLeftPage:leftPage rightPage:rightPage atLocation:locationInCanvas];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];
        UIPopoverPresentationController *pop = sheet.popoverPresentationController;
        if (pop) {
            pop.sourceView = _canvas;
            pop.sourceRect = CGRectMake(locationInCanvas.x, locationInCanvas.y, 1.0, 1.0);
        }
        [self presentViewController:sheet animated:YES completion:nil];
    } else {
        [self shareLeftPage:hitPage rightPage:nil atLocation:locationInCanvas];
    }
}

- (void)shareLeftPage:(nullable XSCDecodedPage *)leftPage
            rightPage:(nullable XSCDecodedPage *)rightPage
           atLocation:(CGPoint)locationInCanvas {
    if (!leftPage && !rightPage) return;

    NSData *singleGifData = (leftPage && !rightPage && leftPage.isAnimatedGIF)
        ? leftPage.gifData
        : ((!leftPage && rightPage && rightPage.isAnimatedGIF) ? rightPage.gifData : nil);

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            id shareItem = nil;
            if (singleGifData.length > 0) {
                shareItem = singleGifData;
            } else {
                CGImageRef cg = [XSCDecodedPage newOrientedCGImageForLeftPage:leftPage rightPage:rightPage];
                if (cg) {
                    shareItem = [UIImage imageWithCGImage:cg];
                    CGImageRelease(cg);
                }
            }
            if (!shareItem) return;

            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf || strongSelf.presentedViewController) return;
                UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[shareItem]
                                                                                  applicationActivities:nil];
                UIPopoverPresentationController *pop = avc.popoverPresentationController;
                if (pop) {
                    pop.sourceView = strongSelf->_canvas;
                    pop.sourceRect = CGRectMake(locationInCanvas.x, locationInCanvas.y, 1.0, 1.0);
                }
                [strongSelf presentViewController:avc animated:YES completion:nil];
            });
        }
    });
}

#pragma mark - Recent Security-Scoped Bookmarks

- (void)loadRecentBookmarks {
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:kPrefRecentBookmarks];
    [_recentItems removeAllObjects];
    if ([saved isKindOfClass:[NSArray class]]) {
        for (id obj in saved) {
            if ([obj isKindOfClass:[NSDictionary class]] && obj[@"name"] && obj[@"bookmark"]) {
                [_recentItems addObject:obj];
            }
        }
    }
}

- (void)recordRecentURL:(NSURL *)url {
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSError *err = nil;
    NSData *bm = [url bookmarkDataWithOptions:0
               includingResourceValuesForKeys:nil
                                relativeToURL:nil
                                        error:&err];
    if (!bm) {
        bm = [url bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
           includingResourceValuesForKeys:nil
                            relativeToURL:nil
                                    error:&err];
    }
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!bm) return;

    NSString *name = url.lastPathComponent ?: @"Comic";
    NSString *pathKey = [XSCReaderModel persistenceKeyForURL:url] ?: @"";
    NSMutableIndexSet *dupes = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < _recentItems.count; i++) {
        NSDictionary *existing = _recentItems[i];
        NSString *existingKey = existing[@"pathKey"];
        if (pathKey.length > 0 && existingKey.length > 0) {
            if ([existingKey isEqualToString:pathKey]) [dupes addIndex:i];
        } else if ([existing[@"name"] isEqualToString:name]) {
            [dupes addIndex:i];
        }
    }
    [_recentItems removeObjectsAtIndexes:dupes];
    NSMutableDictionary<NSString *, id> *entry = [NSMutableDictionary dictionaryWithDictionary:@{
        @"name": name,
        @"bookmark": bm,
    }];
    if (pathKey.length > 0) {
        entry[@"pathKey"] = pathKey;
    }
    [_recentItems insertObject:[entry copy] atIndex:0];
    while (_recentItems.count > kMaxRecentBooks) {
        [_recentItems removeLastObject];
    }
    [[NSUserDefaults standardUserDefaults] setObject:_recentItems forKey:kPrefRecentBookmarks];
    [_recentsTable reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return (NSInteger)_recentItems.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return _recentItems.count > 0 ? @"Recent Books" : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"recent"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"recent"];
    }
    NSDictionary *item = _recentItems[(NSUInteger)indexPath.row];
    cell.textLabel.text = item[@"name"];
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    NSString *savedDetail = nil;
    NSString *pathKey = item[@"pathKey"];
    if (pathKey.length > 0) {
        NSDictionary *savedPages = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"lastPageByPath"];
        NSNumber *savedIdx = savedPages[pathKey];
        if ([savedIdx isKindOfClass:[NSNumber class]] && savedIdx.unsignedIntegerValue > 0) {
            savedDetail = [NSString stringWithFormat:@"Page %lu", (unsigned long)(savedIdx.unsignedIntegerValue + 1)];
        }
    }
    cell.detailTextLabel.text = savedDetail;
    cell.imageView.image = [UIImage systemImageNamed:@"book.closed"];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return YES;
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete) {
        NSUInteger row = (NSUInteger)indexPath.row;
        if (row < _recentItems.count) {
            [_recentItems removeObjectAtIndex:row];
            [[NSUserDefaults standardUserDefaults] setObject:_recentItems forKey:kPrefRecentBookmarks];
            [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
            if (_recentItems.count == 0) {
                [tableView reloadData];
            }
        }
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = _recentItems[(NSUInteger)indexPath.row];
    NSData *bm = item[@"bookmark"];
    BOOL stale = NO;
    NSError *err = nil;
    NSURL *url = [NSURL URLByResolvingBookmarkData:bm
                                           options:0
                                     relativeToURL:nil
                               bookmarkDataIsStale:&stale
                                             error:&err];
    if (url) {
        NSString *oldKey = item[@"pathKey"];
        if (oldKey.length > 0) {
            [_model migrateSavedStateFromKey:oldKey toURL:url];
        }
        if (stale) {
            [self recordRecentURL:url];
        }
        [self openBookURL:url];
    } else {
        NSString *name = item[@"name"] ?: @"this book";
        [_recentItems removeObjectAtIndex:(NSUInteger)indexPath.row];
        [[NSUserDefaults standardUserDefaults] setObject:_recentItems forKey:kPrefRecentBookmarks];
        [_recentsTable reloadData];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Book Unavailable"
                                                                    message:[NSString stringWithFormat:@"Couldn\u2019t reopen \u201c%@\u201d. It may have been moved or deleted in Files.", name]
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        if (!self.presentedViewController) {
            [self presentViewController:ac animated:YES completion:nil];
        }
    }
}

#pragma mark - XSCReaderModelDelegate

- (void)readerModel:(XSCReaderModel *)model
     displayLeftPage:(nullable XSCDecodedPage *)leftPage
           rightPage:(nullable XSCDecodedPage *)rightPage
        showEmptyCTA:(BOOL)showEmptyCTA
           isLoading:(BOOL)isLoading
          statusText:(nullable NSString *)statusText {
    (void)model;
    _displayedLeftPage = leftPage;
    _displayedRightPage = rightPage;
    _emptyContainer.hidden = !showEmptyCTA;
    _bottomBar.hidden = showEmptyCTA;
    _canvas.userInteractionEnabled = !showEmptyCTA;
    if (showEmptyCTA) {
        _hudVisible = YES;
        _topBar.alpha = 1.0;
        _bottomBar.alpha = 1.0;
        _topBar.userInteractionEnabled = YES;
        _bottomBar.userInteractionEnabled = YES;
        [self setNeedsStatusBarAppearanceUpdate];
        [_recentsTable reloadData];
    }
    [_canvas displayLeftPage:leftPage
                   rightPage:rightPage
                   isLoading:isLoading
                  statusText:statusText];
}

- (void)readerModelDidUpdateState:(XSCReaderModel *)model {
    uint64_t bookID = model.book ? model.book.bookID : 0;
    BOOL bookChanged = (bookID != _lastBookID);
    if (bookChanged || model.currentIndex != _lastPageIndex) {
        _lastBookID = bookID;
        _lastPageIndex = model.currentIndex;
        [_canvas setFitMode];
    }
    NSURL *bookURL = model.book ? model.book.sourceURL : nil;
    if (bookChanged && bookURL) {
        [self recordRecentURL:bookURL];
    }

    BOOL hasBook = (model.book != nil);
    BOOL showBack = hasBook || (_onRequestClose != nil);
    _backButton.hidden = !showBack;
    _openButton.hidden = showBack;
    _titleLabel.text = model.book ? model.book.displayTitle : @"xsComic";

    NSString *modeSym = (model.pageMode == XSCPageModeDouble) ? @"rectangle.split.2x1" : @"rectangle";
    UIImageSymbolConfiguration *sym = [UIImageSymbolConfiguration configurationWithPointSize:17.0 weight:UIImageSymbolWeightMedium];
    [_pageModeButton setImage:[UIImage systemImageNamed:modeSym withConfiguration:sym] forState:UIControlStateNormal];

    BOOL isRTL = (model.direction == XSCReadingDirectionRTL);
    [_directionButton setTitle:(isRTL ? @"RTL" : @"LTR") forState:UIControlStateNormal];
    _pageSlider.semanticContentAttribute = isRTL
        ? UISemanticContentAttributeForceRightToLeft
        : UISemanticContentAttributeForceLeftToRight;

    if (model.book && model.book.pageCount > 0) {
        _pageSlider.enabled = YES;
        _pageSlider.minimumValue = 1.0f;
        _pageSlider.maximumValue = (float)model.book.pageCount;
        if (!_isScrubbing) {
            _pageSlider.value = (float)(model.currentIndex + 1);
            [_pageIndicatorButton setTitle:model.pageIndicatorText forState:UIControlStateNormal];
        }
    } else {
        _pageSlider.enabled = NO;
        _pageSlider.minimumValue = 1.0f;
        _pageSlider.maximumValue = 1.0f;
        _pageSlider.value = 1.0f;
        [_pageIndicatorButton setTitle:@"" forState:UIControlStateNormal];
    }

    if (model.errorMessage && ![model.errorMessage isEqualToString:_lastShownError]) {
        _lastShownError = [model.errorMessage copy];
        [self presentErrorMessage:_lastShownError attempt:0];
    } else if (!model.errorMessage) {
        _lastShownError = nil;
    }
}

- (void)presentErrorMessage:(NSString *)message attempt:(NSUInteger)attempt {
    if (!message || attempt > 5) return;
    if (self.presentedViewController) {
        // Wait for a dismissing UIDocumentPickerViewController rather than silently dropping the alert.
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf presentErrorMessage:message attempt:attempt + 1];
        });
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Couldn\u2019t Open Book"
                                                                message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#pragma mark - iPadOS Hardware Keyboard Shortcuts

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (NSArray<UIKeyCommand *> *)keyCommands {
    return @[
        [UIKeyCommand keyCommandWithInput:UIKeyInputLeftArrow modifierFlags:0 action:@selector(keyLeft)],
        [UIKeyCommand keyCommandWithInput:UIKeyInputRightArrow modifierFlags:0 action:@selector(keyRight)],
        [UIKeyCommand keyCommandWithInput:@" " modifierFlags:0 action:@selector(keyForward)],
        [UIKeyCommand keyCommandWithInput:@" " modifierFlags:UIKeyModifierShift action:@selector(keyBackward)],
        [UIKeyCommand keyCommandWithInput:@"o" modifierFlags:UIKeyModifierCommand action:@selector(presentDocumentPicker)],
        [UIKeyCommand keyCommandWithInput:@"d" modifierFlags:UIKeyModifierCommand action:@selector(toggleDirectionTapped)],
        [UIKeyCommand keyCommandWithInput:@"p" modifierFlags:UIKeyModifierCommand action:@selector(togglePageModeTapped)],
        [UIKeyCommand keyCommandWithInput:@"g" modifierFlags:UIKeyModifierCommand action:@selector(presentPageJumpAlert)],
        [UIKeyCommand keyCommandWithInput:@"0" modifierFlags:UIKeyModifierCommand action:@selector(keyZoomFit)],
        [UIKeyCommand keyCommandWithInput:@"1" modifierFlags:UIKeyModifierCommand action:@selector(keyZoomActual)],
        [UIKeyCommand keyCommandWithInput:@"=" modifierFlags:UIKeyModifierCommand action:@selector(keyZoomIn)],
        [UIKeyCommand keyCommandWithInput:@"-" modifierFlags:UIKeyModifierCommand action:@selector(keyZoomOut)],
        [UIKeyCommand keyCommandWithInput:@"c" modifierFlags:UIKeyModifierCommand action:@selector(keyShare)],
    ];
}

- (void)keyLeft     { [self turnKey:XSCPageTurnKeyLeft]; }
- (void)keyRight    { [self turnKey:XSCPageTurnKeyRight]; }
- (void)keyForward  { [_model goForwardContinueAcrossVolumes:XSCPrefBool(kPrefContinueVolumes)]; }
- (void)keyBackward { [_model goBackwardContinueAcrossVolumes:XSCPrefBool(kPrefContinueVolumes)]; }
- (void)keyZoomFit    { [_canvas setFitMode]; }
- (void)keyZoomActual { [_canvas setCustomScale:1.0]; }
- (void)keyZoomIn     { [_canvas adjustZoomByFactor:1.25]; }
- (void)keyZoomOut    { [_canvas adjustZoomByFactor:0.8]; }
- (void)keyShare {
    if (!_displayedLeftPage && !_displayedRightPage) return;
    CGPoint center = CGPointMake(CGRectGetMidX(_canvas.bounds), CGRectGetMidY(_canvas.bounds));
    [self shareLeftPage:_displayedLeftPage rightPage:_displayedRightPage atLocation:center];
}

@end
