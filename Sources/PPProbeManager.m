#import "PPProbeManager.h"
#import "PPStrokeEngine.h"
#import "PPAIGenerator.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <PhotosUI/PhotosUI.h>
#import <math.h>

static const NSInteger kPPProbeButtonTag = 987654;

static NSString * const kPPPrefStyleKey = @"PalettaAI_DrawStyle_v20";
static NSString * const kPPPrefSpeedKey = @"PalettaAI_DrawSpeed_v20";
static NSString * const kPPPrefSizeKey  = @"PalettaAI_DrawSize_v20";

typedef NS_ENUM(NSInteger, PPDrawSpeed) {
    PPDrawSpeedSlow = 0,      // 3 pts/tick
    PPDrawSpeedNormal = 1,    // 6 pts/tick
    PPDrawSpeedFast = 2,      // 14 pts/tick
    PPDrawSpeedLightning = 3  // 28 pts/tick
};

typedef NS_ENUM(NSInteger, PPDrawSize) {
    PPDrawSizeSmall = 0,      // 66%
    PPDrawSizeMedium = 1,     // 86%
    PPDrawSizeLarge = 2       // 94%
};

@interface PPFloatingWindow : UIWindow
@property (nonatomic, weak) UIView *floatingButton;
@property (nonatomic, weak) UIView *statusBarView;
@end

@implementation PPFloatingWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (self.rootViewController.presentedViewController != nil) {
        return hit;
    }
    if (self.floatingButton && !self.floatingButton.hidden &&
        (hit == self.floatingButton || [hit isDescendantOfView:self.floatingButton])) {
        return hit;
    }
    if (self.statusBarView && !self.statusBarView.hidden &&
        (hit == self.statusBarView || [hit isDescendantOfView:self.statusBarView])) {
        return hit;
    }
    return nil;
}

@end

@interface PPProbeManager () <PHPickerViewControllerDelegate>
@property (nonatomic, strong) PPFloatingWindow *floatingWindow;
@property (nonatomic, weak) UIButton *floatingButton;
@property (nonatomic, weak) UIView *touchIndicatorView;

@property (nonatomic, weak) UIView *statusBarView;
@property (nonatomic, weak) UILabel *statusLabel;
@property (nonatomic, weak) UIButton *pauseButton;
@property (nonatomic, weak) UIButton *stopButton;

@property (nonatomic, weak) UIView *capturedCanvasView;
@property (nonatomic, weak) UIWindow *capturedWindow;
@property (nonatomic, weak) UISlider *cachedSizeSlider;
@property (nonatomic, weak) UISlider *cachedOpacitySlider;
@property (nonatomic, strong) NSMutableArray<NSString *> *logs;

@property (nonatomic, assign) PPDrawStyle drawStyle;
@property (nonatomic, assign) PPDrawSpeed drawSpeed;
@property (nonatomic, assign) PPDrawSize drawSize;

@property (nonatomic, assign) BOOL isDrawing;
@property (nonatomic, assign) BOOL isPaused;
@property (nonatomic, strong) NSTimer *strokeTimer;
@property (nonatomic, strong) NSArray<PPStroke *> *allStrokes;
@property (nonatomic, assign) NSInteger currentStrokeIdx;
@property (nonatomic, assign) NSInteger currentPointIdx;
@property (nonatomic, assign) NSInteger penLiftCooldown;
@property (nonatomic, strong) UITouch *activeSyntheticTouch;
@property (nonatomic, assign) BOOL touchIsDown;

// Cached applied brush parameters to avoid redundant slider/color updates
@property (nonatomic, strong) UIColor *lastAppliedColor;
@property (nonatomic, assign) CGFloat lastAppliedSizePx;
@property (nonatomic, assign) CGFloat lastAppliedOpacity;
@end

@implementation PPProbeManager

+ (instancetype)sharedManager {
    static PPProbeManager *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[PPProbeManager alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _logs = [NSMutableArray array];
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        _drawStyle = [ud objectForKey:kPPPrefStyleKey] ? [ud integerForKey:kPPPrefStyleKey] : PPDrawStyleColor1to1;
        _drawSpeed = [ud objectForKey:kPPPrefSpeedKey] ? [ud integerForKey:kPPPrefSpeedKey] : PPDrawSpeedFast;
        _drawSize  = [ud objectForKey:kPPPrefSizeKey]  ? [ud integerForKey:kPPPrefSizeKey]  : PPDrawSizeMedium;
        _lastAppliedSizePx = -1.0;
        _lastAppliedOpacity = -1.0;
        [self appendLog:@"PalettaAI v2.0.1 全自动彩色 1:1 还原版 已注入"];
    }
    return self;
}

- (void)appendLog:(NSString *)line {
    if (!line) return;
    if (self.logs.count > 200) {
        [self.logs removeObjectAtIndex:0];
    }
    [self.logs addObject:line];
    NSLog(@"[PalettaAI] %@", line);
}

