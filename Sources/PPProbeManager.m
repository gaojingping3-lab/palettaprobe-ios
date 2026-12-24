#import "PPProbeManager.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

static const NSInteger kPPProbeButtonTag = 987654;

@interface PPFloatingWindow : UIWindow
@property (nonatomic, weak) UIView *passThroughTarget;
@end

@implementation PPFloatingWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (self.rootViewController.presentedViewController != nil) {
        return hit;
    }
    if (self.passThroughTarget &&
        (hit == self.passThroughTarget || [hit isDescendantOfView:self.passThroughTarget])) {
        return hit;
    }
    return nil;
}

@end

@interface PPProbeManager ()
@property (nonatomic, strong) PPFloatingWindow *floatingWindow;
@property (nonatomic, weak) UIButton *floatingButton;
@property (nonatomic, weak) UIView *touchIndicatorView;
@property (nonatomic, weak) UIView *capturedCanvasView;
@property (nonatomic, weak) UIWindow *capturedWindow;
@property (nonatomic, strong) NSMutableArray<NSString *> *logs;
@property (nonatomic, assign) BOOL isDrawingTest;
@property (nonatomic, strong) NSTimer *strokeTimer;
@property (nonatomic, strong) NSArray<NSValue *> *strokePoints;
@property (nonatomic, assign) NSInteger strokeIndex;
@property (nonatomic, assign) BOOL useDirectViewDispatch;
@property (nonatomic, strong) UITouch *activeSyntheticTouch;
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
        [self appendLog:@"PalettaProbe v0.1.1 已注入 com.medibang.MediBangPro"];
        [self appendLog:@"提示：请先进入画布，用手指随便画一笔，再点「探针」测试自动画线。"];
    }
    return self;
}

- (void)appendLog:(NSString *)line {
    if (!line) return;
    if (self.logs.count > 200) {
        [self.logs removeObjectAtIndex:0];
    }
    [self.logs addObject:line];
    NSLog(@"[PalettaProbe] %@", line);
}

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
        if (w.isKeyWindow && !w.hidden && w.windowLevel == UIWindowLevelNormal) {
            return w;
        }
    }
    for (UIWindow *w in windows) {
        if ([w isKindOfClass:[PPFloatingWindow class]]) continue;
        if (!w.hidden && w.windowLevel == UIWindowLevelNormal) {
            return w;
        }
    }
    for (UIWindow *w in windows) {
        if ([w isKindOfClass:[PPFloatingWindow class]]) continue;
        if (!w.hidden) return w;
    }
    return nil;
}

- (void)installOverlayIfNeeded {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.floatingWindow) {
            self.floatingWindow.hidden = NO;
            self.floatingWindow.windowLevel = UIWindowLevelAlert + 50;
            return;
        }

        UIWindowScene *ws = [self activeWindowScene];
        PPFloatingWindow *fw = nil;
        if (ws) {
            fw = [[PPFloatingWindow alloc] initWithWindowScene:ws];
        } else {
            fw = [[PPFloatingWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        }
        fw.windowLevel = UIWindowLevelAlert + 50;
        fw.backgroundColor = [UIColor clearColor];

        UIViewController *vc = [[UIViewController alloc] init];
        vc.view.backgroundColor = [UIColor clearColor];
        fw.rootViewController = vc;

        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = kPPProbeButtonTag;
        btn.frame = CGRectMake(16, 150, 56, 36);
        btn.backgroundColor = [[UIColor systemIndigoColor] colorWithAlphaComponent:0.92];
        [btn setTitle:@"探针" forState:UIControlStateNormal];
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

        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 14)];
        dot.backgroundColor = [[UIColor systemRedColor] colorWithAlphaComponent:0.8];
        dot.layer.cornerRadius = 7;
        dot.userInteractionEnabled = NO;
        dot.hidden = YES;
        [vc.view addSubview:dot];

        fw.passThroughTarget = btn;
        // Show floating window without stealing keyWindow from Paletta
        fw.hidden = NO;

        self.floatingWindow = fw;
        self.floatingButton = btn;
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

