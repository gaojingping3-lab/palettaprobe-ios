#import "PPStrokeEngine.h"
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

typedef struct {
    float x;
    float y;
} PPFPoint;

static inline float pp_dist2(PPFPoint a, PPFPoint b) {
    float dx = a.x - b.x;
    float dy = a.y - b.y;
    return dx * dx + dy * dy;
}

static float pp_pointToSegDist2(PPFPoint p, PPFPoint a, PPFPoint b) {
    float vx = b.x - a.x;
    float vy = b.y - a.y;
    float wx = p.x - a.x;
    float wy = p.y - a.y;
    float c1 = vx * wx + vy * wy;
    if (c1 <= 0.0f) return pp_dist2(p, a);
    float c2 = vx * vx + vy * vy;
    if (c2 <= c1) return pp_dist2(p, b);
    float t = c1 / c2;
    PPFPoint proj = { a.x + t * vx, a.y + t * vy };
    return pp_dist2(p, proj);
}

static void pp_douglasPeucker(const PPFPoint *pts, int start, int end, float eps2, uint8_t *keep) {
    if (end <= start + 1) return;
    float maxD2 = -1.0f;
    int maxIdx = start;
    for (int i = start + 1; i < end; i++) {
        float d2 = pp_pointToSegDist2(pts[i], pts[start], pts[end]);
        if (d2 > maxD2) {
            maxD2 = d2;
            maxIdx = i;
        }
    }
    if (maxD2 > eps2) {
        keep[maxIdx] = 1;
        pp_douglasPeucker(pts, start, maxIdx, eps2, keep);
        pp_douglasPeucker(pts, maxIdx, end, eps2, keep);
    }
}

/// Zhang-Suen 1-pixel skeleton thinning
static void pp_zhangSuenThinning(uint8_t *img, int w, int h) {
    uint8_t *marker = (uint8_t *)calloc((size_t)(w * h), 1);
    if (!marker) return;

    for (int iter = 0; iter < 18; iter++) {
        int changed = 0;
        for (int step = 0; step < 2; step++) {
            memset(marker, 0, (size_t)(w * h));
            for (int y = 1; y < h - 1; y++) {
                int row = y * w;
                for (int x = 1; x < w - 1; x++) {
                    if (!img[row + x]) continue;
                    uint8_t p2 = img[row - w + x];
                    uint8_t p3 = img[row - w + x + 1];
                    uint8_t p4 = img[row + x + 1];
                    uint8_t p5 = img[row + w + x + 1];
                    uint8_t p6 = img[row + w + x];
                    uint8_t p7 = img[row + w + x - 1];
                    uint8_t p8 = img[row + x - 1];
                    uint8_t p9 = img[row - w + x - 1];

                    int B = p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9;
                    if (B < 2 || B > 6) continue;

                    int A = (p2 == 0 && p3 == 1) + (p3 == 0 && p4 == 1) +
                            (p4 == 0 && p5 == 1) + (p5 == 0 && p6 == 1) +
                            (p6 == 0 && p7 == 1) + (p7 == 0 && p8 == 1) +
                            (p8 == 0 && p9 == 1) + (p9 == 0 && p2 == 1);
                    if (A != 1) continue;

                    if (step == 0) {
                        if ((p2 * p4 * p6) == 0 && (p4 * p6 * p8) == 0) {
                            marker[row + x] = 1;
                            changed = 1;
                        }
                    } else {
                        if ((p2 * p4 * p8) == 0 && (p2 * p6 * p8) == 0) {
                            marker[row + x] = 1;
                            changed = 1;
                        }
                    }
                }
            }
            for (int i = 0; i < w * h; i++) {
                if (marker[i]) img[i] = 0;
            }
        }
        if (!changed) break;
    }
    free(marker);
}

@implementation PPStrokeEngine

