#import "PPAIGenerator.h"

static NSString * const kPPApiURLKey = @"PalettaAI_ApiURL";
static NSString * const kPPApiKeyKey = @"PalettaAI_ApiKey";
static NSString * const kPPModelKey  = @"PalettaAI_ModelName";

static NSString * const kPPDefaultURL   = @"https://api.siliconflow.cn/v1/images/generations";
static NSString * const kPPDefaultModel = @"black-forest-labs/FLUX.1-schnell";

@implementation PPAIGenerator

+ (NSString *)apiURL {
    NSString *v = [[NSUserDefaults standardUserDefaults] stringForKey:kPPApiURLKey];
    return (v.length > 0) ? v : kPPDefaultURL;
}

+ (void)setApiURL:(NSString *)url {
    NSString *trimmed = [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [[NSUserDefaults standardUserDefaults] setObject:(trimmed.length ? trimmed : kPPDefaultURL) forKey:kPPApiURLKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

+ (NSString *)apiKey {
    NSString *v = [[NSUserDefaults standardUserDefaults] stringForKey:kPPApiKeyKey];
    return v ?: @"";
}

+ (void)setApiKey:(NSString *)key {
    NSString *trimmed = [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [[NSUserDefaults standardUserDefaults] setObject:(trimmed ?: @"") forKey:kPPApiKeyKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

+ (NSString *)modelName {
    NSString *v = [[NSUserDefaults standardUserDefaults] stringForKey:kPPModelKey];
    return (v.length > 0) ? v : kPPDefaultModel;
}

+ (void)setModelName:(NSString *)model {
    NSString *trimmed = [model stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [[NSUserDefaults standardUserDefaults] setObject:(trimmed.length ? trimmed : kPPDefaultModel) forKey:kPPModelKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

+ (void)generateImageWithPrompt:(NSString *)prompt
                          style:(PPDrawStyle)style
                     completion:(void (^)(UIImage * _Nullable image, NSString * _Nullable errorMessage))completion {
    NSString *key = [self apiKey];
    if (key.length == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, @"请先在「AI 接口设置」中填入 API Key（支持硅基流动免费 Flux、OpenAI 或任意兼容中转站）。");
        });
        return;
    }

    NSURL *url = [NSURL URLWithString:[self apiURL]];
    if (!url) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, @"API 地址格式不正确，请在设置中检查。");
        });
        return;
    }

    NSString *styleSuffix = @"";
    if (style == PPDrawStyleColor1to1 || style == PPDrawStyleColorUltra) {
        styleSuffix = @", vibrant high quality anime digital illustration, clean cel shading, crisp outlines, rich colors, no text, no watermark";
    } else if (style == PPDrawStyleLineArt) {
        styleSuffix = @", clean black ink line art illustration on pure white background, crisp outlines, anime manga style, no text, no watermark";
    } else {
        styleSuffix = @", detailed pencil sketch drawing on pure white background, clear outlines and shading, high contrast, no text, no watermark";
    }
    NSString *fullPrompt = [NSString stringWithFormat:@"%@%@", prompt, styleSuffix];

    NSDictionary *payload = @{
        @"model": [self modelName],
        @"prompt": fullPrompt,
        @"n": @1,
        @"size": @"1024x1024"
    };

    NSError *jsonErr = nil;
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&jsonErr];
    if (!body) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, @"构造请求 JSON 失败。");
        });
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 60.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:[NSString stringWithFormat:@"Bearer %@", key] forHTTPHeaderField:@"Authorization"];
    req.HTTPBody = body;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, [NSString stringWithFormat:@"网络请求失败：%@", error.localizedDescription]);
            });
            return;
        }
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
        if (!data) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, @"服务器返回空数据。");
            });
            return;
        }

        NSError *parseErr = nil;
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseErr];
        if (![obj isKindOfClass:[NSDictionary class]]) {
            NSString *raw = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"未知响应";
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, [NSString stringWithFormat:@"接口返回异常(%ld)：%@", (long)http.statusCode, [raw substringToIndex:MIN((NSUInteger)160, raw.length)]]);
            });
            return;
        }

        NSDictionary *dict = (NSDictionary *)obj;
        if (dict[@"error"]) {
            id errObj = dict[@"error"];
            NSString *msg = [errObj isKindOfClass:[NSDictionary class]] ? (errObj[@"message"] ?: [errObj description]) : [errObj description];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, [NSString stringWithFormat:@"AI 接口报错：%@", msg]);
            });
            return;
        }

        // OpenAI / SiliconFlow format: { data: [ { url / b64_json } ] } or { images: [ { url } ] }
        NSArray *list = nil;
        if ([dict[@"data"] isKindOfClass:[NSArray class]]) {
            list = dict[@"data"];
        } else if ([dict[@"images"] isKindOfClass:[NSArray class]]) {
            list = dict[@"images"];
        }

        NSDictionary *first = ([list.firstObject isKindOfClass:[NSDictionary class]]) ? list.firstObject : nil;
        NSString *b64 = [first[@"b64_json"] isKindOfClass:[NSString class]] ? first[@"b64_json"] : nil;
        NSString *imgURLStr = [first[@"url"] isKindOfClass:[NSString class]] ? first[@"url"] : nil;

        if (b64.length > 0) {
            NSData *imgData = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
            UIImage *img = imgData ? [UIImage imageWithData:imgData] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (img) completion(img, nil);
                else completion(nil, @"解码 Base64 图片失败。");
            });
            return;
        }

        if (imgURLStr.length > 0) {
            NSURL *imgURL = [NSURL URLWithString:imgURLStr];
            if (!imgURL) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(nil, @"返回的图片链接无效。");
                });
                return;
            }
            NSURLSessionDataTask *dl = [[NSURLSession sharedSession] dataTaskWithURL:imgURL completionHandler:^(NSData *imgData, NSURLResponse *r2, NSError *e2) {
                UIImage *img = imgData ? [UIImage imageWithData:imgData] : nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (img) completion(img, nil);
                    else completion(nil, [NSString stringWithFormat:@"下载 AI 图片失败：%@", e2.localizedDescription ?: @"数据无效"]);
                });
            }];
            [dl resume];
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, [NSString stringWithFormat:@"未在返回结果中找到图片字段(HTTP %ld)。", (long)http.statusCode]);
        });
    }];
    [task resume];
}

@end