#pragma mark - Window, Canvas & Native Controls Discovery

- (UIWindowScene *)activeWindowScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

- (UIWindow *)palettaMainWindow {
    UIWindowScene *ws = [self activeWindowScene];
    NSArray<UIWindow *> *windows = ws ? ws.windows : [UIApplication sharedApplication].windows;

    for (UIWindow *w in windows) {
        if ([w isKindOfClass:[PPFloatingWindow class]]) continue;
        if (w.isKeyWindow && !w.hidden && w.windowLevel == UIWindowLevelNormal) return w;
    }
    for (UIWindow *w in windows) {
        if ([w isKindOfClass:[PPFloatingWindow class]]) continue;
        if (!w.hidden && w.windowLevel == UIWindowLevelNormal) return w;
    }
    for (UIWindow *w in windows) {
        if ([w isKindOfClass:[PPFloatingWindow class]]) continue;
        if (!w.hidden) return w;
    }
    return nil;
}

- (UIView *)findViewOfClassNameContaining:(NSString *)substr inView:(UIView *)root {
    if (!root) return nil;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    while (q.count > 0) {
        UIView *cur = q.firstObject;
        [q removeObjectAtIndex:0];
        if ([NSStringFromClass([cur class]) containsString:substr]) return cur;
        for (UIView *sub in cur.subviews) [q addObject:sub];
    }
    return nil;
}

- (UIView *)findActiveCanvasView {
    Class canvasCls = NSClassFromString(@"CALCanvasView");
    if (self.capturedCanvasView && self.capturedCanvasView.window != nil && !self.capturedCanvasView.hidden) {
        if (!canvasCls || [self.capturedCanvasView isKindOfClass:canvasCls]) {
            return self.capturedCanvasView;
        }
    }
    UIWindow *win = [self palettaMainWindow];
    if (!win) return nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:win];
    while (queue.count > 0) {
        UIView *cur = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (cur.hidden || cur.alpha < 0.01) continue;
        if (canvasCls && [cur isKindOfClass:canvasCls]) {
            self.capturedCanvasView = cur;
            self.capturedWindow = win;
            return cur;
        }
        for (UIView *sub in cur.subviews) [queue addObject:sub];
    }
    return nil;
}

- (void)cacheNativeSliders {
    UIWindow *win = [self palettaMainWindow];
    if (!win) return;
    SEL sliderSel = NSSelectorFromString(@"slider");

    UIView *sizeBox = [self findViewOfClassNameContaining:@"CALProCanvasBrushSizeSlider" inView:win];
    if (sizeBox && [sizeBox respondsToSelector:sliderSel]) {
        id s = ((id (*)(id, SEL))objc_msgSend)(sizeBox, sliderSel);
        if ([s isKindOfClass:[UISlider class]]) self.cachedSizeSlider = (UISlider *)s;
    }
    UIView *opacBox = [self findViewOfClassNameContaining:@"CALProCanvasBrushOpacitySlider" inView:win];
    if (opacBox && [opacBox respondsToSelector:sliderSel]) {
        id s = ((id (*)(id, SEL))objc_msgSend)(opacBox, sliderSel);
        if ([s isKindOfClass:[UISlider class]]) self.cachedOpacitySlider = (UISlider *)s;
    }
}

#pragma mark - Automatic Color, Size & Opacity Control

- (void)applyBrushColor:(UIColor *)color {
    if (!color) return;
    if (self.lastAppliedColor && [self.lastAppliedColor isEqual:color]) return;

    @try {
        Class mangaCls = NSClassFromString(@"CALMangaManager");
        SEL sharedSel = NSSelectorFromString(@"sharedInstance");
        if (mangaCls && [mangaCls respondsToSelector:sharedSel]) {
            id mgr = ((id (*)(id, SEL))objc_msgSend)(mangaCls, sharedSel);
            SEL setColorSel = NSSelectorFromString(@"setColor:");
            if (mgr && [mgr respondsToSelector:setColorSel]) {
                Method m = class_getInstanceMethod([mgr class], setColorSel);
                char argType[32] = {0};
                if (m) method_getArgumentType(m, 2, argType, sizeof(argType));
                static BOOL loggedType = NO;
                if (!loggedType) {
                    loggedType = YES;
                    [self appendLog:[NSString stringWithFormat:@"CALMangaManager setColor: 参数类型编码 = %s", argType]];
                }
                if (argType[0] == '@') {
                    ((void (*)(id, SEL, id))objc_msgSend)(mgr, setColorSel, color);
                } else {
                    CGFloat r = 0, g = 0, b = 0, a = 1;
                    [color getRed:&r green:&g blue:&b alpha:&a];
                    uint32_t ri = (uint32_t)lround(MAX(0.0, MIN(1.0, r)) * 255.0);
                    uint32_t gi = (uint32_t)lround(MAX(0.0, MIN(1.0, g)) * 255.0);
                    uint32_t bi = (uint32_t)lround(MAX(0.0, MIN(1.0, b)) * 255.0);
                    uint32_t packed = (ri << 16) | (gi << 8) | bi;
                    ((void (*)(id, SEL, uint32_t))objc_msgSend)(mgr, setColorSel, packed);
                }
                self.lastAppliedColor = color;
            }
        }
    } @catch (NSException *ex) {
        [self appendLog:[NSString stringWithFormat:@"自动换色异常: %@", ex.reason]];
    }
}

