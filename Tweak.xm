#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>

@interface _UIBatteryView : UIView
@property (nonatomic, retain) UILabel *percentageLabel;
@property (nonatomic, copy) UIColor *bodyColor;
@property (nonatomic, copy) UIColor *pinColor;
- (void)setShowsPercentage:(BOOL)showsPercentage;
- (BOOL)showsPercentage;
- (BOOL)_currentlyShowsPercentage;
- (void)_updateBolt;
- (void)_updateLightningBoltAndPercentagePosition;
- (UIColor *)_batteryTextColor;
@end

static const void *kBatteryRealPercentageKey = &kBatteryRealPercentageKey;
static const void *kBatteryNativeBoltDepthKey = &kBatteryNativeBoltDepthKey;
static const void *kBatteryRefreshGuardKey = &kBatteryRefreshGuardKey;

static BOOL BatteryIsInControlCenter(_UIBatteryView *view) {
    UIView *superview = view.superview;
    while (superview) {
        NSString *className = NSStringFromClass([superview class]);
        if ([className containsString:@"CCUI"] || [className containsString:@"ControlCenter"] || [className containsString:@"BatteryModule"]) {
            return YES;
        }
        superview = superview.superview;
    }
    return NO;
}

static void BatteryHideLightningBolt(_UIBatteryView *view) {
    if (!view || BatteryIsInControlCenter(view)) return;

    NSArray *boltPropNames = @[@"boltView", @"boltImageView", @"lightningBoltView", @"lightningBoltImageView"];
    for (NSString *propName in boltPropNames) {
        SEL sel = NSSelectorFromString(propName);
        if ([view respondsToSelector:sel]) {
            id obj = ((id (*)(id, SEL))objc_msgSend)(view, sel);
            if ([obj isKindOfClass:[UIView class]]) {
                UIView *boltView = (UIView *)obj;
                boltView.hidden = YES;
                boltView.alpha = 0.0;
            } else if ([obj isKindOfClass:[CALayer class]]) {
                CALayer *boltLayer = (CALayer *)obj;
                boltLayer.hidden = YES;
                boltLayer.opacity = 0.0;
            }
        }
    }

    for (UIView *subview in view.subviews) {
        NSString *subClass = NSStringFromClass([subview class]);
        if ([subClass containsString:@"Bolt"] || [subClass containsString:@"Lightning"]) {
            subview.hidden = YES;
            subview.alpha = 0.0;
        }
    }

    for (CALayer *sublayer in view.layer.sublayers) {
        NSString *layerName = sublayer.name ?: @"";
        NSString *layerClass = NSStringFromClass([sublayer class]);
        if ([layerName containsString:@"Bolt"] || [layerName containsString:@"bolt"] ||
            [layerName containsString:@"Lightning"] || [layerName containsString:@"lightning"] ||
            [layerClass containsString:@"Bolt"] || [layerClass containsString:@"Lightning"]) {
            sublayer.hidden = YES;
            sublayer.opacity = 0.0;
        }
    }
}

static Ivar gBatteryShowsPercentageIvar = NULL;
static BOOL gBatteryLookedUpShowsPercentageIvar = NO;

static Ivar BatteryShowsPercentageIvar(void) {
    if (gBatteryLookedUpShowsPercentageIvar) return gBatteryShowsPercentageIvar;
    gBatteryLookedUpShowsPercentageIvar = YES;
    Class cls = objc_getClass("_UIBatteryView");
    if (!cls) return NULL;
    gBatteryShowsPercentageIvar = class_getInstanceVariable(cls, "_showsPercentage");
    if (!gBatteryShowsPercentageIvar) {
        gBatteryShowsPercentageIvar = class_getInstanceVariable(cls, "showsPercentage");
    }
    return gBatteryShowsPercentageIvar;
}

static BOOL BatteryReadRawPercentage(_UIBatteryView *view, BOOL *value) {
    Ivar ivar = view ? BatteryShowsPercentageIvar() : NULL;
    if (!ivar) return NO;
    const char *type = ivar_getTypeEncoding(ivar);
    uint8_t *bytes = (uint8_t *)(__bridge void *)view + ivar_getOffset(ivar);
    if (!type || !bytes) return NO;
    BOOL raw = NO;
    switch (type[0]) {
        case 'B': raw = *(BOOL *)bytes; break;
        case 'c': raw = (*(signed char *)bytes != 0); break;
        case 'C': raw = (*(unsigned char *)bytes != 0); break;
        default: return NO;
    }
    if (value) *value = raw;
    return YES;
}

