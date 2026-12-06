// Minimal floating Save States strip over the live game (iOS, iPadOS & iPhone Duo).
// Floats along the bottom of the screen so the live game remains unobstructed above it:
// tap a screenshot to resume, tap + to save, press and hold a screenshot to overwrite or delete,
// or tap the game above to dismiss.
#import "DmSaveStatesOverlay.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include "hle_savestate.h"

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
@property (nonatomic, copy) void (^onTap)(int slot);
@property (nonatomic, copy) void (^onOverwrite)(int slot);
@property (nonatomic, copy) void (^onDelete)(int slot);
- (instancetype)initWithInfo:(dm_ss_slot_info_t)info frame:(CGRect)frame busy:(BOOL)busy;
@end

@implementation DmSaveSlotCard {
    UIView *_clip;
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
        UIImageView *plus = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"plus" withConfiguration:cfg]];
        plus.tintColor = [UIColor colorWithWhite:1 alpha:0.72];
        plus.contentMode = UIViewContentModeCenter;
        plus.frame = _clip.bounds;
        plus.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_clip addSubview:plus];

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
@end

@implementation DmSaveStatesOverlayVC {
    UIView *_backdrop;
    UIView *_fadeView;
    CAGradientLayer *_fadeGrad;
    UIVisualEffectView *_bannerBg;
    UILabel *_bannerLabel;
    UIScrollView *_scroll;
    NSMutableArray<DmSaveSlotCard *> *_cards;
    int _busySlot;          // -1 when idle
    NSString *_bannerText;
    BOOL _bannerError;
}

- (instancetype)init {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _busySlot = -1;
    _cards = [NSMutableArray array];
    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    // Tap anywhere on the live game above the floating strip to dismiss
    _backdrop = [[UIView alloc] initWithFrame:self.view.bounds];
    _backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _backdrop.backgroundColor = [UIColor colorWithWhite:0 alpha:0.001];
    UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissSelf)];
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

    // Horizontal strip of floating 16:10 cards
    _scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _scroll.showsHorizontalScrollIndicator = NO;
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.alwaysBounceHorizontal = YES;
    _scroll.clipsToBounds = NO;
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.view addSubview:_scroll];

    [self reloadStrip];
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

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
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

    [self layoutStrip];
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
    CGFloat padBot = MAX(safe.bottom, 14.0);
    CGFloat gap = 12.0;

    CGFloat fadeH = cardH + 120.0 + safe.bottom;
    _fadeView.frame = CGRectMake(0, b.size.height - fadeH, b.size.width, fadeH);
    _fadeGrad.frame = _fadeView.bounds;

    CGFloat scrollH = cardH + 12.0;
    CGFloat scrollY = b.size.height - padBot - scrollH;
    _scroll.frame = CGRectMake(0, scrollY, b.size.width, scrollH);

    CGFloat x = padLead;
    for (DmSaveSlotCard *c in _cards) {
        c.frame = CGRectMake(x, 6.0, cardW, cardH);
        x += cardW + gap;
    }
    if (_cards.count > 0) x -= gap;
    _scroll.contentSize = CGSizeMake(x + padTrail, scrollH);

    if (_bannerText.length > 0) {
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
@end

void dm_savestates_present_vc(void *hostVC, const char *title) {
    (void)title;
    if (!hostVC) return;
    UIViewController *vc = (__bridge UIViewController *)hostVC;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (vc.presentedViewController != nil) return;
        DmSaveStatesOverlayVC *overlay = [DmSaveStatesOverlayVC new];
        [vc presentViewController:overlay animated:YES completion:nil];
    });
}
