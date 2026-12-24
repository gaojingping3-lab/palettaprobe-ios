#import <UIKit/UIKit.h>
#import "PPStrokeEngine.h"

NS_ASSUME_NONNULL_BEGIN

@interface PPAIGenerator : NSObject

+ (NSString *)apiURL;
+ (void)setApiURL:(NSString *)url;

+ (NSString *)apiKey;
+ (void)setApiKey:(NSString *)key;

+ (NSString *)modelName;
+ (void)setModelName:(NSString *)model;

+ (void)generateImageWithPrompt:(NSString *)prompt
                          style:(PPDrawStyle)style
                     completion:(void (^)(UIImage * _Nullable image, NSString * _Nullable errorMessage))completion;

@end

NS_ASSUME_NONNULL_END