- (void)handleObservedTouch:(UITouch *)touch inWindow:(UIWindow *)window {
    if (self.isDrawingTest) return;
    if (!window || [window isKindOfClass:[PPFloatingWindow class]]) return;
    if (touch.phase != UITouchPhaseBegan) return;
    UIView *v = touch.view;
    if (!v) return;
    if (v.tag == kPPProbeButtonTag || [v isDescendantOfView:self.floatingButton]) return;

    CGRect bounds = v.bounds;
    if (bounds.size.width > 200 && bounds.size.height > 200) {
        BOOL changed = (self.capturedCanvasView != v);
        self.capturedCanvasView = v;
        self.capturedWindow = window;
        if (changed) {
            [self inspectCanvasView:v];
        }
    }
}

- (void)inspectCanvasView:(UIView *)v {
    [self appendLog:@"=== 捕获到画布触摸 ==="];
    [self appendLog:[NSString stringWithFormat:@"View 类名: %@", NSStringFromClass([v class])]];
    [self appendLog:[NSString stringWithFormat:@"Layer 类名: %@", NSStringFromClass([v.layer class])]];
    [self appendLog:[NSString stringWithFormat:@"Frame: %@", NSStringFromCGRect(v.frame)]];

    NSMutableArray *supers = [NSMutableArray array];
    Class cls = [v class];
    while (cls && cls != [NSObject class]) {
        [supers addObject:NSStringFromClass(cls)];
        cls = class_getSuperclass(cls);
    }
    [self appendLog:[NSString stringWithFormat:@"继承链: %@", [supers componentsJoinedByString:@" -> "]]];

    NSMutableArray *grNames = [NSMutableArray array];
    UIView *cur = v;
    int depth = 0;
    while (cur && depth < 4) {
        for (UIGestureRecognizer *gr in cur.gestureRecognizers) {
            [grNames addObject:[NSString stringWithFormat:@"%@(on %@)", NSStringFromClass([gr class]), NSStringFromClass([cur class])]];
        }
        cur = cur.superview;
        depth++;
    }
    [self appendLog:[NSString stringWithFormat:@"手势识别器(%lu): %@", (unsigned long)grNames.count, grNames.count ? [grNames componentsJoinedByString:@", "] : @"无"]];

    Class vCls = [v class];
    BOOL hasBegan = class_getInstanceMethod(vCls, @selector(touchesBegan:withEvent:)) != class_getInstanceMethod([UIView class], @selector(touchesBegan:withEvent:));
    BOOL hasMoved = class_getInstanceMethod(vCls, @selector(touchesMoved:withEvent:)) != class_getInstanceMethod([UIView class], @selector(touchesMoved:withEvent:));
    BOOL hasEnded = class_getInstanceMethod(vCls, @selector(touchesEnded:withEvent:)) != class_getInstanceMethod([UIView class], @selector(touchesEnded:withEvent:));
    [self appendLog:[NSString stringWithFormat:@"重写 touchesBegan=%d Moved=%d Ended=%d", hasBegan, hasMoved, hasEnded]];

    unsigned int mCount = 0;
    Method *methods = class_copyMethodList(vCls, &mCount);
    NSMutableArray *interesting = [NSMutableArray array];
    for (unsigned int i = 0; i < mCount; i++) {
        NSString *selName = NSStringFromSelector(method_getName(methods[i]));
        NSString *lower = selName.lowercaseString;
        if ([lower containsString:@"touch"] || [lower containsString:@"draw"] ||
            [lower containsString:@"stroke"] || [lower containsString:@"brush"] ||
            [lower containsString:@"color"] || [lower containsString:@"point"] ||
            [lower containsString:@"canvas"] || [lower containsString:@"pen"]) {
            [interesting addObject:selName];
            if (interesting.count >= 20) break;
        }
    }
    if (methods) free(methods);
    [self appendLog:[NSString stringWithFormat:@"关键方法(%lu/%u): %@", (unsigned long)interesting.count, mCount, interesting.count ? [interesting componentsJoinedByString:@", "] : @"无"]];
}