- (void)applyBrushSizePx:(CGFloat)sizePx {
    if (fabs(sizePx - self.lastAppliedSizePx) < 0.25) return;
    if (!self.cachedSizeSlider || self.cachedSizeSlider.window == nil) {
        [self cacheNativeSliders];
    }
    UISlider *s = self.cachedSizeSlider;
    if (!s) return;

    // Calibrated inverse curve for MediBang Paletta brush size slider (0.0=1px, 0.30=18.1px, 1.0=1000px)
    CGFloat clamped = MAX(1.0, MIN(1000.0, sizePx));
    float normalized = powf((float)((clamped - 1.0) / 999.0), 0.2994f);
    float val = s.minimumValue + (s.maximumValue - s.minimumValue) * MAX(0.0f, MIN(1.0f, normalized));
    [s setValue:val animated:NO];
    [s sendActionsForControlEvents:UIControlEventValueChanged];
    self.lastAppliedSizePx = sizePx;
}

- (void)applyBrushOpacity:(CGFloat)opacity {
    if (fabs(opacity - self.lastAppliedOpacity) < 0.03) return;
    if (!self.cachedOpacitySlider || self.cachedOpacitySlider.window == nil) {
        [self cacheNativeSliders];
    }
    UISlider *s = self.cachedOpacitySlider;
    if (!s) return;

    float val = s.minimumValue + (s.maximumValue - s.minimumValue) * (float)MAX(0.05, MIN(1.0, opacity));
    [s setValue:val animated:NO];
    [s sendActionsForControlEvents:UIControlEventValueChanged];
    self.lastAppliedOpacity = opacity;
}

- (void)testAutoColorSwitch {
    if (![self findActiveCanvasView]) {
        [self showSimpleAlert:@"请先进入画布" message:@"请先打开画布页再测试自动换色。"];
        return;
    }
    self.lastAppliedColor = nil;
    [self applyBrushColor:[UIColor colorWithRed:0.95 green:0.15 blue:0.20 alpha:1.0]];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self applyBrushColor:[UIColor colorWithRed:0.12 green:0.55 blue:0.98 alpha:1.0]];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self applyBrushColor:[UIColor colorWithRed:0.15 green:0.80 blue:0.35 alpha:1.0]];
    });
    [self showSimpleAlert:@"已触发自动换色测试" message:@"请观察底部色块是否依次自动变成 红 → 蓝 → 绿！"];
}

- (void)handleObservedTouch:(UITouch *)touch inWindow:(UIWindow *)window {
    if (self.isDrawing) return;
    if (!window || [window isKindOfClass:[PPFloatingWindow class]]) return;
    if (touch.phase != UITouchPhaseBegan) return;
    UIView *v = touch.view;
    if (!v) return;
    Class canvasCls = NSClassFromString(@"CALCanvasView");
    if (canvasCls && [v isKindOfClass:canvasCls]) {
        self.capturedCanvasView = v;
        self.capturedWindow = window;
    }
}

#pragma mark - Floating Overlay UI

