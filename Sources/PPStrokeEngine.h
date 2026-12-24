#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PPDrawStyle) {
    PPDrawStyleColor1to1 = 0,   // 彩色 1:1 还原（28色，由粗到细三层 + 细线锐化）
    PPDrawStyleColorUltra = 1,  // 彩色超精绘（44色，更高精细度）
    PPDrawStyleLineArt = 2,     // 黑白极致线稿（768px + 瞳孔填黑）
    PPDrawStyleSketch = 3       // 黑白素描排线（640px）
};

@interface PPStroke : NSObject
@property (nonatomic, strong) UIColor *color;
@property (nonatomic, assign) CGFloat brushSizePx;
@property (nonatomic, assign) CGFloat opacity;
@property (nonatomic, strong) NSArray<NSValue *> *points;
@end

@interface PPStrokeEngine : NSObject

/// 将任意图片转换为带颜色、粗细、透明度指令的完整笔画队列
+ (NSArray<PPStroke *> *)strokesFromImage:(UIImage *)image
                                 drawRect:(CGRect)drawRect
                                    style:(PPDrawStyle)style;

@end

NS_ASSUME_NONNULL_END
