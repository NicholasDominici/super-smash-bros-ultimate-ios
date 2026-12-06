// Minimal floating Save States strip over the live game (iOS, iPadOS & iPhone Duo).
// Supports both touch and full gamepad navigation:
//   - Touch: tap screenshot to resume, tap + to save, press-and-hold for Overwrite/Delete, tap game above to dismiss.
//   - Gamepad: ZL+ZR+Minus toggles strip; D-pad/Left Stick navigates; A resumes/saves; hold A (0.42s) or press X/Y for Overwrite/Delete; B dismisses.
#import "DmSaveStatesOverlay.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include "hle_savestate.h"

static const uint64_t kBtnA     = 1ull << 0;
static const uint64_t kBtnB     = 1ull << 1;
static const uint64_t kBtnX     = 1ull << 2;
static const uint64_t kBtnY     = 1ull << 3;
static const uint64_t kBtnLeft  = 1ull << 12;
static const uint64_t kBtnUp    = 1ull << 13;
static const uint64_t kBtnRight = 1ull << 14;
static const uint64_t kBtnDown  = 1ull << 15;

static NSString *dm_ss_relative_time(uint64_t ts) {
    if (ts == 0) return @"";
    NSTimeInterval dt = [[NSDate date] timeIntervalSince1970] - (double)ts;
    if (dt < 0) dt = 0;
    if (dt < 10) return @"Just now";
    if (dt < 60) return [NSString stringWithFormat:@"%ds ago", (int)dt];
    if (dt < 3600) return [NSString stringWithFormat:@"%dm ago", (int)(dt / 60)];
    if (dt < 86400) return [NSString stringWithFormat:@"%dh ago", (int)(dt / 3600)];
    int days = (int)(dt / 86400);
    return days == 1 ? @"1d ago" : [NSString stringWithFormat:@"%dd ago", days];
}

@interface DmSaveSlotCard : UIView <UIContextMenuInteractionDelegate>
@property (nonatomic) dm_ss_slot_info_t info;
@property (nonatomic) BOOL busy;
@property (nonatomic) BOOL gamepadFocused;
@property (nonatomic, copy) void (^onTap)(int slot);
@property (nonatomic, copy) void (^onOverwrite)(int slot);
@property (nonatomic, copy) void (^onDelete)(int slot);
- (instancetype)initWithInfo:(dm_ss_slot_info_t)info frame:(CGRect)frame busy:(BOOL)busy;
- (void)setGamepadFocused:(BOOL)focused animated:(BOOL)animated;
@end

@implementation DmSaveSlotCard {
    UIView *_clip;
    UIImageView *_plusIcon;
    CAShapeLayer *_dashedBorder;
    CAGradientLayer *_fallbackGrad;
    CAGradientLayer *_scrimGrad;
    UIView *_busyMask;
    UIActivityIndicatorView *_spinner;
    UIContextMenuInteraction *_ctxInteraction;
}