- (void)installOverlayIfNeeded {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.floatingWindow) {
            self.floatingWindow.hidden = NO;
            self.floatingWindow.windowLevel = UIWindowLevelAlert + 50;
            return;
        }

        UIWindowScene *ws = [self activeWindowScene];
        PPFloatingWindow *fw = ws
            ? [[PPFloatingWindow alloc] initWithWindowScene:ws]
            : [[PPFloatingWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        fw.windowLevel = UIWindowLevelAlert + 50;
        fw.backgroundColor = [UIColor clearColor];

        UIViewController *vc = [[UIViewController alloc] init];
        vc.view.backgroundColor = [UIColor clearColor];
        fw.rootViewController = vc;

        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = kPPProbeButtonTag;
        btn.frame = CGRectMake(16, 180, 56, 36);
        btn.backgroundColor = [[UIColor systemIndigoColor] colorWithAlphaComponent:0.92];
        [btn setTitle:@"AI画" forState:UIControlStateNormal];
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
        btn.layer.cornerRadius = 18;
        btn.layer.shadowColor = [UIColor blackColor].CGColor;
        btn.layer.shadowOpacity = 0.28;
        btn.layer.shadowRadius = 4;
        btn.layer.shadowOffset = CGSizeMake(0, 2);

        [btn addTarget:self action:@selector(probeButtonTapped) forControlEvents:UIControlEventTouchUpInside];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [btn addGestureRecognizer:pan];
        [vc.view addSubview:btn];

        CGFloat screenW = fw.bounds.size.width;
        CGFloat barW = MIN(316, screenW - 32);
        UIView *bar = [[UIView alloc] initWithFrame:CGRectMake((screenW - barW) * 0.5, 58, barW, 40)];
        bar.backgroundColor = [UIColor colorWithRed:0.10 green:0.10 blue:0.14 alpha:0.92];
        bar.layer.cornerRadius = 20;
        bar.layer.shadowColor = [UIColor blackColor].CGColor;
        bar.layer.shadowOpacity = 0.3;
        bar.layer.shadowRadius = 6;
        bar.layer.shadowOffset = CGSizeMake(0, 2);
        bar.hidden = YES;

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(14, 0, barW - 122, 40)];
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
        lbl.text = @"准备中...";
        [bar addSubview:lbl];

        UIButton *pauseBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        pauseBtn.frame = CGRectMake(barW - 104, 6, 46, 28);
        pauseBtn.backgroundColor = [[UIColor systemOrangeColor] colorWithAlphaComponent:0.9];
        pauseBtn.layer.cornerRadius = 14;
        [pauseBtn setTitle:@"暂停" forState:UIControlStateNormal];
        [pauseBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        pauseBtn.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
        [pauseBtn addTarget:self action:@selector(togglePauseTapped) forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:pauseBtn];

        UIButton *stopBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        stopBtn.frame = CGRectMake(barW - 52, 6, 44, 28);
        stopBtn.backgroundColor = [[UIColor systemRedColor] colorWithAlphaComponent:0.9];
        stopBtn.layer.cornerRadius = 14;
        [stopBtn setTitle:@"停止" forState:UIControlStateNormal];
        [stopBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        stopBtn.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
        [stopBtn addTarget:self action:@selector(stopDrawingTapped) forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:stopBtn];

        [vc.view addSubview:bar];

        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
        dot.backgroundColor = [UIColor systemRedColor];
        dot.layer.cornerRadius = 5;
        dot.layer.borderColor = [UIColor whiteColor].CGColor;
        dot.layer.borderWidth = 1.5;
        dot.userInteractionEnabled = NO;
        dot.hidden = YES;
        [vc.view addSubview:dot];

        fw.floatingButton = btn;
        fw.statusBarView = bar;
        fw.hidden = NO;

        self.floatingWindow = fw;
        self.floatingButton = btn;
        self.statusBarView = bar;
        self.statusLabel = lbl;
        self.pauseButton = pauseBtn;
        self.stopButton = stopBtn;
        self.touchIndicatorView = dot;
    });
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *v = pan.view;
    if (!v || !v.superview) return;
    CGPoint trans = [pan translationInView:v.superview];
    CGPoint next = CGPointMake(v.center.x + trans.x, v.center.y + trans.y);
    CGRect bounds = v.superview.bounds;
    next.x = MAX(28, MIN(bounds.size.width - 28, next.x));
    next.y = MAX(60, MIN(bounds.size.height - 60, next.y));
    v.center = next;
    [pan setTranslation:CGPointZero inView:v.superview];
}

- (void)showStatusText:(NSString *)text showControls:(BOOL)showControls {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.statusBarView.hidden = NO;
        self.statusLabel.text = text;
        self.pauseButton.hidden = !showControls;
        self.stopButton.hidden = !showControls;
    });
}

- (void)hideStatusBar {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.statusBarView.hidden = YES;
        self.touchIndicatorView.hidden = YES;
    });
}

#pragma mark - Synthetic Touch Dispatch

- (UITouch *)createSyntheticTouchAtWindowPoint:(CGPoint)pt inView:(UIView *)view window:(UIWindow *)window phase:(UITouchPhase)phase {
    UITouch *touch = [[UITouch alloc] init];
    NSTimeInterval now = CACurrentMediaTime();

    @try {
        SEL setWin = NSSelectorFromString(@"_setWindow:");
        if ([touch respondsToSelector:setWin]) ((void (*)(id, SEL, id))objc_msgSend)(touch, setWin, window);
        else [touch setValue:window forKey:@"window"];

        SEL setView = NSSelectorFromString(@"_setView:");
        if ([touch respondsToSelector:setView]) ((void (*)(id, SEL, id))objc_msgSend)(touch, setView, view);
        else [touch setValue:view forKey:@"view"];

        SEL setTap = NSSelectorFromString(@"_setTapCount:");
        if ([touch respondsToSelector:setTap]) ((void (*)(id, SEL, NSUInteger))objc_msgSend)(touch, setTap, 1);

        SEL setFirst = NSSelectorFromString(@"_setIsFirstTouchForView:");
        if ([touch respondsToSelector:setFirst]) ((void (*)(id, SEL, BOOL))objc_msgSend)(touch, setFirst, YES);

        SEL setRadius = NSSelectorFromString(@"_setMajorRadius:");
        if ([touch respondsToSelector:setRadius]) ((void (*)(id, SEL, CGFloat))objc_msgSend)(touch, setRadius, 8.0);

        SEL setPhase = NSSelectorFromString(@"_setPhase:");
        if ([touch respondsToSelector:setPhase]) ((void (*)(id, SEL, UITouchPhase))objc_msgSend)(touch, setPhase, phase);

        SEL setTs = NSSelectorFromString(@"_setTimestamp:");
        if ([touch respondsToSelector:setTs]) ((void (*)(id, SEL, NSTimeInterval))objc_msgSend)(touch, setTs, now);

        SEL setLoc = NSSelectorFromString(@"_setLocationInWindow:resetPrevious:");
        if ([touch respondsToSelector:setLoc]) ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(touch, setLoc, pt, (phase == UITouchPhaseBegan));
    } @catch (NSException *ex) {
        [self appendLog:[NSString stringWithFormat:@"构造 UITouch 异常: %@", ex.reason]];
    }
    return touch;
}