- (void)scanWindowHierarchy {
    UIWindow *win = [self palettaMainWindow];
    if (!win) {
        [self appendLog:@"未找到活跃窗口"];
        return;
    }
    [self appendLog:@"=== 扫描大尺寸视图(>=200pt) ==="];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:win];
    int found = 0;
    while (queue.count > 0 && found < 25) {
        UIView *cur = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (cur.tag == kPPProbeButtonTag) continue;
        if (cur.bounds.size.width >= 200 && cur.bounds.size.height >= 200 && !cur.hidden && cur.alpha > 0.01) {
            NSString *clsName = NSStringFromClass([cur class]);
            if (![clsName hasPrefix:@"UI"] && ![clsName hasPrefix:@"_UI"]) {
                [self appendLog:[NSString stringWithFormat:@"• %@ (Layer:%@) %@", clsName, NSStringFromClass([cur.layer class]), NSStringFromCGRect(cur.frame)]];
                found++;
                if (!self.capturedCanvasView || self.capturedCanvasView.window == nil) {
                    self.capturedCanvasView = cur;
                    self.capturedWindow = win;
                }
            }
        }
        for (UIView *sub in cur.subviews) {
            [queue addObject:sub];
        }
    }
    if (found == 0) {
        [self appendLog:@"未找到非 UIKit 前缀的大视图，请先进入画布页并用手指画一笔。"];
    }
}

#pragma mark - Synthetic Touch Drawing Test

- (UITouch *)createSyntheticTouchAtWindowPoint:(CGPoint)pt inView:(UIView *)view window:(UIWindow *)window phase:(UITouchPhase)phase {
    UITouch *touch = [[UITouch alloc] init];
    NSTimeInterval now = CACurrentMediaTime();

    @try {
        SEL setWin = NSSelectorFromString(@"_setWindow:");
        if ([touch respondsToSelector:setWin]) {
            ((void (*)(id, SEL, id))objc_msgSend)(touch, setWin, window);
        } else {
            [touch setValue:window forKey:@"window"];
        }

        SEL setView = NSSelectorFromString(@"_setView:");
        if ([touch respondsToSelector:setView]) {
            ((void (*)(id, SEL, id))objc_msgSend)(touch, setView, view);
        } else {
            [touch setValue:view forKey:@"view"];
        }

        SEL setTap = NSSelectorFromString(@"_setTapCount:");
        if ([touch respondsToSelector:setTap]) {
            ((void (*)(id, SEL, NSUInteger))objc_msgSend)(touch, setTap, 1);
        }

        SEL setFirst = NSSelectorFromString(@"_setIsFirstTouchForView:");
        if ([touch respondsToSelector:setFirst]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(touch, setFirst, YES);
        }

        SEL setRadius = NSSelectorFromString(@"_setMajorRadius:");
        if ([touch respondsToSelector:setRadius]) {
            ((void (*)(id, SEL, CGFloat))objc_msgSend)(touch, setRadius, 12.0);
        }

        SEL setPhase = NSSelectorFromString(@"_setPhase:");
        if ([touch respondsToSelector:setPhase]) {
            ((void (*)(id, SEL, UITouchPhase))objc_msgSend)(touch, setPhase, phase);
        }

        SEL setTs = NSSelectorFromString(@"_setTimestamp:");
        if ([touch respondsToSelector:setTs]) {
            ((void (*)(id, SEL, NSTimeInterval))objc_msgSend)(touch, setTs, now);
        }

        SEL setLoc = NSSelectorFromString(@"_setLocationInWindow:resetPrevious:");
        if ([touch respondsToSelector:setLoc]) {
            ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(touch, setLoc, pt, (phase == UITouchPhaseBegan));
        }
    } @catch (NSException *ex) {
        [self appendLog:[NSString stringWithFormat:@"构造 UITouch 异常: %@", ex.reason]];
    }
    return touch;
}