static BOOL BatteryWriteRawPercentage(_UIBatteryView *view, BOOL value) {
    Ivar ivar = view ? BatteryShowsPercentageIvar() : NULL;
    if (!ivar) return NO;
    const char *type = ivar_getTypeEncoding(ivar);
    uint8_t *bytes = (uint8_t *)(__bridge void *)view + ivar_getOffset(ivar);
    if (!type || !bytes) return NO;
    switch (type[0]) {
        case 'B': *(BOOL *)bytes = value; return YES;
        case 'c': *(signed char *)bytes = value ? 1 : 0; return YES;
        case 'C': *(unsigned char *)bytes = value ? 1 : 0; return YES;
        default: return NO;
    }
}

static void BatteryStoreRealPercentage(_UIBatteryView *view, BOOL value) {
    if (view) {
        objc_setAssociatedObject(view, kBatteryRealPercentageKey, @(value), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL BatteryReadRealPercentage(_UIBatteryView *view, BOOL *known) {
    if (known) *known = NO;
    if (!view) return NO;
    NSNumber *stored = objc_getAssociatedObject(view, kBatteryRealPercentageKey);
    if (stored) {
        if (known) *known = YES;
        return stored.boolValue;
    }
    BOOL raw = NO;
    if (!BatteryReadRawPercentage(view, &raw)) return NO;
    BatteryStoreRealPercentage(view, raw);
    if (known) *known = YES;
    return raw;
}

static BOOL BatteryRealPercentageIsOff(_UIBatteryView *view) {
    if (BatteryIsInControlCenter(view)) return NO;
    BOOL known = NO;
    return !BatteryReadRealPercentage(view, &known) && known;
}

static NSInteger BatteryNativeBoltDepth(_UIBatteryView *view) {
    NSNumber *depth = view ? objc_getAssociatedObject(view, kBatteryNativeBoltDepthKey) : nil;
    return depth.integerValue;
}

static void BatteryPushNativeBoltScope(_UIBatteryView *view) {
    NSInteger depth = BatteryNativeBoltDepth(view) + 1;
    objc_setAssociatedObject(view, kBatteryNativeBoltDepthKey, @(depth), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void BatteryPopNativeBoltScope(_UIBatteryView *view) {
    NSInteger depth = BatteryNativeBoltDepth(view);
    if (depth <= 1) {
        objc_setAssociatedObject(view, kBatteryNativeBoltDepthKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        objc_setAssociatedObject(view, kBatteryNativeBoltDepthKey, @(depth - 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL BatteryInNativeBoltScope(_UIBatteryView *view) {
    return BatteryNativeBoltDepth(view) > 0;
}

static void BatterySetPercentageLabelVisible(_UIBatteryView *view, BOOL visible) {
    UILabel *label = view.percentageLabel;
    if (!label) return;
    label.hidden = !visible;
    label.alpha = visible ? 1.0 : 0.0;
}

static void BatteryRefreshNativeBolt(_UIBatteryView *view) {
    if (!view || BatteryIsInControlCenter(view) || !BatteryRealPercentageIsOff(view)) return;
    if ([objc_getAssociatedObject(view, kBatteryRefreshGuardKey) boolValue]) return;
    objc_setAssociatedObject(view, kBatteryRefreshGuardKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        if ([view respondsToSelector:@selector(_updateBolt)]) [view _updateBolt];
        if ([view respondsToSelector:@selector(_updateLightningBoltAndPercentagePosition)]) {
            [view _updateLightningBoltAndPercentagePosition];
        }
        BatterySetPercentageLabelVisible(view, NO);
        BatteryHideLightningBolt(view);
    } @finally {
        objc_setAssociatedObject(view, kBatteryRefreshGuardKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

%group BatteryHooks
%hook _UIBatteryView

- (UIColor *)_batteryTextColor {
    if (!BatteryIsInControlCenter(self) && BatteryRealPercentageIsOff(self)) {
        UIColor *customColor = self.bodyColor;
        if (!customColor || CGColorGetAlpha(customColor.CGColor) <= 0.01) customColor = self.pinColor;
        if (customColor && CGColorGetAlpha(customColor.CGColor) > 0.01) {
            return [customColor colorWithAlphaComponent:1.0];
        }
        if (self.tintColor && CGColorGetAlpha(self.tintColor.CGColor) > 0.01) {
            return self.tintColor;
        }
    }
    return %orig;
}

- (void)setShowsPercentage:(BOOL)showsPercentage {
    if (BatteryIsInControlCenter(self)) {
        %orig(showsPercentage);
        return;
    }
    BatteryStoreRealPercentage(self, showsPercentage);
    if (showsPercentage) {
        BatteryWriteRawPercentage(self, YES);
        %orig(YES);
        return;
    }
    %orig(YES);
    BatterySetPercentageLabelVisible(self, NO);
    BatteryRefreshNativeBolt(self);
}

- (void)_updateBolt {
    if (BatteryIsInControlCenter(self) || !BatteryRealPercentageIsOff(self)) {
        %orig;
        return;
    }
    BOOL savedRaw = YES;
    BOOL hasRaw = BatteryReadRawPercentage(self, &savedRaw);
    BatteryPushNativeBoltScope(self);
    if (hasRaw) BatteryWriteRawPercentage(self, NO);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    %orig;
    [CATransaction commit];
    if (hasRaw) BatteryWriteRawPercentage(self, savedRaw);
    BatteryPopNativeBoltScope(self);
    BatterySetPercentageLabelVisible(self, NO);
    BatteryHideLightningBolt(self);
}

- (void)_updateLightningBoltAndPercentagePosition {
    if (BatteryIsInControlCenter(self) || !BatteryRealPercentageIsOff(self)) {
        %orig;
        return;
    }
    BOOL savedRaw = YES;
    BOOL hasRaw = BatteryReadRawPercentage(self, &savedRaw);
    BatteryPushNativeBoltScope(self);
    if (hasRaw) BatteryWriteRawPercentage(self, NO);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    %orig;
    [CATransaction commit];
    if (hasRaw) BatteryWriteRawPercentage(self, savedRaw);
    BatteryPopNativeBoltScope(self);
    BatterySetPercentageLabelVisible(self, NO);
    BatteryHideLightningBolt(self);
}

- (void)layoutSubviews {
    %orig;
    if (BatteryIsInControlCenter(self)) return;
    BOOL known = NO;
    BOOL showsPercentage = BatteryReadRealPercentage(self, &known);
    if (!known) return;
    if (showsPercentage) {
        return;
    }
    BOOL raw = NO;
    if (BatteryReadRawPercentage(self, &raw) && !raw) {
        [self setShowsPercentage:NO];
        return;
    }
    BatterySetPercentageLabelVisible(self, NO);
    BatteryRefreshNativeBolt(self);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    %orig;
    if (BatteryIsInControlCenter(self) || !BatteryRealPercentageIsOff(self)) return;
    BatterySetPercentageLabelVisible(self, NO);
    BatteryRefreshNativeBolt(self);
}

%end
%end

%group BatteryShowsPercentageGetterHook
%hook _UIBatteryView
- (BOOL)showsPercentage {
    if (!BatteryIsInControlCenter(self) && BatteryInNativeBoltScope(self) && BatteryRealPercentageIsOff(self)) return NO;
    return %orig;
}
%end
%end

%group BatteryCurrentlyShowsPercentageGetterHook
%hook _UIBatteryView
- (BOOL)_currentlyShowsPercentage {
    if (!BatteryIsInControlCenter(self) && BatteryInNativeBoltScope(self) && BatteryRealPercentageIsOff(self)) return NO;
    return %orig;
}
%end
%end

static void InstallBatteryHooksIfAvailable(void) {
    Class cls = objc_getClass("_UIBatteryView");
    if (!cls) return;
    %init(BatteryHooks);
    if (class_getInstanceMethod(cls, @selector(showsPercentage))) {
        %init(BatteryShowsPercentageGetterHook);
    }
    if (class_getInstanceMethod(cls, @selector(_currentlyShowsPercentage))) {
        %init(BatteryCurrentlyShowsPercentageGetterHook);
    }
}

%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        InstallBatteryHooksIfAvailable();
    });
}