- (void)updateSyntheticTouch:(UITouch *)touch toWindowPoint:(CGPoint)pt phase:(UITouchPhase)phase {
    NSTimeInterval now = CACurrentMediaTime();
    @try {
        SEL setPhase = NSSelectorFromString(@"_setPhase:");
        if ([touch respondsToSelector:setPhase]) ((void (*)(id, SEL, UITouchPhase))objc_msgSend)(touch, setPhase, phase);
        SEL setTs = NSSelectorFromString(@"_setTimestamp:");
        if ([touch respondsToSelector:setTs]) ((void (*)(id, SEL, NSTimeInterval))objc_msgSend)(touch, setTs, now);
        SEL setLoc = NSSelectorFromString(@"_setLocationInWindow:resetPrevious:");
        if ([touch respondsToSelector:setLoc]) ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(touch, setLoc, pt, NO);
    } @catch (NSException *ex) {}
}

- (UIEvent *)touchesEventWithTouch:(UITouch *)touch {
    UIEvent *event = nil;
    @try {
        SEL getEvt = NSSelectorFromString(@"_touchesEvent");
        if ([[UIApplication sharedApplication] respondsToSelector:getEvt]) {
            event = ((id (*)(id, SEL))objc_msgSend)([UIApplication sharedApplication], getEvt);
        }
        if (event) {
            SEL clearSel = NSSelectorFromString(@"_clearTouches");
            if ([event respondsToSelector:clearSel]) ((void (*)(id, SEL))objc_msgSend)(event, clearSel);
            SEL addSel = NSSelectorFromString(@"_addTouch:forDelayedDelivery:");
            if ([event respondsToSelector:addSel]) ((void (*)(id, SEL, id, BOOL))objc_msgSend)(event, addSel, touch, NO);
        }
    } @catch (NSException *ex) {}
    return event;
}

- (void)liftActiveTouchIfNeeded {
    if (!self.touchIsDown || !self.activeSyntheticTouch) return;
    UIView *canvas = self.capturedCanvasView;
    if (canvas && canvas.window) {
        UIEvent *ev = [self touchesEventWithTouch:self.activeSyntheticTouch];
        NSSet *set = [NSSet setWithObject:self.activeSyntheticTouch];
        @try { [canvas touchesEnded:set withEvent:ev]; } @catch (NSException *ex) {}
    }
    self.touchIsDown = NO;
    self.activeSyntheticTouch = nil;
}

#pragma mark - Drawing Pipeline

- (CGRect)safeDrawRectForCanvas:(UIView *)canvas inWindow:(UIWindow *)win {
    CGRect r = [canvas convertRect:canvas.bounds toView:win];
    CGFloat wRatio = (self.drawSize == PPDrawSizeSmall) ? 0.66 : ((self.drawSize == PPDrawSizeLarge) ? 0.94 : 0.86);
    CGFloat maxH = r.size.height * 0.50;
    CGFloat side = MIN(r.size.width * wRatio, maxH);
    if (side < 140) side = 180;
    CGFloat cx = CGRectGetMidX(r);
    CGFloat cy = CGRectGetMidY(r) - 8.0;
    return CGRectMake(cx - side * 0.5, cy - side * 0.5, side, side);
}