- (instancetype)initWithInfo:(dm_ss_slot_info_t)info frame:(CGRect)frame busy:(BOOL)busy {
    if (!(self = [super initWithFrame:frame])) return nil;
    _info = info;
    _busy = busy;

    self.backgroundColor = UIColor.clearColor;
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOpacity = 0.45f;
    self.layer.shadowRadius = 12.0;
    self.layer.shadowOffset = CGSizeMake(0, 6);

    _clip = [[UIView alloc] initWithFrame:self.bounds];
    _clip.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _clip.layer.cornerRadius = 14.0;
    _clip.layer.cornerCurve = kCACornerCurveContinuous;
    _clip.layer.masksToBounds = YES;
    [self addSubview:_clip];

    if (info.occupied) {
        _clip.layer.borderWidth = 1.0;
        _clip.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.24].CGColor;

        UIView *content = [[UIView alloc] initWithFrame:_clip.bounds];
        content.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        content.alpha = info.live_session ? 1.0 : 0.62;
        [_clip addSubview:content];

        UIImage *img = info.thumb_path[0] ? [UIImage imageWithContentsOfFile:@(info.thumb_path)] : nil;
        if (img) {
            UIImageView *iv = [[UIImageView alloc] initWithFrame:content.bounds];
            iv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            iv.contentMode = UIViewContentModeScaleAspectFill;
            iv.clipsToBounds = YES;
            iv.image = img;
            [content addSubview:iv];
        } else {
            _fallbackGrad = [CAGradientLayer layer];
            _fallbackGrad.colors = @[
                (id)[UIColor colorWithWhite:0.16 alpha:1.0].CGColor,
                (id)[UIColor colorWithWhite:0.08 alpha:1.0].CGColor,
            ];
            _fallbackGrad.startPoint = CGPointMake(0.0, 0.0);
            _fallbackGrad.endPoint = CGPointMake(1.0, 1.0);
            _fallbackGrad.frame = content.bounds;
            [content.layer addSublayer:_fallbackGrad];

            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightRegular];
            UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"gamecontroller.fill" withConfiguration:cfg]];
            icon.tintColor = [UIColor colorWithWhite:1 alpha:0.24];
            icon.contentMode = UIViewContentModeCenter;
            icon.frame = content.bounds;
            icon.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [content addSubview:icon];
        }

        _scrimGrad = [CAGradientLayer layer];
        _scrimGrad.colors = @[
            (id)UIColor.clearColor.CGColor,
            (id)UIColor.clearColor.CGColor,
            (id)[UIColor colorWithWhite:0 alpha:0.76].CGColor,
        ];
        _scrimGrad.startPoint = CGPointMake(0.5, 0.0);
        _scrimGrad.endPoint = CGPointMake(0.5, 1.0);
        _scrimGrad.frame = content.bounds;
        [content.layer addSublayer:_scrimGrad];

        NSString *rel = dm_ss_relative_time(info.timestamp_unix);
        if (rel.length > 0) {
            UILabel *lb = [[UILabel alloc] initWithFrame:CGRectMake(10, frame.size.height - 24, frame.size.width - 20, 16)];
            lb.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
            lb.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
            lb.textColor = [UIColor colorWithWhite:1 alpha:0.96];
            lb.text = rel;
            lb.numberOfLines = 1;
            lb.layer.shadowColor = UIColor.blackColor.CGColor;
            lb.layer.shadowOpacity = 0.65f;
            lb.layer.shadowRadius = 2.0;
            lb.layer.shadowOffset = CGSizeMake(0, 1);
            [content addSubview:lb];
        }

        if (!busy) {
            _ctxInteraction = [[UIContextMenuInteraction alloc] initWithDelegate:self];
            [self addInteraction:_ctxInteraction];
        }
    } else {
        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
        blur.frame = _clip.bounds;
        blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_clip addSubview:blur];

        UIView *tint = [[UIView alloc] initWithFrame:_clip.bounds];
        tint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        tint.backgroundColor = [UIColor colorWithWhite:0 alpha:0.28];
        [_clip addSubview:tint];

        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightMedium];
        _plusIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"plus" withConfiguration:cfg]];
        _plusIcon.tintColor = [UIColor colorWithWhite:1 alpha:0.72];
        _plusIcon.contentMode = UIViewContentModeCenter;
        _plusIcon.frame = _clip.bounds;
        _plusIcon.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_clip addSubview:_plusIcon];

        _dashedBorder = [CAShapeLayer layer];
        _dashedBorder.fillColor = UIColor.clearColor.CGColor;
        _dashedBorder.strokeColor = [UIColor colorWithWhite:1 alpha:0.22].CGColor;
        _dashedBorder.lineWidth = 1.25;
        _dashedBorder.lineDashPattern = @[@6, @5];
        [_clip.layer addSublayer:_dashedBorder];
    }

    if (busy) {
        _busyMask = [[UIView alloc] initWithFrame:_clip.bounds];
        _busyMask.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _busyMask.backgroundColor = [UIColor colorWithWhite:0 alpha:0.50];
        [_clip addSubview:_busyMask];

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.color = UIColor.whiteColor;
        _spinner.center = CGPointMake(CGRectGetMidX(_busyMask.bounds), CGRectGetMidY(_busyMask.bounds));
        _spinner.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        [_spinner startAnimating];
        [_busyMask addSubview:_spinner];
    }

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    [self addGestureRecognizer:tap];
    return self;
}

- (void)setGamepadFocused:(BOOL)gamepadFocused {
    [self setGamepadFocused:gamepadFocused animated:NO];
}

- (void)setGamepadFocused:(BOOL)focused animated:(BOOL)animated {
    _gamepadFocused = focused;
    if (focused) {
        _clip.layer.borderWidth = 2.5;
        _clip.layer.borderColor = UIColor.whiteColor.CGColor;
        if (_dashedBorder) _dashedBorder.hidden = YES;
        if (_plusIcon) _plusIcon.tintColor = [UIColor colorWithWhite:1 alpha:0.96];
        self.layer.shadowColor = UIColor.whiteColor.CGColor;
        self.layer.shadowOpacity = 0.28f;
        self.layer.shadowRadius = 14.0;
        self.layer.shadowOffset = CGSizeMake(0, 4);
    } else {
        if (_info.occupied) {
            _clip.layer.borderWidth = 1.0;
            _clip.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.24].CGColor;
        } else {
            _clip.layer.borderWidth = 0.0;
            _clip.layer.borderColor = nil;
            if (_dashedBorder) _dashedBorder.hidden = NO;
            if (_plusIcon) _plusIcon.tintColor = [UIColor colorWithWhite:1 alpha:0.72];
        }
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        self.layer.shadowOpacity = 0.45f;
        self.layer.shadowRadius = 12.0;
        self.layer.shadowOffset = CGSizeMake(0, 6);
    }

    CGAffineTransform target = focused ? CGAffineTransformMakeScale(1.04, 1.04) : CGAffineTransformIdentity;
    if (animated) {
        [UIView animateWithDuration:0.22
                              delay:0.0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{ self.transform = target; }
                         completion:nil];
    } else {
        self.transform = target;
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_fallbackGrad) _fallbackGrad.frame = _clip.bounds;
    if (_scrimGrad) _scrimGrad.frame = _clip.bounds;
    if (_dashedBorder) {
        CGRect r = CGRectInset(_clip.bounds, 0.75, 0.75);
        _dashedBorder.path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:14.0].CGPath;
        _dashedBorder.frame = _clip.bounds;
    }
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:14.0].CGPath;
}

