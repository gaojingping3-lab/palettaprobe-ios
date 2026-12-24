#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface PPProbeManager : NSObject

+ (instancetype)sharedManager;
- (void)installOverlayIfNeeded;
- (void)handleObservedTouch:(UITouch *)touch inWindow:(UIWindow *)window;

@end

NS_ASSUME_NONNULL_END