- (void)beginDrawingImage:(UIImage *)image sourceLabel:(NSString *)sourceLabel {
    UIView *canvas = [self findActiveCanvasView];
    UIWindow *win = (canvas.window && ![canvas.window isKindOfClass:[PPFloatingWindow class]]) ? canvas.window : [self palettaMainWindow];
    if (!canvas || !win) {
        [self showSimpleAlert:@"未检测到画布" message:@"请先打开或新建一个画布页面，再点「AI画」。"];
        return;
    }

    if (self.isDrawing) [self stopDrawingTapped];
    [self cacheNativeSliders];

    CGRect drawRect = [self safeDrawRectForCanvas:canvas inWindow:win];
    PPDrawStyle style = self.drawStyle;
    BOOL isColor = (style == PPDrawStyleColor1to1 || style == PPDrawStyleColorUltra);
    [self showStatusText:(isColor ? @"正在分色与规划粗细笔..." : @"高清提取每一根细线...") showControls:NO];
    [self appendLog:[NSString stringWithFormat:@"开始解析(%@) 模式:%ld 区域:%@", sourceLabel, (long)style, NSStringFromCGRect(drawRect)]];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<PPStroke *> *strokes = [PPStrokeEngine strokesFromImage:image drawRect:drawRect style:style];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (strokes.count == 0) {
                [self hideStatusBar];
                [self showSimpleAlert:@"未提取到有效内容" message:@"请换一张清晰一点的图片重试。"];
                return;
            }
            [self appendLog:[NSString stringWithFormat:@"规划完成：共 %lu 笔，开始自动调色/调粗细绘制", (unsigned long)strokes.count]];
            self.capturedCanvasView = canvas;
            self.capturedWindow = win;
            self.allStrokes = strokes;
            self.currentStrokeIdx = 0;
            self.currentPointIdx = 0;
            self.penLiftCooldown = 0;
            self.lastAppliedColor = nil;
            self.lastAppliedSizePx = -1.0;
            self.lastAppliedOpacity = -1.0;
            self.isDrawing = YES;
            self.isPaused = NO;
            self.touchIsDown = NO;
            [self.pauseButton setTitle:@"暂停" forState:UIControlStateNormal];
            [self showStatusText:[NSString stringWithFormat:@"1/%lu 笔 · 0%%", (unsigned long)strokes.count] showControls:YES];

            [self.strokeTimer invalidate];
            self.strokeTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 60.0)
                                                                target:self
                                                              selector:@selector(playbackTick)
                                                              userInfo:nil
                                                               repeats:YES];
        });
    });
}

- (void)playbackTick {
    if (!self.isDrawing || self.isPaused) return;

    UIView *canvas = self.capturedCanvasView;
    UIWindow *win = self.capturedWindow ?: [self palettaMainWindow];
    if (!canvas || !canvas.window || !win) {
        [self finishDrawingWithMessage:@"画布已关闭，绘制停止"];
        return;
    }

    if (self.penLiftCooldown > 0) {
        self.penLiftCooldown--;
        return;
    }

    NSInteger pointsPerTick = 14;
    switch (self.drawSpeed) {
        case PPDrawSpeedSlow:      pointsPerTick = 3;  break;
        case PPDrawSpeedNormal:    pointsPerTick = 6;  break;
        case PPDrawSpeedFast:      pointsPerTick = 14; break;
        case PPDrawSpeedLightning: pointsPerTick = 28; break;
    }

    for (NSInteger step = 0; step < pointsPerTick; step++) {
        if (self.currentStrokeIdx >= (NSInteger)self.allStrokes.count) {
            [self finishDrawingWithMessage:@"1:1 精绘完成！"];
            return;
        }

        PPStroke *strokeObj = self.allStrokes[self.currentStrokeIdx];
        NSArray<NSValue *> *pts = strokeObj.points;
        if (pts.count < 2) {
            self.currentStrokeIdx++;
            self.currentPointIdx = 0;
            continue;
        }

        // Apply color, brush size, and opacity right before touching down for a new stroke
        if (self.currentPointIdx == 0) {
            [self applyBrushColor:strokeObj.color];
            [self applyBrushSizePx:strokeObj.brushSizePx];
            [self applyBrushOpacity:strokeObj.opacity];
            if (self.touchIndicatorView && strokeObj.color) {
                self.touchIndicatorView.backgroundColor = strokeObj.color;
            }
        }

        CGPoint pt = [pts[self.currentPointIdx] CGPointValue];
        if (self.touchIndicatorView) {
            self.touchIndicatorView.hidden = NO;
            self.touchIndicatorView.center = pt;
        }

        UITouchPhase phase;
        if (self.currentPointIdx == 0) {
            phase = UITouchPhaseBegan;
            self.activeSyntheticTouch = [self createSyntheticTouchAtWindowPoint:pt inView:canvas window:win phase:phase];
            self.touchIsDown = YES;
        } else if (self.currentPointIdx == (NSInteger)pts.count - 1) {
            phase = UITouchPhaseEnded;
            [self updateSyntheticTouch:self.activeSyntheticTouch toWindowPoint:pt phase:phase];
        } else {
            phase = UITouchPhaseMoved;
            [self updateSyntheticTouch:self.activeSyntheticTouch toWindowPoint:pt phase:phase];
        }

        UIEvent *event = [self touchesEventWithTouch:self.activeSyntheticTouch];
        NSSet<UITouch *> *touchSet = self.activeSyntheticTouch ? [NSSet setWithObject:self.activeSyntheticTouch] : [NSSet set];

        @try {
            if (phase == UITouchPhaseBegan) {
                [canvas touchesBegan:touchSet withEvent:event];
            } else if (phase == UITouchPhaseMoved) {
                [canvas touchesMoved:touchSet withEvent:event];
            } else {
                [canvas touchesEnded:touchSet withEvent:event];
                self.touchIsDown = NO;
                self.activeSyntheticTouch = nil;
            }
        } @catch (NSException *ex) {
            [self appendLog:[NSString stringWithFormat:@"绘制派发异常: %@", ex.reason]];
            [self stopDrawingTapped];
            return;
        }

        self.currentPointIdx++;
        if (self.currentPointIdx >= (NSInteger)pts.count) {
            self.currentStrokeIdx++;
            self.currentPointIdx = 0;
            self.penLiftCooldown = (self.drawSpeed >= PPDrawSpeedFast) ? 0 : 1;
            NSUInteger total = self.allStrokes.count;
            NSInteger pct = total > 0 ? (NSInteger)((self.currentStrokeIdx * 100) / total) : 100;
            self.statusLabel.text = [NSString stringWithFormat:@"%ld/%lu 笔 · %ld%%",
                                     (long)MIN(self.currentStrokeIdx, (NSInteger)total),
                                     (unsigned long)total,
                                     (long)pct];
            break;
        }
    }
}