- (void)handleTap:(UITapGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateEnded && !_busy && self.onTap) {
        self.onTap(_info.slot);
    }
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location {
    (void)interaction; (void)location;
    if (!_info.occupied || _busy) return nil;
    __weak DmSaveSlotCard *weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        (void)suggested;
        UIAction *overwrite = [UIAction actionWithTitle:@"Overwrite"
                                                  image:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath"]
                                             identifier:nil
                                                handler:^(__kindof UIAction *a) {
            (void)a;
            DmSaveSlotCard *s = weakSelf;
            if (s && s.onOverwrite) s.onOverwrite(s.info.slot);
        }];
        UIAction *del = [UIAction actionWithTitle:@"Delete"
                                            image:[UIImage systemImageNamed:@"trash"]
                                       identifier:nil
                                          handler:^(__kindof UIAction *a) {
            (void)a;
            DmSaveSlotCard *s = weakSelf;
            if (s && s.onDelete) s.onDelete(s.info.slot);
        }];
        del.attributes = UIMenuElementAttributesDestructive;
        return [UIMenu menuWithTitle:@"" children:@[overwrite, del]];
    }];
}

- (UITargetedPreview *)targetedCardPreview {
    UIPreviewParameters *params = [UIPreviewParameters new];
    params.backgroundColor = UIColor.clearColor;
    params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:14.0];
    return [[UITargetedPreview alloc] initWithView:self parameters:params];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                                configuration:(UIContextMenuConfiguration *)configuration
        highlightPreviewForItemWithIdentifier:(id<NSCopying>)identifier {
    (void)interaction; (void)configuration; (void)identifier;
    return [self targetedCardPreview];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                                configuration:(UIContextMenuConfiguration *)configuration
        dismissalPreviewForItemWithIdentifier:(id<NSCopying>)identifier {
    (void)interaction; (void)configuration; (void)identifier;
    return [self targetedCardPreview];
}
@end

@interface DmSaveStatesOverlayVC : UIViewController
- (instancetype)initWithOpenedByGamepad:(BOOL)openedByGamepad;
@end

static __weak DmSaveStatesOverlayVC *g_ss_presented_vc;

@implementation DmSaveStatesOverlayVC {
    UIView *_backdrop;
    UIView *_fadeView;
    CAGradientLayer *_fadeGrad;
    UIVisualEffectView *_bannerBg;
    UILabel *_bannerLabel;
    UIView *_actionPillWrap;
    UIVisualEffectView *_actionPill;
    UIButton *_overwriteBtn;
    UIButton *_deleteBtn;
    UIScrollView *_scroll;
    NSMutableArray<DmSaveSlotCard *> *_cards;
    int _busySlot;          // -1 when idle
    NSString *_bannerText;
    BOOL _bannerError;

    // Gamepad navigation & inline Overwrite/Delete pill state
    BOOL _openedByGamepad;
    BOOL _padActive;
    NSTimer *_padTimer;
    uint64_t _prevBtn;
    BOOL _pollReady;
    int _focusIdx;          // -1 = no gamepad focus (touch-only until gamepad used)
    int _actionSlot;        // 0 = action pill closed
    int _actionSel;         // 0 = Overwrite, 1 = Delete
    int _navDir;
    CFTimeInterval _navNextTime;
    CFTimeInterval _aDownTime;
    BOOL _aHoldFired;
}

- (instancetype)init {
    return [self initWithOpenedByGamepad:NO];
}

- (instancetype)initWithOpenedByGamepad:(BOOL)openedByGamepad {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _openedByGamepad = openedByGamepad;
    _busySlot = -1;
    _focusIdx = -1;
    _cards = [NSMutableArray array];
    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    return self;
}

- (void)dealloc {
    [self stopGamepad];
}

- (UIButton *)makePillButtonWithTitle:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:12.0 weight:UIImageSymbolWeightSemibold];
    cfg.image = [UIImage systemImageNamed:symbol withConfiguration:symCfg];
    cfg.title = title;
    cfg.imagePadding = 6.0;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(8.0, 14.0, 8.0, 14.0);
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *inAttrs) {
        NSMutableDictionary *d = [inAttrs mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
        return d;
    };
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    // Tap anywhere on the live game above the floating strip to dismiss (or close action pill)
    _backdrop = [[UIView alloc] initWithFrame:self.view.bounds];
    _backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _backdrop.backgroundColor = [UIColor colorWithWhite:0 alpha:0.001];
    UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleBackdropTap)];
    [_backdrop addGestureRecognizer:dismissTap];
    [self.view addSubview:_backdrop];

    // Subtle bottom fade behind floating rectangles, seamless to physical screen edges
    _fadeView = [[UIView alloc] initWithFrame:CGRectZero];
    _fadeView.userInteractionEnabled = NO;
    _fadeGrad = [CAGradientLayer layer];
    _fadeGrad.colors = @[
        (id)UIColor.clearColor.CGColor,
        (id)[UIColor colorWithWhite:0 alpha:0.45].CGColor,
        (id)[UIColor colorWithWhite:0 alpha:0.80].CGColor,
    ];
    _fadeGrad.startPoint = CGPointMake(0.5, 0.0);
    _fadeGrad.endPoint = CGPointMake(0.5, 1.0);
    [_fadeView.layer addSublayer:_fadeGrad];
    [self.view addSubview:_fadeView];

    // Floating status capsule (shown only while saving or on error)
    _bannerBg = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    _bannerBg.layer.masksToBounds = YES;
    _bannerBg.hidden = YES;
    _bannerLabel = [UILabel new];
    _bannerLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    _bannerLabel.textColor = UIColor.whiteColor;
    [_bannerBg.contentView addSubview:_bannerLabel];
    [self.view addSubview:_bannerBg];

    // Sleek glass inline Overwrite / Delete pill (shown on hold-A or X/Y)
    _actionPillWrap = [[UIView alloc] initWithFrame:CGRectZero];
    _actionPillWrap.backgroundColor = UIColor.clearColor;
    _actionPillWrap.layer.shadowColor = UIColor.blackColor.CGColor;
    _actionPillWrap.layer.shadowOpacity = 0.45f;
    _actionPillWrap.layer.shadowRadius = 12.0;
    _actionPillWrap.layer.shadowOffset = CGSizeMake(0, 4);
    _actionPillWrap.hidden = YES;

    _actionPill = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    _actionPill.layer.masksToBounds = YES;
    [_actionPillWrap addSubview:_actionPill];

    _overwriteBtn = [self makePillButtonWithTitle:@"Overwrite" symbol:@"arrow.triangle.2.circlepath" action:@selector(actionOverwritePressed)];
    _deleteBtn = [self makePillButtonWithTitle:@"Delete" symbol:@"trash" action:@selector(actionDeletePressed)];
    [_actionPill.contentView addSubview:_overwriteBtn];
    [_actionPill.contentView addSubview:_deleteBtn];
    [self.view addSubview:_actionPillWrap];

    // Horizontal strip of floating 16:10 cards
    _scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _scroll.showsHorizontalScrollIndicator = NO;
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.alwaysBounceHorizontal = YES;
    _scroll.clipsToBounds = NO;
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.view addSubview:_scroll];

    [self reloadStrip];
    [self syncActionPillStyles];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self startGamepad];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopGamepad];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutStrip];
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self layoutStrip];
}

- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (BOOL)prefersStatusBarHidden { return YES; }

- (void)handleBackdropTap {
    if (_actionSlot > 0) {
        [self closeActionPillAnimated:YES];
    } else {
        [self dismissSelf];
    }
}

- (void)dismissSelf {
    [self stopGamepad];
    if (g_ss_presented_vc == self) g_ss_presented_vc = nil;
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)startGamepad {
    if (_padActive) return;
    _padActive = YES;
    if (_openedByGamepad && _cards.count > 0 && _focusIdx < 0) {
        _focusIdx = 0;
        [self syncFocusAnimated:NO];
    }
    dm_ss_input_hold(1);
    _pollReady = NO;
    _navDir = 0;
    _aDownTime = 0;
    _aHoldFired = NO;
    [_padTimer invalidate];
    __weak DmSaveStatesOverlayVC *weakSelf = self;
    _padTimer = [NSTimer timerWithTimeInterval:1.0 / 60.0 repeats:YES block:^(NSTimer *t) {
        (void)t;
        [weakSelf pollGamepad];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_padTimer forMode:NSRunLoopCommonModes];
}

- (void)stopGamepad {
    [_padTimer invalidate];
    _padTimer = nil;
    if (_padActive) {
        _padActive = NO;
        dm_ss_input_hold(0);
    }
}

- (void)syncFocusAnimated:(BOOL)animated {
    for (int i = 0; i < (int)_cards.count; i++) {
        BOOL focused = (i == _focusIdx);
        [_cards[i] setGamepadFocused:focused animated:animated];
        if (focused) [_scroll bringSubviewToFront:_cards[i]];
    }
}

- (void)scrollFocusedCardVisibleAnimated:(BOOL)animated {
    if (_focusIdx < 0 || _focusIdx >= (int)_cards.count) return;
    DmSaveSlotCard *c = _cards[_focusIdx];
    CGSize sz = c.bounds.size;
    if (sz.width <= 0 || _scroll.contentSize.width <= 0) return;
    CGRect baseRect = CGRectMake(c.center.x - sz.width * 0.5, c.center.y - sz.height * 0.5, sz.width, sz.height);
    CGFloat minX = MAX(0.0, CGRectGetMinX(baseRect) - 48.0);
    CGFloat maxX = MIN(_scroll.contentSize.width, CGRectGetMaxX(baseRect) + 48.0);
    CGRect target = CGRectMake(minX, 0.0, MAX(1.0, maxX - minX), _scroll.bounds.size.height);
    [_scroll scrollRectToVisible:target animated:animated];
}

- (void)moveFocusBy:(int)delta {
    int count = (int)_cards.count;
    if (count <= 0) return;
    int cur = _focusIdx < 0 ? 0 : _focusIdx;
    int next = cur + delta;
    if (next < 0) next = 0;
    if (next >= count) next = count - 1;
    if (next != _focusIdx) {
        _focusIdx = next;
        [self syncFocusAnimated:YES];
        [self scrollFocusedCardVisibleAnimated:YES];
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    }
}

- (void)syncActionPillStyles {
    UIButtonConfiguration *ow = _overwriteBtn.configuration;
    ow.baseForegroundColor = (_actionSel == 0) ? UIColor.blackColor : UIColor.whiteColor;
    ow.background.backgroundColor = (_actionSel == 0) ? UIColor.whiteColor : [UIColor colorWithWhite:1.0 alpha:0.14];
    _overwriteBtn.configuration = ow;

    UIButtonConfiguration *del = _deleteBtn.configuration;
    del.baseForegroundColor = (_actionSel == 1) ? UIColor.whiteColor : [UIColor colorWithRed:1.0 green:0.42 blue:0.42 alpha:1.0];
    del.background.backgroundColor = (_actionSel == 1)
        ? [UIColor colorWithRed:0.88 green:0.16 blue:0.20 alpha:1.0]
        : [UIColor colorWithWhite:1.0 alpha:0.14];
    _deleteBtn.configuration = del;
}

- (void)openActionPillForSlot:(int)slot {
    _actionSlot = slot;
    _actionSel = 0;
    [self syncActionPillStyles];
    [self layoutTopOverlays];
    _actionPillWrap.hidden = NO;
    _actionPillWrap.alpha = 0.0;
    _actionPillWrap.transform = CGAffineTransformMakeScale(0.94, 0.94);
    [UIView animateWithDuration:0.22
                          delay:0.0
         usingSpringWithDamping:0.85
          initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self->_actionPillWrap.alpha = 1.0;
        self->_actionPillWrap.transform = CGAffineTransformIdentity;
    } completion:nil];
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
}