- (void)updateSyntheticTouch:(UITouch *)touch toWindowPoint:(CGPoint)pt phase:(UITouchPhase)phase {
    NSTimeInterval now = CACurrentMediaTime();
    @try {
        SEL setPhase = NSSelectorFromString(@"_setPhase:");
        if ([touch respondsToSelector:setPhase]) {
            ((void (*)(id, SEL, UITouchPhase))objc_msgSend)(touch, setPhase, phase);
        }
        SEL setTs = NSSelectorFromString(@"_setTimestamp:");
        if ([touch respondsToSelector:setTs]) {
            ((void (*)(id, SEL, NSTimeInterval))objc_msgSend)(touch, setTs, now);
        }
        SEL setLoc = NSSelectorFromString(@"_setLocationInWindow:resetPrevious:");
        if ([touch respondsToSelector:setLoc]) {
            ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(touch, setLoc, pt, NO);
        }
    } @catch (NSException *ex) {
        [self appendLog:[NSString stringWithFormat:@"更新 UITouch 异常: %@", ex.reason]];
    }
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
            if ([event respondsToSelector:clearSel]) {
                ((void (*)(id, SEL))objc_msgSend)(event, clearSel);
            }
            SEL addSel = NSSelectorFromString(@"_addTouch:forDelayedDelivery:");
            if ([event respondsToSelector:addSel]) {
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(event, addSel, touch, NO);
            }
        }
    } @catch (NSException *ex) {
        [self appendLog:[NSString stringWithFormat:@"构造 UIEvent 异常: %@", ex.reason]];
    }
    return event;
}

- (void)startDrawTestDirectView:(BOOL)directView {
    if (self.isDrawingTest) return;
    if (self.capturedCanvasView && self.capturedCanvasView.window == nil) {
        self.capturedCanvasView = nil;
    }
    if (!self.capturedCanvasView) {
        [self scanWindowHierarchy];
    }
    UIView *canvas = self.capturedCanvasView;
    UIWindow *win = (canvas.window && ![canvas.window isKindOfClass:[PPFloatingWindow class]]) ? canvas.window : [self palettaMainWindow];
    if (!canvas || !win) {
        [self appendLog:@"未捕获到画布视图！请先在画布上用手指画一笔再试。"];
        [self showLogAlert];
        return;
    }

    CGRect canvasInWin = [canvas convertRect:canvas.bounds toView:win];
    CGPoint center = CGPointMake(CGRectGetMidX(canvasInWin), CGRectGetMidY(canvasInWin));
    CGFloat radius = MIN(canvasInWin.size.width, canvasInWin.size.height) * 0.22;
    if (radius < 40) radius = 60;

    NSMutableArray<NSValue *> *pts = [NSMutableArray array];
    for (int i = 0; i <= 24; i++) {
        CGFloat t = (CGFloat)i / 24.0;
        CGFloat x = center.x - radius + (2.0 * radius * t);
        CGFloat y = center.y - radius + (2.0 * radius * t);
        [pts addObject:[NSValue valueWithCGPoint:CGPointMake(x, y)]];
    }

    self.strokePoints = [pts copy];
    self.strokeIndex = 0;
    self.useDirectViewDispatch = directView;
    self.isDrawingTest = YES;
    self.capturedWindow = win;

    [self appendLog:[NSString stringWithFormat:@"开始测试画线(%@) 目标:%@ 中心:(%.0f,%.0f)",
                     directView ? @"方式B:直接调View" : @"方式A:Window派发",
                     NSStringFromClass([canvas class]), center.x, center.y]];

    UITouch *probeT = [[UITouch alloc] init];
    [self appendLog:[NSString stringWithFormat:@"iOS17 UITouch 接口检查: loc=%d phase=%d ts=%d win=%d view=%d",
                     [probeT respondsToSelector:NSSelectorFromString(@"_setLocationInWindow:resetPrevious:")],
                     [probeT respondsToSelector:NSSelectorFromString(@"_setPhase:")],
                     [probeT respondsToSelector:NSSelectorFromString(@"_setTimestamp:")],
                     [probeT respondsToSelector:NSSelectorFromString(@"_setWindow:")],
                     [probeT respondsToSelector:NSSelectorFromString(@"_setView:")]]];

    self.strokeTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 60.0)
                                                        target:self
                                                      selector:@selector(stepSyntheticStroke)
                                                      userInfo:nil
                                                       repeats:YES];
}