- (void)togglePauseTapped {
    if (!self.isDrawing) return;
    self.isPaused = !self.isPaused;
    if (self.isPaused) {
        [self liftActiveTouchIfNeeded];
        if (self.currentPointIdx > 0) {
            self.currentPointIdx = 0;
            self.currentStrokeIdx++;
        }
        [self.pauseButton setTitle:@"继续" forState:UIControlStateNormal];
        self.touchIndicatorView.hidden = YES;
    } else {
        [self.pauseButton setTitle:@"暂停" forState:UIControlStateNormal];
    }
}

- (void)stopDrawingTapped {
    [self liftActiveTouchIfNeeded];
    [self.strokeTimer invalidate];
    self.strokeTimer = nil;
    self.isDrawing = NO;
    self.isPaused = NO;
    self.allStrokes = nil;
    [self hideStatusBar];
    [self appendLog:@"用户手动停止绘制"];
}

- (void)finishDrawingWithMessage:(NSString *)msg {
    [self liftActiveTouchIfNeeded];
    [self.strokeTimer invalidate];
    self.strokeTimer = nil;
    self.isDrawing = NO;
    self.isPaused = NO;
    self.allStrokes = nil;
    self.touchIndicatorView.hidden = YES;
    [self appendLog:msg];
    [self showStatusText:msg showControls:NO];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!self.isDrawing) [self hideStatusBar];
    });
}

#pragma mark - PHPickerViewControllerDelegate

- (void)openPhotoPicker {
    if (![self findActiveCanvasView]) {
        [self showSimpleAlert:@"请先进入画布" message:@"当前不在画布页面，请先新建或打开一个画布后再选图。"];
        return;
    }
    PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
    config.selectionLimit = 1;
    config.filter = [PHPickerFilter imagesFilter];

    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    [[self presenterViewController] presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *first = results.firstObject;
    if (!first) return;

    NSItemProvider *provider = first.itemProvider;
    if ([provider canLoadObjectOfClass:[UIImage class]]) {
        [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> object, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                UIImage *img = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
                if (img) [self beginDrawingImage:img sourceLabel:@"相册图片"];
                else [self showSimpleAlert:@"读取图片失败" message:error.localizedDescription ?: @"无法加载所选图片"];
            });
        }];
    }
}

#pragma mark - AI Prompt & Settings UI