+ (NSArray<NSArray<NSValue *> *> *)strokesFromImage:(UIImage *)image
                                           drawRect:(CGRect)drawRect
                                              style:(PPDrawStyle)style {
    if (!image || drawRect.size.width < 20 || drawRect.size.height < 20) {
        return @[];
    }

    int maxGrid = (style == PPDrawStyleDetailed) ? 320 : ((style == PPDrawStyleSketch) ? 260 : 280);
    CGSize srcSize = image.size;
    if (srcSize.width < 1 || srcSize.height < 1) return @[];

    CGFloat aspect = srcSize.width / srcSize.height;
    int gw = maxGrid;
    int gh = maxGrid;
    if (aspect >= 1.0) {
        gh = MAX(32, (int)round((double)maxGrid / aspect));
    } else {
        gw = MAX(32, (int)round((double)maxGrid * aspect));
    }

    // Fit inside drawRect preserving aspect ratio
    CGFloat scale = MIN(drawRect.size.width / (CGFloat)gw, drawRect.size.height / (CGFloat)gh);
    CGFloat offsetX = drawRect.origin.x + (drawRect.size.width - gw * scale) * 0.5;
    CGFloat offsetY = drawRect.origin.y + (drawRect.size.height - gh * scale) * 0.5;

    // Render RGBA into bitmap on pure white background
    size_t rgbaSize = (size_t)(gw * gh * 4);
    uint8_t *rgba = (uint8_t *)calloc(rgbaSize, 1);
    if (!rgba) return @[];

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba, (size_t)gw, (size_t)gh, 8, (size_t)(gw * 4), cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        free(rgba);
        return @[];
    }

    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, gw, gh));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    UIGraphicsPushContext(ctx);
    // Flip UIKit drawInRect so y=0 is top
    CGContextTranslateCTM(ctx, 0, gh);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    [image drawInRect:CGRectMake(0, 0, gw, gh)];
    UIGraphicsPopContext();
    CGContextRelease(ctx);

    int total = gw * gh;
    uint8_t *gray = (uint8_t *)malloc((size_t)total);
    uint8_t *blur = (uint8_t *)malloc((size_t)total);
    uint8_t *edge = (uint8_t *)calloc((size_t)total, 1);
    if (!gray || !blur || !edge) {
        free(rgba); free(gray); free(blur); free(edge);
        return @[];
    }

    int brightCount = 0;
    for (int i = 0; i < total; i++) {
        uint8_t r = rgba[i * 4 + 0];
        uint8_t g = rgba[i * 4 + 1];
        uint8_t b = rgba[i * 4 + 2];
        uint8_t lum = (uint8_t)((77 * r + 150 * g + 29 * b) >> 8);
        gray[i] = lum;
        if (lum > 210) brightCount++;
    }
    free(rgba);

    // 3x3 light Gaussian blur
    memcpy(blur, gray, (size_t)total);
    for (int y = 1; y < gh - 1; y++) {
        int r0 = (y - 1) * gw, r1 = y * gw, r2 = (y + 1) * gw;
        for (int x = 1; x < gw - 1; x++) {
            int sum = gray[r0 + x - 1] + 2 * gray[r0 + x] + gray[r0 + x + 1]
                    + 2 * gray[r1 + x - 1] + 4 * gray[r1 + x] + 2 * gray[r1 + x + 1]
                    + gray[r2 + x - 1] + 2 * gray[r2 + x] + gray[r2 + x + 1];
            blur[r1 + x] = (uint8_t)(sum >> 4);
        }
    }

    BOOL isLightLineArt = ((float)brightCount / (float)total) > 0.62f;

    if (isLightLineArt) {
        // Direct ink extraction for clean line art / anime sketches (no double outlines)
        uint8_t inkThresh = (style == PPDrawStyleDetailed) ? 200 : 185;
        for (int y = 1; y < gh - 1; y++) {
            int row = y * gw;
            for (int x = 1; x < gw - 1; x++) {
                if (gray[row + x] < inkThresh) {
                    edge[row + x] = 1;
                }
            }
        }
    } else {
        // Sobel edge magnitude + adaptive percentile threshold for full-tone photos
        uint16_t *mag = (uint16_t *)calloc((size_t)total, sizeof(uint16_t));
        int hist[256] = {0};
        if (mag) {
            for (int y = 1; y < gh - 1; y++) {
                int r0 = (y - 1) * gw, r1 = y * gw, r2 = (y + 1) * gw;
                for (int x = 1; x < gw - 1; x++) {
                    int gx = -blur[r0 + x - 1] + blur[r0 + x + 1]
                             - 2 * blur[r1 + x - 1] + 2 * blur[r1 + x + 1]
                             - blur[r2 + x - 1] + blur[r2 + x + 1];
                    int gy = -blur[r0 + x - 1] - 2 * blur[r0 + x] - blur[r0 + x + 1]
                             + blur[r2 + x - 1] + 2 * blur[r2 + x] + blur[r2 + x + 1];
                    int m = (int)sqrtf((float)(gx * gx + gy * gy)) >> 2;
                    if (m > 255) m = 255;
                    mag[r1 + x] = (uint16_t)m;
                    hist[m]++;
                }
            }
            float keepRatio = (style == PPDrawStyleDetailed) ? 0.16f : 0.11f;
            int targetPixels = (int)(total * keepRatio);
            int acc = 0;
            int thresh = 42;
            for (int v = 255; v >= 18; v--) {
                acc += hist[v];
                if (acc >= targetPixels) {
                    thresh = v;
                    break;
                }
            }
            if (thresh < 22) thresh = 22;
            for (int i = 0; i < total; i++) {
                if (mag[i] >= thresh) edge[i] = 1;
            }
            free(mag);
        }
    }

    // Thin edges into 1px crisp centerlines
    pp_zhangSuenThinning(edge, gw, gh);

    // Trace 8-connected paths with direction continuity
    const int dx[8] = { 1, 1, 0, -1, -1, -1, 0, 1 };
    const int dy[8] = { 0, 1, 1, 1, 0, -1, -1, -1 };

    uint8_t *visited = (uint8_t *)calloc((size_t)total, 1);
    NSMutableArray<NSArray<NSValue *> *> *rawContours = [NSMutableArray array];

    if (visited) {
        // Two passes: pass 0 starts from endpoints (degree == 1), pass 1 picks up closed loops
        for (int pass = 0; pass < 2; pass++) {
            for (int y = 1; y < gh - 1; y++) {
                for (int x = 1; x < gw - 1; x++) {
                    int idx = y * gw + x;
                    if (!edge[idx] || visited[idx]) continue;

                    if (pass == 0) {
                        int deg = 0;
                        for (int d = 0; d < 8; d++) {
                            int ni = (y + dy[d]) * gw + (x + dx[d]);
                            if (edge[ni] && !visited[ni]) deg++;
                        }
                        if (deg != 1) continue;
                    }

                    NSMutableArray<NSValue *> *chain = [NSMutableArray array];
                    int cx = x, cy = y;
                    int prevDir = -1;

                    while (YES) {
                        visited[cy * gw + cx] = 1;
                        [chain addObject:[NSValue valueWithCGPoint:CGPointMake(cx, cy)]];

                        int bestDir = -1;
                        int bestScore = -999;
                        for (int d = 0; d < 8; d++) {
                            int nx = cx + dx[d];
                            int ny = cy + dy[d];
                            if (nx <= 0 || nx >= gw - 1 || ny <= 0 || ny >= gh - 1) continue;
                            int ni = ny * gw + nx;
                            if (!edge[ni] || visited[ni]) continue;

                            int score = 10;
                            if (prevDir >= 0) {
                                int diff = abs(d - prevDir);
                                if (diff > 4) diff = 8 - diff;
                                score -= diff * 3;
                            }
                            if (score > bestScore) {
                                bestScore = score;
                                bestDir = d;
                            }
                        }

                        if (bestDir < 0) break;
                        cx += dx[bestDir];
                        cy += dy[bestDir];
                        prevDir = bestDir;
                        if (chain.count > 1200) break;
                    }

                    if (chain.count >= 5) {
                        [rawContours addObject:chain];
                    }
                }
            }
        }
        free(visited);
    }

    // Simplify (Douglas-Peucker) + Chaikin smooth + map to window coordinates
    NSMutableArray<NSArray<NSValue *> *> *contourStrokes = [NSMutableArray array];
    float eps = (style == PPDrawStyleDetailed) ? 0.85f : 1.15f;

    for (NSArray<NSValue *> *chain in rawContours) {
        int n = (int)chain.count;
        PPFPoint *pts = (PPFPoint *)malloc((size_t)n * sizeof(PPFPoint));
        uint8_t *keep = (uint8_t *)calloc((size_t)n, 1);
        if (!pts || !keep) {
            free(pts); free(keep);
            continue;
        }
        for (int i = 0; i < n; i++) {
            CGPoint p = [chain[i] CGPointValue];
            pts[i].x = (float)p.x;
            pts[i].y = (float)p.y;
        }
        keep[0] = 1;
        keep[n - 1] = 1;
        pp_douglasPeucker(pts, 0, n - 1, eps * eps, keep);

        NSMutableArray<NSValue *> *simp = [NSMutableArray array];
        for (int i = 0; i < n; i++) {
            if (keep[i]) {
                [simp addObject:[NSValue valueWithCGPoint:CGPointMake(offsetX + pts[i].x * scale,
                                                                      offsetY + pts[i].y * scale)]];
            }
        }
        free(pts);
        free(keep);

        if (simp.count < 2) continue;

        // 1 pass of Chaikin smoothing for natural hand-drawn curves
        NSMutableArray<NSValue *> *smooth = [NSMutableArray array];
        [smooth addObject:simp.firstObject];
        for (NSUInteger i = 0; i + 1 < simp.count; i++) {
            CGPoint a = [simp[i] CGPointValue];
            CGPoint b = [simp[i + 1] CGPointValue];
            CGPoint q = CGPointMake(a.x * 0.75 + b.x * 0.25, a.y * 0.75 + b.y * 0.25);
            CGPoint r = CGPointMake(a.x * 0.25 + b.x * 0.75, a.y * 0.25 + b.y * 0.75);
            [smooth addObject:[NSValue valueWithCGPoint:q]];
            [smooth addObject:[NSValue valueWithCGPoint:r]];
        }
        [smooth addObject:simp.lastObject];

        // Resample to uniform ~3.5pt spacing so strokes never skip on CALCanvasView
        NSArray<NSValue *> *resampled = [self resampleStroke:smooth step:3.5];
        if (resampled.count >= 2) {
            [contourStrokes addObject:resampled];
        }
    }

    // Artist ordering: longest 35% major outlines first, then nearest-neighbor details
    NSArray<NSArray<NSValue *> *> *sortedByLen = [contourStrokes sortedArrayUsingComparator:^NSComparisonResult(NSArray<NSValue *> *a, NSArray<NSValue *> *b) {
        if (a.count > b.count) return NSOrderedAscending;
        if (a.count < b.count) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    NSUInteger majorCount = MIN(sortedByLen.count, MAX((NSUInteger)12, (NSUInteger)(sortedByLen.count * 0.35)));
    NSMutableArray<NSArray<NSValue *> *> *ordered = [NSMutableArray array];
    for (NSUInteger i = 0; i < majorCount; i++) {
        [ordered addObject:sortedByLen[i]];
    }

    NSMutableArray<NSArray<NSValue *> *> *rest = [NSMutableArray array];
    for (NSUInteger i = majorCount; i < sortedByLen.count; i++) {
        [rest addObject:sortedByLen[i]];
    }

    CGPoint lastPt = ordered.lastObject.lastObject ? [ordered.lastObject.lastObject CGPointValue] : CGPointMake(CGRectGetMidX(drawRect), CGRectGetMidY(drawRect));
    while (rest.count > 0) {
        NSUInteger bestIdx = 0;
        CGFloat bestD2 = CGFLOAT_MAX;
        BOOL reverseBest = NO;
        for (NSUInteger i = 0; i < rest.count; i++) {
            NSArray<NSValue *> *s = rest[i];
            CGPoint pStart = [s.firstObject CGPointValue];
            CGPoint pEnd = [s.lastObject CGPointValue];
            CGFloat d1 = (pStart.x - lastPt.x) * (pStart.x - lastPt.x) + (pStart.y - lastPt.y) * (pStart.y - lastPt.y);
            CGFloat d2 = (pEnd.x - lastPt.x) * (pEnd.x - lastPt.x) + (pEnd.y - lastPt.y) * (pEnd.y - lastPt.y);
            if (d1 < bestD2) {
                bestD2 = d1;
                bestIdx = i;
                reverseBest = NO;
            }
            if (d2 < bestD2) {
                bestD2 = d2;
                bestIdx = i;
                reverseBest = YES;
            }
        }
        NSArray<NSValue *> *chosen = rest[bestIdx];
        [rest removeObjectAtIndex:bestIdx];
        if (reverseBest) {
            chosen = [[chosen reverseObjectEnumerator] allObjects];
        }
        [ordered addObject:chosen];
        lastPt = [chosen.lastObject CGPointValue];
    }

    // Stage 3: Sketch hatching for dark regions (Sketch & Detailed modes)
    if (style == PPDrawStyleSketch || style == PPDrawStyleDetailed) {
        int spacing1 = (style == PPDrawStyleDetailed) ? 5 : 7;
        uint8_t dark1 = isLightLineArt ? 120 : 135;
        NSArray<NSArray<NSValue *> *> *hatch1 = [self hatchStrokesFromGray:blur width:gw height:gh
                                                                 threshold:dark1 spacing:spacing1
                                                                  diagonal:1 offsetX:offsetX offsetY:offsetY scale:scale];
        [ordered addObjectsFromArray:hatch1];

        if (style == PPDrawStyleDetailed || !isLightLineArt) {
            int spacing2 = (style == PPDrawStyleDetailed) ? 6 : 8;
            uint8_t dark2 = 78;
            NSArray<NSArray<NSValue *> *> *hatch2 = [self hatchStrokesFromGray:blur width:gw height:gh
                                                                     threshold:dark2 spacing:spacing2
                                                                      diagonal:-1 offsetX:offsetX offsetY:offsetY scale:scale];
            [ordered addObjectsFromArray:hatch2];
        }
    }

    free(gray);
    free(blur);
    free(edge);

    // Cap total strokes to keep playback snappy and enjoyable
    NSUInteger maxStrokes = (style == PPDrawStyleDetailed) ? 950 : 600;
    if (ordered.count > maxStrokes) {
        return [ordered subarrayWithRange:NSMakeRange(0, maxStrokes)];
    }
    return ordered;
}

+ (NSArray<NSArray<NSValue *> *> *)hatchStrokesFromGray:(const uint8_t *)gray
                                                  width:(int)gw
                                                 height:(int)gh
                                              threshold:(uint8_t)thresh
                                                spacing:(int)spacing
                                               diagonal:(int)dir
                                                offsetX:(CGFloat)offsetX
                                                offsetY:(CGFloat)offsetY
                                                  scale:(CGFloat)scale {
    NSMutableArray<NSArray<NSValue *> *> *strokes = [NSMutableArray array];
    BOOL flip = NO;

    if (dir > 0) {
        // +45 deg lines: x + y = k
        for (int k = 0; k < gw + gh; k += spacing) {
            int xStart = MAX(1, k - (gh - 2));
            int xEnd = MIN(gw - 2, k - 1);
            int segStart = -1;
            for (int x = xStart; x <= xEnd + 1; x++) {
                int y = k - x;
                BOOL dark = (x <= xEnd && y >= 1 && y < gh - 1 && gray[y * gw + x] < thresh);
                if (dark && segStart < 0) {
                    segStart = x;
                } else if (!dark && segStart >= 0) {
                    int segLen = x - segStart;
                    if (segLen >= 4) {
                        CGPoint p1 = CGPointMake(offsetX + segStart * scale, offsetY + (k - segStart) * scale);
                        CGPoint p2 = CGPointMake(offsetX + (x - 1) * scale, offsetY + (k - (x - 1)) * scale);
                        NSArray *raw = flip ? @[[NSValue valueWithCGPoint:p2], [NSValue valueWithCGPoint:p1]]
                                            : @[[NSValue valueWithCGPoint:p1], [NSValue valueWithCGPoint:p2]];
                        [strokes addObject:[self resampleStroke:raw step:5.0]];
                        flip = !flip;
                    }
                    segStart = -1;
                }
            }
        }
    } else {
        // -45 deg lines: y - x = k
        for (int k = -(gw - 2); k < gh; k += spacing) {
            int xStart = MAX(1, 1 - k);
            int xEnd = MIN(gw - 2, (gh - 2) - k);
            int segStart = -1;
            for (int x = xStart; x <= xEnd + 1; x++) {
                int y = x + k;
                BOOL dark = (x <= xEnd && y >= 1 && y < gh - 1 && gray[y * gw + x] < thresh);
                if (dark && segStart < 0) {
                    segStart = x;
                } else if (!dark && segStart >= 0) {
                    int segLen = x - segStart;
                    if (segLen >= 4) {
                        CGPoint p1 = CGPointMake(offsetX + segStart * scale, offsetY + (segStart + k) * scale);
                        CGPoint p2 = CGPointMake(offsetX + (x - 1) * scale, offsetY + ((x - 1) + k) * scale);
                        NSArray *raw = flip ? @[[NSValue valueWithCGPoint:p2], [NSValue valueWithCGPoint:p1]]
                                            : @[[NSValue valueWithCGPoint:p1], [NSValue valueWithCGPoint:p2]];
                        [strokes addObject:[self resampleStroke:raw step:5.0]];
                        flip = !flip;
                    }
                    segStart = -1;
                }
            }
        }
    }
    return strokes;
}

+ (NSArray<NSValue *> *)resampleStroke:(NSArray<NSValue *> *)pts step:(CGFloat)step {
    if (pts.count < 2) return pts;
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    CGPoint prev = [pts.firstObject CGPointValue];
    [out addObject:[NSValue valueWithCGPoint:prev]];

    for (NSUInteger i = 1; i < pts.count; i++) {
        CGPoint curr = [pts[i] CGPointValue];
        CGFloat dx = curr.x - prev.x;
        CGFloat dy = curr.y - prev.y;
        CGFloat dist = hypot(dx, dy);
        if (dist < 0.5) continue;
        int steps = MAX(1, (int)ceil(dist / step));
        for (int s = 1; s <= steps; s++) {
            CGFloat t = (CGFloat)s / (CGFloat)steps;
            [out addObject:[NSValue valueWithCGPoint:CGPointMake(prev.x + dx * t, prev.y + dy * t)]];
        }
        prev = curr;
    }
    return out;
}

@end
