#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PPProbeManager.h"

static void (*orig_UIWindow_sendEvent)(id, SEL, UIEvent *) = NULL;

static void hook_UIWindow_sendEvent(UIWindow *self, SEL _cmd, UIEvent *event) {
    if (event && event.type == UIEventTypeTouches) {
        NSSet<UITouch *> *touches = [event allTouches];
        for (UITouch *t in touches) {
            if (t.phase == UITouchPhaseBegan) {
                [[PPProbeManager sharedManager] handleObservedTouch:t inWindow:self];
                break;
            }
        }
    }
    if (orig_UIWindow_sendEvent) {
        orig_UIWindow_sendEvent(self, _cmd, event);
    }
}

__attribute__((constructor))
static void PalettaProbeInit(void) {
    @autoreleasepool {
        Method m = class_getInstanceMethod([UIWindow class], @selector(sendEvent:));
        if (m) {
            orig_UIWindow_sendEvent = (void (*)(id, SEL, UIEvent *))method_getImplementation(m);
            method_setImplementation(m, (IMP)hook_UIWindow_sendEvent);
        }

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[PPProbeManager sharedManager] installOverlayIfNeeded];
            });
        }];
    }
}