- (void)openAIPromptDialog {
    if (![self findActiveCanvasView]) {
        [self showSimpleAlert:@"请先进入画布" message:@"当前不在画布页面，请先新建或打开一个画布后再用 AI 画画。"];
        return;
    }
    if ([PPAIGenerator apiKey].length == 0) {
        [self openAPISettingsWithHint:@"首次使用 AI 文生图，请先填入 API Key（例如硅基流动免费 Flux Key 或 OpenAI Key）。"];
        return;
    }

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"AI 一句话画画"
                                                                message:@"输入你想画的画面，AI 生图后会自动调色/调粗细画到画布上："
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"例如：戴墨镜的柴犬、二次元白发少女";
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];

    [ac addAction:[UIAlertAction actionWithTitle:@"开始 AI 作画" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *prompt = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (prompt.length == 0) return;

        [self showStatusText:@"AI 正在构思生图..." showControls:NO];
        [PPAIGenerator generateImageWithPrompt:prompt style:self.drawStyle completion:^(UIImage *image, NSString *errorMessage) {
            if (image) [self beginDrawingImage:image sourceLabel:[NSString stringWithFormat:@"AI:%@", prompt]];
            else {
                [self hideStatusBar];
                [self showSimpleAlert:@"AI 生图失败" message:errorMessage ?: @"未知错误"];
            }
        }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [[self presenterViewController] presentViewController:ac animated:YES completion:nil];
}

- (void)openAPISettingsWithHint:(NSString *)hint {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"AI 接口设置"
                                                                message:hint ?: @"兼容 OpenAI / 硅基流动 / 各类中转站 /v1/images/generations 接口："
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"API 地址"; tf.text = [PPAIGenerator apiURL];
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"API Key (sk-...)"; tf.text = [PPAIGenerator apiKey]; tf.secureTextEntry = YES;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"模型名"; tf.text = [PPAIGenerator modelName];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        if (ac.textFields.count >= 3) {
            [PPAIGenerator setApiURL:ac.textFields[0].text];
            [PPAIGenerator setApiKey:ac.textFields[1].text];
            [PPAIGenerator setModelName:ac.textFields[2].text];
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [[self presenterViewController] presentViewController:ac animated:YES completion:nil];
}

#pragma mark - Main Menu & Preferences

- (UIViewController *)presenterViewController {
    UIViewController *vc = self.floatingWindow.rootViewController;
    if (!vc) vc = [self palettaMainWindow].rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

- (void)showSimpleAlert:(NSString *)title message:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [[self presenterViewController] presentViewController:ac animated:YES completion:nil];
}

- (NSString *)styleName {
    switch (self.drawStyle) {
        case PPDrawStyleColor1to1:  return @"彩色1:1还原(28色)";
        case PPDrawStyleColorUltra: return @"彩色超精绘(44色)";
        case PPDrawStyleLineArt:    return @"黑白极致线稿";
        default:                    return @"黑白素描排线";
    }
}

- (NSString *)speedName {
    switch (self.drawSpeed) {
        case PPDrawSpeedSlow:      return @"慢速观赏";
        case PPDrawSpeedNormal:    return @"标准画师";
        case PPDrawSpeedLightning: return @"闪电模式";
        default:                   return @"极速出片";
    }
}

- (NSString *)sizeName {
    switch (self.drawSize) {
        case PPDrawSizeSmall: return @"小幅";
        case PPDrawSizeLarge: return @"满幅";
        default:              return @"标准";
    }
}

- (void)probeButtonTapped {
    [self showMainMenu];
}

- (void)showMainMenu {
    UIViewController *top = [self presenterViewController];
    if (!top) return;

    BOOL hasCanvas = ([self findActiveCanvasView] != nil);
    NSString *statusLine = hasCanvas ? @"画布已就绪 · 全自动控色与粗细" : @"未检测到画布（请先进入画布页）";
    NSString *msg = [NSString stringWithFormat:@"%@\n模式：%@ ｜ 速度：%@ ｜ 尺寸：%@",
                     statusLine, [self styleName], [self speedName], [self sizeName]];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"PalettaAI v2.0.1 全自动彩绘"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    [sheet addAction:[UIAlertAction actionWithTitle:@"从相册选图 → 自动1:1手绘" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openPhotoPicker];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"AI 一句话生图 → 自动1:1手绘" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openAIPromptDialog];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"切换画风（当前：%@）", [self styleName]] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self.drawStyle = (self.drawStyle + 1) % 4;
        [[NSUserDefaults standardUserDefaults] setInteger:self.drawStyle forKey:kPPPrefStyleKey];
        [self showMainMenu];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"切换速度（当前：%@）", [self speedName]] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self.drawSpeed = (self.drawSpeed + 1) % 4;
        [[NSUserDefaults standardUserDefaults] setInteger:self.drawSpeed forKey:kPPPrefSpeedKey];
        [self showMainMenu];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"切换画幅尺寸（当前：%@）", [self sizeName]] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self.drawSize = (self.drawSize + 1) % 3;
        [[NSUserDefaults standardUserDefaults] setInteger:self.drawSize forKey:kPPPrefSizeKey];
        [self showMainMenu];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"快速测试：自动换色（红→蓝→绿）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self testAutoColorSwitch];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"AI 接口设置（API Key / 模型）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openAPISettingsWithHint:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"查看调试日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self showLogAlert];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.floatingButton;
    sheet.popoverPresentationController.sourceRect = self.floatingButton.bounds;
    [top presentViewController:sheet animated:YES completion:nil];
}

- (void)showLogAlert {
    UIViewController *top = [self presenterViewController];
    if (!top) return;

    NSString *fullLog = [self.logs componentsJoinedByString:@"\n"];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"PalettaAI 日志"
                                                                message:fullLog
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"一键复制" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIPasteboard generalPasteboard].string = fullLog;
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:ac animated:YES completion:nil];
}

@end