- (void)closeActionPillAnimated:(BOOL)animated {
    _actionSlot = 0;
    if (!animated) {
        _actionPillWrap.hidden = YES;
        _actionPillWrap.transform = CGAffineTransformIdentity;
        _actionPillWrap.alpha = 1.0;
        [self layoutTopOverlays];
        return;
    }
    [UIView animateWithDuration:0.14
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self->_actionPillWrap.alpha = 0.0;
        self->_actionPillWrap.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(BOOL finished) {
        (void)finished;
        if (self->_actionSlot == 0) {
            self->_actionPillWrap.hidden = YES;
            self->_actionPillWrap.transform = CGAffineTransformIdentity;
            self->_actionPillWrap.alpha = 1.0;
            [self layoutTopOverlays];
        }
    }];
}

- (void)actionOverwritePressed {
    int slot = _actionSlot;
    [self closeActionPillAnimated:YES];
    if (slot > 0) [self saveSlot:slot];
}

- (void)actionDeletePressed {
    int slot = _actionSlot;
    [self closeActionPillAnimated:YES];
    if (slot > 0) [self deleteSlot:slot];
}

- (void)pollGamepad {
    uint64_t b = 0;
    int32_t axes[4] = {0, 0, 0, 0};
    dm_ss_input_peek(&b, axes);

    CFTimeInterval now = CACurrentMediaTime();
    if (!_pollReady) {
        _prevBtn = b;
        _pollReady = YES;
        return;
    }

    uint64_t pressed = b & ~_prevBtn;
    uint64_t released = ~b & _prevBtn;
    _prevBtn = b;

    int count = (int)_cards.count;
    if (count == 0) {
        if (pressed & kBtnB) [self dismissSelf];
        return;
    }

    int32_t lx = axes[0];
    int32_t ly = axes[1];
    int hDir = 0;
    if ((b & kBtnLeft) || lx < -14000) hDir = -1;
    else if ((b & kBtnRight) || lx > 14000) hDir = 1;
    int vDir = 0;
    if ((b & kBtnUp) || ly > 14000) vDir = -1;
    else if ((b & kBtnDown) || ly < -14000) vDir = 1;

    // Inline Overwrite / Delete pill navigation
    if (_actionSlot > 0) {
        int dir = hDir != 0 ? hDir : vDir;
        if (dir != 0) {
            if (dir != _navDir) {
                _navDir = dir;
                _navNextTime = now + 0.30;
                _actionSel = (_actionSel == 0) ? 1 : 0;
                [self syncActionPillStyles];
                [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
            } else if (now >= _navNextTime) {
                _navNextTime = now + 0.16;
                _actionSel = (_actionSel == 0) ? 1 : 0;
                [self syncActionPillStyles];
                [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
            }
        } else {
            _navDir = 0;
        }

        if (pressed & kBtnB) {
            [self closeActionPillAnimated:YES];
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
            return;
        }
        if (pressed & kBtnA) {
            int slot = _actionSlot;
            int choice = _actionSel;
            [self closeActionPillAnimated:YES];
            if (choice == 0) [self saveSlot:slot];
            else [self deleteSlot:slot];
            return;
        }
        return;
    }

    // Strip horizontal navigation (320ms initial delay, 140ms repeat)
    if (hDir != 0) {
        if (_focusIdx < 0) {
            _focusIdx = 0;
            _navDir = hDir;
            _navNextTime = now + 0.32;
            [self syncFocusAnimated:YES];
            [self scrollFocusedCardVisibleAnimated:YES];
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
        } else if (hDir != _navDir) {
            _navDir = hDir;
            _navNextTime = now + 0.32;
            [self moveFocusBy:hDir];
        } else if (now >= _navNextTime) {
            _navNextTime = now + 0.14;
            [self moveFocusBy:hDir];
        }
    } else {
        _navDir = 0;
    }

    if (pressed & kBtnB) {
        [self dismissSelf];
        return;
    }

    // X or Y opens inline Overwrite/Delete pill on the focused occupied card
    if (pressed & (kBtnX | kBtnY)) {
        if (_focusIdx < 0) {
            _focusIdx = 0;
            [self syncFocusAnimated:YES];
            [self scrollFocusedCardVisibleAnimated:YES];
        }
        if (_focusIdx >= 0 && _focusIdx < count && _cards[_focusIdx].info.occupied) {
            [self openActionPillForSlot:_cards[_focusIdx].info.slot];
        }
        return;
    }

    // A: immediate save on "+", or short-press resume / 0.42s hold for Overwrite/Delete on occupied card
    if (pressed & kBtnA) {
        if (_focusIdx < 0) {
            _focusIdx = 0;
            [self syncFocusAnimated:YES];
            [self scrollFocusedCardVisibleAnimated:YES];
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
            return;
        }
        if (_focusIdx < count) {
            dm_ss_slot_info_t info = _cards[_focusIdx].info;
            if (!info.occupied) {
                [self saveSlot:info.slot];
                _aDownTime = 0;
                _aHoldFired = NO;
            } else {
                _aDownTime = now;
                _aHoldFired = NO;
            }
        }
    }

    if (_aDownTime > 0 && !_aHoldFired && (b & kBtnA) && (now - _aDownTime >= 0.42)) {
        _aHoldFired = YES;
        _aDownTime = 0;
        if (_focusIdx >= 0 && _focusIdx < count && _cards[_focusIdx].info.occupied) {
            [self openActionPillForSlot:_cards[_focusIdx].info.slot];
        }
    }

    if (released & kBtnA) {
        if (_aDownTime > 0 && !_aHoldFired) {
            _aDownTime = 0;
            if (_focusIdx >= 0 && _focusIdx < count && _cards[_focusIdx].info.occupied) {
                [self loadSlot:_cards[_focusIdx].info.slot];
            }
        }
        _aDownTime = 0;
        _aHoldFired = NO;
    }
}

static void ss_ios_cb(int slot, int is_load, int ok, const char *msg, void *user) {
    DmSaveStatesOverlayVC *vc = (__bridge_transfer DmSaveStatesOverlayVC *)user;
    NSString *text = msg && *msg ? @(msg) : (ok ? @"Done" : @"Failed");
    dispatch_async(dispatch_get_main_queue(), ^{
        vc->_busySlot = -1;
        if (is_load) {
            if (ok) {
                [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
                [vc dismissSelf];
            } else {
                vc->_bannerText = text;
                vc->_bannerError = YES;
                [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeError];
                [vc reloadStrip];
            }
        } else {
            vc->_bannerText = ok ? nil : text;
            vc->_bannerError = !ok;
            [[UINotificationFeedbackGenerator new] notificationOccurred:ok ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
            [vc reloadStrip];
        }
        (void)slot;
    });
}

- (void)saveSlot:(int)slot {
    if (_busySlot >= 0) return;
    _busySlot = slot;
    _bannerText = @"Saving…";
    _bannerError = NO;
    [self reloadStrip];
    if (!dm_ss_request_save(slot, ss_ios_cb, (__bridge_retained void *)self)) {
        CFRelease((__bridge CFTypeRef)self);
        _busySlot = -1;
        _bannerText = @"Save already in progress";
        _bannerError = YES;
        [self reloadStrip];
    }
}

- (void)loadSlot:(int)slot {
    if (_busySlot >= 0) return;
    _busySlot = slot;
    _bannerText = nil;
    _bannerError = NO;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    [self reloadStrip];
    if (!dm_ss_request_load(slot, ss_ios_cb, (__bridge_retained void *)self)) {
        CFRelease((__bridge CFTypeRef)self);
        _busySlot = -1;
        _bannerText = @"Saved in an earlier session";
        _bannerError = YES;
        [self reloadStrip];
    }
}

- (void)deleteSlot:(int)slot {
    dm_ss_delete_slot(slot);
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    _bannerText = nil;
    _bannerError = NO;
    [self reloadStrip];
}

- (void)reloadStrip {
    for (UIView *v in _cards) [v removeFromSuperview];
    [_cards removeAllObjects];

    dm_ss_slot_info_t raw[DM_SS_MAX_SLOTS + 1];
    int n = dm_ss_list_slots(raw, DM_SS_MAX_SLOTS + 1);

    // Build list: first empty slot (+) first, then occupied slots newest-first
    dm_ss_slot_info_t emptySlot = {0};
    BOOL hasEmpty = NO;
    dm_ss_slot_info_t occ[DM_SS_MAX_SLOTS];
    int nocc = 0;
    for (int i = 1; i < n; i++) {
        if (raw[i].occupied) {
            if (nocc < DM_SS_MAX_SLOTS) occ[nocc++] = raw[i];
        } else if (!hasEmpty) {
            emptySlot = raw[i];
            hasEmpty = YES;
        }
    }
    // Sort occupied slots newest-first
    for (int i = 0; i < nocc; i++) {
        for (int j = i + 1; j < nocc; j++) {
            if (occ[j].timestamp_unix > occ[i].timestamp_unix) {
                dm_ss_slot_info_t tmp = occ[i];
                occ[i] = occ[j];
                occ[j] = tmp;
            }
        }
    }

    __weak DmSaveStatesOverlayVC *weakSelf = self;
    if (hasEmpty) {
        DmSaveSlotCard *c = [[DmSaveSlotCard alloc] initWithInfo:emptySlot frame:CGRectZero busy:(_busySlot == emptySlot.slot)];
        c.onTap = ^(int s) { [weakSelf saveSlot:s]; };
        [_scroll addSubview:c];
        [_cards addObject:c];
    }
    for (int i = 0; i < nocc; i++) {
        dm_ss_slot_info_t info = occ[i];
        DmSaveSlotCard *c = [[DmSaveSlotCard alloc] initWithInfo:info frame:CGRectZero busy:(_busySlot == info.slot)];
        c.onTap = ^(int s) { [weakSelf loadSlot:s]; };
        c.onOverwrite = ^(int s) { [weakSelf saveSlot:s]; };
        c.onDelete = ^(int s) { [weakSelf deleteSlot:s]; };
        [_scroll addSubview:c];
        [_cards addObject:c];
    }

    if (_cards.count == 0) {
        _focusIdx = -1;
    } else if (_focusIdx >= (int)_cards.count) {
        _focusIdx = (int)_cards.count - 1;
    }

    [self layoutStrip];
}

- (void)layoutTopOverlays {
    CGRect b = self.view.bounds;
    if (b.size.width <= 0 || b.size.height <= 0) return;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat padLead = MAX(safe.left, 18.0);
    CGFloat scrollY = CGRectGetMinY(_scroll.frame);

    [_overwriteBtn sizeToFit];
    [_deleteBtn sizeToFit];
    CGSize owSz = _overwriteBtn.bounds.size;
    CGSize delSz = _deleteBtn.bounds.size;
    CGFloat pillH = MAX(owSz.height, delSz.height) + 12.0;
    CGFloat pillW = 6.0 + owSz.width + 8.0 + delSz.width + 6.0;
    CGAffineTransform savedT = _actionPillWrap.transform;
    _actionPillWrap.transform = CGAffineTransformIdentity;
    _actionPillWrap.frame = CGRectMake(padLead, scrollY - 10.0 - pillH, pillW, pillH);
    _actionPill.frame = _actionPillWrap.bounds;
    _actionPill.layer.cornerRadius = pillH * 0.5;
    _actionPillWrap.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:_actionPillWrap.bounds cornerRadius:pillH * 0.5].CGPath;
    _overwriteBtn.frame = CGRectMake(6.0, (pillH - owSz.height) * 0.5, owSz.width, owSz.height);
    _deleteBtn.frame = CGRectMake(6.0 + owSz.width + 8.0, (pillH - delSz.height) * 0.5, delSz.width, delSz.height);
    _actionPillWrap.transform = savedT;

    if (_actionSlot == 0 && _bannerText.length > 0) {
        _bannerBg.hidden = NO;
        _bannerLabel.text = _bannerText;
        _bannerLabel.textColor = _bannerError ? [UIColor colorWithRed:1.0 green:0.45 blue:0.45 alpha:1.0] : UIColor.whiteColor;
        [_bannerLabel sizeToFit];
        CGFloat bw = _bannerLabel.bounds.size.width + 24.0;
        CGFloat bh = _bannerLabel.bounds.size.height + 10.0;
        _bannerBg.frame = CGRectMake(padLead, scrollY - 10.0 - bh, bw, bh);
        _bannerBg.layer.cornerRadius = bh * 0.5;
        _bannerLabel.frame = CGRectMake(12.0, 5.0, _bannerLabel.bounds.size.width, _bannerLabel.bounds.size.height);
    } else {
        _bannerBg.hidden = YES;
    }
}

- (void)layoutStrip {
    CGRect b = self.view.bounds;
    if (b.size.width <= 0 || b.size.height <= 0) return;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    BOOL isWide = b.size.width > 560.0;
    CGFloat cardW = isWide ? 182.0 : 164.0;
    CGFloat cardH = round(cardW * 10.0 / 16.0);
    CGFloat padLead = MAX(safe.left, 18.0);
    CGFloat padTrail = MAX(safe.right, 18.0);
    CGFloat padBot = MAX(safe.bottom, 10.0);
    CGFloat gap = 12.0;

    CGFloat fadeH = cardH + 120.0 + safe.bottom;
    _fadeView.frame = CGRectMake(0, b.size.height - fadeH, b.size.width, fadeH);
    _fadeGrad.frame = _fadeView.bounds;

    CGFloat scrollH = cardH + 20.0;
    CGFloat scrollY = b.size.height - padBot - scrollH;
    _scroll.frame = CGRectMake(0, scrollY, b.size.width, scrollH);

    CGFloat x = padLead;
    for (int i = 0; i < (int)_cards.count; i++) {
        DmSaveSlotCard *c = _cards[i];
        c.transform = CGAffineTransformIdentity;
        c.frame = CGRectMake(x, 10.0, cardW, cardH);
        [c setGamepadFocused:(i == _focusIdx) animated:NO];
        if (i == _focusIdx) [_scroll bringSubviewToFront:c];
        x += cardW + gap;
    }
    if (_cards.count > 0) x -= gap;
    _scroll.contentSize = CGSizeMake(x + padTrail, scrollH);

    [self layoutTopOverlays];
}
@end

static void dm_ss_present(UIViewController *vc, BOOL byGamepad) {
    if (!vc || vc.presentedViewController != nil) return;
    DmSaveStatesOverlayVC *overlay = [[DmSaveStatesOverlayVC alloc] initWithOpenedByGamepad:byGamepad];
    g_ss_presented_vc = overlay;
    [vc presentViewController:overlay animated:YES completion:nil];
}

void dm_savestates_present_vc(void *hostVC, const char *title) {
    (void)title;
    if (!hostVC) return;
    UIViewController *vc = (__bridge UIViewController *)hostVC;
    dispatch_async(dispatch_get_main_queue(), ^{
        dm_ss_present(vc, NO);
    });
}

void dm_savestates_toggle_vc(void *hostVC, const char *title) {
    (void)title;
    if (!hostVC) return;
    UIViewController *vc = (__bridge UIViewController *)hostVC;
    dispatch_async(dispatch_get_main_queue(), ^{
        DmSaveStatesOverlayVC *active = g_ss_presented_vc;
        if (active && active.presentingViewController != nil) {
            [active dismissSelf];
        } else {
            dm_ss_present(vc, YES);
        }
    });
}