- (void)stepSyntheticStroke {
    UIView *canvas = self.capturedCanvasView;
    UIWindow *win = self.capturedWindow ?: [self palettaMainWindow];
    if (!canvas || !win || self.strokeIndex >= (NSInteger)self.strokePoints.count) {
        [self finishSyntheticStroke];
        return;
    }

    CGPoint pt = [self.strokePoints[self.strokeIndex] CGPointValue];
    if (self.touchIndicatorView) {
        self.touchIndicatorView.hidden = NO;
        self.touchIndicatorView.center = pt;
    }

    UITouchPhase phase;
    if (self.strokeIndex == 0) {
        phase = UITouchPhaseBegan;
        self.activeSyntheticTouch = [self createSyntheticTouchAtWindowPoint:pt inView:canvas window:win phase:phase];
    } else if (self.strokeIndex == (NSInteger)self.strokePoints.count - 1) {
        phase = UITouchPhaseEnded;
        [self updateSyntheticTouch:self.activeSyntheticTouch toWindowPoint:pt phase:phase];
    } else {
        phase = UITouchPhaseMoved;
        [self updateSyntheticTouch:self.activeSyntheticTouch toWindowPoint:pt phase:phase];
    }

    UIEvent *event = [self touchesEventWithTouch:self.activeSyntheticTouch];
    NSSet<UITouch *> *touchSet = self.activeSyntheticTouch ? [NSSet setWithObject:self.activeSyntheticTouch] : [NSSet set];

    @try {
        if (self.useDirectViewDispatch) {
            if (phase == UITouchPhaseBegan) {
                [canvas touchesBegan:touchSet withEvent:event];
            } else if (phase == UITouchPhaseMoved) {
                [canvas touchesMoved:touchSet withEvent:event];
            } else {
                [canvas touchesEnded:touchSet withEvent:event];
            }
        } else {
            if (event) {
                [win sendEvent:event];
            }
        }
    } @catch (NSException *ex) {
        [self appendLog:[NSString stringWithFormat:@"派发触摸异常: %@", ex.reason]];
        [self finishSyntheticStroke];
        return;
    }

    self.strokeIndex++;
    if (self.strokeIndex >= (NSInteger)self.strokePoints.count) {
        [self finishSyntheticStroke];
    }
}

- (void)finishSyntheticStroke {
    [self.strokeTimer invalidate];
    self.strokeTimer = nil;
    self.activeSyntheticTouch = nil;
    self.isDrawingTest = NO;
    if (self.touchIndicatorView) {
        self.touchIndicatorView.hidden = YES;
    }
    [self appendLog:@"测试画线执行完毕！请看画布上是否出现一条斜线。"];
}

#pragma mark - Probe Menu UI

- (UIViewController *)presenterViewController {
    UIViewController *vc = self.floatingWindow.rootViewController;
    if (!vc) {
        vc = [self palettaMainWindow].rootViewController;
    }
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

- (void)probeButtonTapped {
    [self showProbeMenu];
}

- (void)showProbeMenu {
    UIViewController *top = [self presenterViewController];
    if (!top) return;

    if (self.capturedCanvasView && self.capturedCanvasView.window == nil) {
        self.capturedCanvasView = nil;
    }
    NSString *canvasDesc = self.capturedCanvasView ? NSStringFromClass([self.capturedCanvasView class]) : @"未捕获（请先在画布手画一笔）";
    NSString *msg = [NSString stringWithFormat:@"当前画布：%@\n\n选择测试项：", canvasDesc];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"PalettaProbe 探针 v0.1.1"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    [sheet addAction:[UIAlertAction actionWithTitle:@"测试画线（方式A：Window 派发）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self startDrawTestDirectView:NO];
        });
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"测试画线（方式B：直接调用画布 View）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self startDrawTestDirectView:YES];
        });
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"扫描当前页面视图层级" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self scanWindowHierarchy];
        [self showLogAlert];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"查看并复制探针日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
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
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"探针日志"
                                                                message:fullLog
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"一键复制全部日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIPasteboard generalPasteboard].string = fullLog;
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:ac animated:YES completion:nil];
}

@end
