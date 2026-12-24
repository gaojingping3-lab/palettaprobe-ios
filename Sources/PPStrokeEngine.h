#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PPDrawStyle) {
    PPDrawStyleLineArt = 0,     // 漫画线稿：干净单线轮廓
    PPDrawStyleSketch = 1,      // 素描排线：轮廓 + 暗部斜向排线
    PPDrawStyleDetailed = 2     // 精细素描：高密轮廓 + 交叉排线
};

@interface PPStrokeEngine : NSObject

/// 将任意图片转换为按画师顺序排列的笔画路径（每个笔画为窗口坐标 CGPoint 的 NSValue 数组）
+ (NSArray<NSArray<NSValue *> *> *)strokesFromImage:(UIImage *)image
                                           drawRect:(CGRect)drawRect
                                              style:(PPDrawStyle)style;

@end

NS_ASSUME_NONNULL_END
