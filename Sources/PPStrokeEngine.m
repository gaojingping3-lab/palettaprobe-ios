#import "PPStrokeEngine.h"
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

@implementation PPStroke
@end

typedef struct {
    float x;
    float y;
} PPFPoint;

typedef struct {
    float r;
    float g;
    float b;
    int count;
} PPColorCluster;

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

static void pp_zhangSuenThinning(uint8_t *img, int w, int h, int maxIters) {
    int minX = w, maxX = 0, minY = h, maxY = 0;
    for (int y = 1; y < h - 1; y++) {
        int row = y * w;
        for (int x = 1; x < w - 1; x++) {
            if (img[row + x]) {
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
            }
        }
    }
    if (minX > maxX || minY > maxY) return;
    minX = MAX(1, minX);
    maxX = MIN(w - 2, maxX);
    minY = MAX(1, minY);
    maxY = MIN(h - 2, maxY);

    uint8_t *marker = (uint8_t *)calloc((size_t)(w * h), 1);
    if (!marker) return;

    for (int iter = 0; iter < maxIters; iter++) {
        int changed = 0;
        for (int step = 0; step < 2; step++) {
            for (int y = minY; y <= maxY; y++) {
                memset(marker + y * w + minX, 0, (size_t)(maxX - minX + 1));
            }
            for (int y = minY; y <= maxY; y++) {
                int row = y * w;
                for (int x = minX; x <= maxX; x++) {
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
            for (int y = minY; y <= maxY; y++) {
                int row = y * w;
                for (int x = minX; x <= maxX; x++) {
                    if (marker[row + x]) img[row + x] = 0;
                }
            }
        }
        if (!changed) break;
    }
    free(marker);
}

static uint8_t *pp_renderImageRGBA(UIImage *image, int gw, int gh) {
    size_t rgbaSize = (size_t)(gw * gh * 4);
    uint8_t *rgba = (uint8_t *)calloc(rgbaSize, 1);
    if (!rgba) return NULL;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba, (size_t)gw, (size_t)gh, 8, (size_t)(gw * 4), cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        free(rgba);
        return NULL;
    }

    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, gw, gh));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    UIGraphicsPushContext(ctx);
    CGContextTranslateCTM(ctx, 0, gh);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    [image drawInRect:CGRectMake(0, 0, gw, gh)];
    UIGraphicsPopContext();
    CGContextRelease(ctx);
    return rgba;
}

static inline int pp_colorDistSq(int r1, int g1, int b1, int r2, int g2, int b2) {
    int dr = r1 - r2;
    int dg = g1 - g2;
    int db = b1 - b2;
    return dr * dr + dg * dg + db * db;
}

static inline void pp_paintDiskOnBuffer(uint8_t *buf, int w, int h, int cx, int cy, int rad, uint8_t r, uint8_t g, uint8_t b) {
    int r2 = rad * rad;
    int y0 = MAX(0, cy - rad);
    int y1 = MIN(h - 1, cy + rad);
    int x0 = MAX(0, cx - rad);
    int x1 = MIN(w - 1, cx + rad);
    for (int y = y0; y <= y1; y++) {
        int dy = y - cy;
        int dy2 = dy * dy;
        int row = y * w;
        for (int x = x0; x <= x1; x++) {
            int dx = x - cx;
            if (dx * dx + dy2 <= r2) {
                int idx = (row + x) * 3;
                buf[idx + 0] = r;
                buf[idx + 1] = g;
                buf[idx + 2] = b;
            }
        }
    }
}

@implementation PPStrokeEngine

+ (PPStroke *)makeStrokeWithPoints:(NSArray<NSValue *> *)pts color:(UIColor *)color sizePx:(CGFloat)sizePx opacity:(CGFloat)opacity {
    PPStroke *s = [[PPStroke alloc] init];
    s.points = pts;
    s.color = color;
    s.brushSizePx = sizePx;
    s.opacity = opacity;
    return s;
}

+ (NSArray<PPStroke *> *)strokesFromImage:(UIImage *)image
                                 drawRect:(CGRect)drawRect
                                    style:(PPDrawStyle)style {
    if (!image || drawRect.size.width < 20 || drawRect.size.height < 20) {
        return @[];
    }
    if (style == PPDrawStyleColor1to1 || style == PPDrawStyleColorUltra) {
        return [self colorStrokesFromImage:image drawRect:drawRect ultra:(style == PPDrawStyleColorUltra)];
    }
    return [self monoStrokesFromImage:image drawRect:drawRect style:style];
}

#pragma mark - Full-Color 1:1 Coarse-to-Fine Engine

+ (NSArray<PPStroke *> *)colorStrokesFromImage:(UIImage *)image
                                      drawRect:(CGRect)drawRect
                                         ultra:(BOOL)ultra {
    CGSize srcSize = image.size;
    if (srcSize.width < 1 || srcSize.height < 1) return @[];

    int maxGrid = ultra ? 220 : 180;
    CGFloat aspect = srcSize.width / srcSize.height;
    int gw = maxGrid;
    int gh = maxGrid;
    if (aspect >= 1.0) {
        gh = MAX(64, (int)round((double)maxGrid / aspect));
    } else {
        gw = MAX(64, (int)round((double)maxGrid * aspect));
    }

    CGFloat scale = MIN(drawRect.size.width / (CGFloat)gw, drawRect.size.height / (CGFloat)gh);
    CGFloat offsetX = drawRect.origin.x + (drawRect.size.width - gw * scale) * 0.5;
    CGFloat offsetY = drawRect.origin.y + (drawRect.size.height - gh * scale) * 0.5;

    uint8_t *rgba = pp_renderImageRGBA(image, gw, gh);
    if (!rgba) return @[];

    int total = gw * gh;
    // Software canvas preview initialized to pure white (255,255,255)
    uint8_t *canvasBuf = (uint8_t *)malloc((size_t)(total * 3));
    uint8_t *labelBuf = (uint8_t *)calloc((size_t)total, 1);
    if (!canvasBuf || !labelBuf) {
        free(rgba); free(canvasBuf); free(labelBuf);
        return @[];
    }
    memset(canvasBuf, 255, (size_t)(total * 3));

    // Step 1: Fast K-Means++ color palette extraction
    int K = ultra ? 32 : 20;
    PPColorCluster *clusters = (PPColorCluster *)calloc((size_t)K, sizeof(PPColorCluster));
    if (!clusters) {
        free(rgba); free(canvasBuf); free(labelBuf);
        return @[];
    }

    // Subsample up to 4000 pixels for fast clustering
    int sampleStep = MAX(1, total / 4000);
    int sampleCount = 0;
    for (int i = 0; i < total; i += sampleStep) sampleCount++;
    int *samples = (int *)malloc((size_t)sampleCount * sizeof(int));
    int si = 0;
    for (int i = 0; i < total && si < sampleCount; i += sampleStep) {
        samples[si++] = i;
    }

    // Seed K-Means++ deterministically
    int firstIdx = samples[sampleCount / 2];
    clusters[0].r = rgba[firstIdx * 4 + 0];
    clusters[0].g = rgba[firstIdx * 4 + 1];
    clusters[0].b = rgba[firstIdx * 4 + 2];

    for (int c = 1; c < K; c++) {
        int bestPix = samples[0];
        int bestDist = -1;
        for (int s = 0; s < sampleCount; s++) {
            int p = samples[s];
            int pr = rgba[p * 4 + 0], pg = rgba[p * 4 + 1], pb = rgba[p * 4 + 2];
            int minD = INT_MAX;
            for (int k = 0; k < c; k++) {
                int d = pp_colorDistSq(pr, pg, pb, (int)clusters[k].r, (int)clusters[k].g, (int)clusters[k].b);
                if (d < minD) minD = d;
            }
            if (minD > bestDist) {
                bestDist = minD;
                bestPix = p;
            }
        }
        clusters[c].r = rgba[bestPix * 4 + 0];
        clusters[c].g = rgba[bestPix * 4 + 1];
        clusters[c].b = rgba[bestPix * 4 + 2];
    }

    // 7 K-Means iterations
    float *sumR = (float *)calloc((size_t)K, sizeof(float));
    float *sumG = (float *)calloc((size_t)K, sizeof(float));
    float *sumB = (float *)calloc((size_t)K, sizeof(float));
    int *cnt = (int *)calloc((size_t)K, sizeof(int));

    for (int iter = 0; iter < 7; iter++) {
        memset(sumR, 0, (size_t)K * sizeof(float));
        memset(sumG, 0, (size_t)K * sizeof(float));
        memset(sumB, 0, (size_t)K * sizeof(float));
        memset(cnt, 0, (size_t)K * sizeof(int));

        for (int s = 0; s < sampleCount; s++) {
            int p = samples[s];
            int pr = rgba[p * 4 + 0], pg = rgba[p * 4 + 1], pb = rgba[p * 4 + 2];
            int bestK = 0;
            int minD = INT_MAX;
            for (int k = 0; k < K; k++) {
                int d = pp_colorDistSq(pr, pg, pb, (int)clusters[k].r, (int)clusters[k].g, (int)clusters[k].b);
                if (d < minD) {
                    minD = d;
                    bestK = k;
                }
            }
            sumR[bestK] += pr;
            sumG[bestK] += pg;
            sumB[bestK] += pb;
            cnt[bestK]++;
        }
        for (int k = 0; k < K; k++) {
            if (cnt[k] > 0) {
                clusters[k].r = sumR[k] / cnt[k];
                clusters[k].g = sumG[k] / cnt[k];
                clusters[k].b = sumB[k] / cnt[k];
                clusters[k].count = cnt[k];
            }
        }
    }
    free(sumR); free(sumG); free(sumB); free(cnt); free(samples);

    // Assign every pixel to nearest cluster & count exact frequencies
    for (int k = 0; k < K; k++) clusters[k].count = 0;
    for (int i = 0; i < total; i++) {
        int pr = rgba[i * 4 + 0], pg = rgba[i * 4 + 1], pb = rgba[i * 4 + 2];
        int bestK = 0;
        int minD = INT_MAX;
        for (int k = 0; k < K; k++) {
            int d = pp_colorDistSq(pr, pg, pb, (int)clusters[k].r, (int)clusters[k].g, (int)clusters[k].b);
            if (d < minD) {
                minD = d;
                bestK = k;
            }
        }
        labelBuf[i] = (uint8_t)bestK;
        clusters[bestK].count++;
    }

    // Order clusters by descending area (paint large backgrounds/base colors first!)
    int *order = (int *)malloc((size_t)K * sizeof(int));
    for (int k = 0; k < K; k++) order[k] = k;
    for (int i = 0; i < K - 1; i++) {
        for (int j = i + 1; j < K; j++) {
            if (clusters[order[j]].count > clusters[order[i]].count) {
                int tmp = order[i]; order[i] = order[j]; order[j] = tmp;
            }
        }
    }

    NSMutableArray<PPStroke *> *allStrokes = [NSMutableArray array];

    // Helper block to emit color-grouped scanline passes with calibrated screen-to-canvas brush scale (~3x)
    // and strict per-pass stroke budgets so Pass 2, Pass 3, and Outlines ALWAYS run!
    void (^emitColorPass)(int rowStep, CGFloat brushPx, CGFloat screenDiameterPt, int minRun, int errorThreshSq, BOOL skipWhite, NSUInteger maxPassStrokes) =
    ^(int rowStep, CGFloat brushPx, CGFloat screenDiameterPt, int minRun, int errorThreshSq, BOOL skipWhite, NSUInteger maxPassStrokes) {
        int paintRad = MAX(1, (int)round((screenDiameterPt * 0.45) / scale));
        NSUInteger added = 0;
        for (int oi = 0; oi < K && added < maxPassStrokes; oi++) {
            int k = order[oi];
            if (clusters[k].count < 6) continue;
            uint8_t cr = (uint8_t)roundf(clusters[k].r);
            uint8_t cg = (uint8_t)roundf(clusters[k].g);
            uint8_t cb = (uint8_t)roundf(clusters[k].b);
            if (skipWhite && cr > 246 && cg > 246 && cb > 246) continue;

            UIColor *uColor = [UIColor colorWithRed:cr / 255.0 green:cg / 255.0 blue:cb / 255.0 alpha:1.0];
            BOOL flip = NO;

            for (int y = rowStep / 2; y < gh && added < maxPassStrokes; y += rowStep) {
                int row = y * gw;
                int runStart = -1;
                for (int x = 0; x <= gw; x++) {
                    BOOL match = NO;
                    if (x < gw && labelBuf[row + x] == k) {
                        if (errorThreshSq <= 0) {
                            match = YES;
                        } else {
                            int bi = (row + x) * 3;
                            int d2 = pp_colorDistSq(cr, cg, cb, canvasBuf[bi], canvasBuf[bi + 1], canvasBuf[bi + 2]);
                            if (d2 >= errorThreshSq) match = YES;
                        }
                    }

                    if (match && runStart < 0) {
                        runStart = x;
                    } else if (!match && runStart >= 0) {
                        int runLen = x - runStart;
                        if (runLen >= minRun) {
                            int xEnd = x - 1;
                            for (int px = runStart; px <= xEnd; px += MAX(1, paintRad)) {
                                pp_paintDiskOnBuffer(canvasBuf, gw, gh, px, y, paintRad, cr, cg, cb);
                            }
                            pp_paintDiskOnBuffer(canvasBuf, gw, gh, xEnd, y, paintRad, cr, cg, cb);

                            // Slight overdraw on ends to compensate for tapered pen tips
                            CGFloat pad = screenDiameterPt * 0.25;
                            CGPoint p1 = CGPointMake(offsetX + runStart * scale - pad, offsetY + y * scale);
                            CGPoint p2 = CGPointMake(offsetX + xEnd * scale + pad, offsetY + y * scale);
                            NSArray *raw = flip ? @[[NSValue valueWithCGPoint:p2], [NSValue valueWithCGPoint:p1]]
                                                : @[[NSValue valueWithCGPoint:p1], [NSValue valueWithCGPoint:p2]];
                            CGFloat ptStep = MAX(2.5, screenDiameterPt * 0.45);
                            NSArray<NSValue *> *pts = [self resampleStroke:raw step:ptStep];
                            [allStrokes addObject:[self makeStrokeWithPoints:pts color:uColor sizePx:brushPx opacity:1.0]];
                            added++;
                            flip = !flip;
                            if (added >= maxPassStrokes) break;
                        }
                        runStart = -1;
                    }
                }
            }
        }
    };

    // Pass 1: Solid coarse base fill (42 canvas px ≈ 14pt on screen, 6.5pt row step -> ZERO white stripes!)
    int step1 = MAX(2, (int)round(6.5 / scale));
    emitColorPass(step1, 42.0, 13.0, 4, 0, YES, ultra ? 900 : 650);

    // Pass 2: Medium detail fill (18 canvas px ≈ 6pt on screen, 3.2pt row step, error-driven)
    int step2 = MAX(1, (int)round(3.2 / scale));
    emitColorPass(step2, 18.0, 5.8, 2, 24 * 24, NO, ultra ? 1200 : 850);

    // Pass 3a: Fine detail & eyes/lips (8.5 canvas px ≈ 2.8pt on screen, 2.0pt row step)
    int step3 = MAX(1, (int)round(2.0 / scale));
    emitColorPass(step3, 8.5, 2.8, 2, (ultra ? 28 * 28 : 34 * 34), NO, ultra ? 1200 : 850);

    free(order);
    free(clusters);
    free(labelBuf);
    free(canvasBuf);
    free(rgba);

    // Pass 3b: Crisp dark outline overlay on top (4.0 canvas px ≈ 1.4pt crisp manga ink!)
    NSArray<PPStroke *> *outlines = [self crispOutlineOverlayFromImage:image drawRect:drawRect];
    [allStrokes addObjectsFromArray:outlines];
    return allStrokes;
}

+ (NSArray<PPStroke *> *)crispOutlineOverlayFromImage:(UIImage *)image drawRect:(CGRect)drawRect {
    // Extract clean strong dark edges only (512px) for final 1:1 sharpening
    CGSize srcSize = image.size;
    int maxGrid = 512;
    CGFloat aspect = srcSize.width / srcSize.height;
    int gw = maxGrid, gh = maxGrid;
    if (aspect >= 1.0) gh = MAX(64, (int)round((double)maxGrid / aspect));
    else gw = MAX(64, (int)round((double)maxGrid * aspect));

    CGFloat scale = MIN(drawRect.size.width / (CGFloat)gw, drawRect.size.height / (CGFloat)gh);
    CGFloat offsetX = drawRect.origin.x + (drawRect.size.width - gw * scale) * 0.5;
    CGFloat offsetY = drawRect.origin.y + (drawRect.size.height - gh * scale) * 0.5;

    uint8_t *rgba = pp_renderImageRGBA(image, gw, gh);
    if (!rgba) return @[];

    int total = gw * gh;
    uint8_t *gray = (uint8_t *)malloc((size_t)total);
    uint8_t *edge = (uint8_t *)calloc((size_t)total, 1);
    if (!gray || !edge) {
        free(rgba); free(gray); free(edge);
        return @[];
    }

    for (int i = 0; i < total; i++) {
        gray[i] = (uint8_t)((77 * rgba[i * 4] + 150 * rgba[i * 4 + 1] + 29 * rgba[i * 4 + 2]) >> 8);
    }
    free(rgba);

    // Only keep dark strong edges (true outlines/eyelashes, avoiding noisy texture)
    for (int y = 1; y < gh - 1; y++) {
        int r0 = (y - 1) * gw, r1 = y * gw, r2 = (y + 1) * gw;
        for (int x = 1; x < gw - 1; x++) {
            if (gray[r1 + x] > 115) continue;
            int gx = -gray[r0 + x - 1] + gray[r0 + x + 1]
                     - 2 * gray[r1 + x - 1] + 2 * gray[r1 + x + 1]
                     - gray[r2 + x - 1] + gray[r2 + x + 1];
            int gy = -gray[r0 + x - 1] - 2 * gray[r0 + x] - gray[r0 + x + 1]
                     + gray[r2 + x - 1] + 2 * gray[r2 + x] + gray[r2 + x + 1];
            int m = (int)sqrtf((float)(gx * gx + gy * gy)) >> 2;
            if (m >= 42 || gray[r1 + x] < 48) {
                edge[r1 + x] = 1;
            }
        }
    }
    free(gray);

    pp_zhangSuenThinning(edge, gw, gh, 10);
    NSArray<NSArray<NSValue *> *> *paths = [self tracePathsFromEdge:edge width:gw height:gh
                                                            offsetX:offsetX offsetY:offsetY scale:scale
                                                                eps:0.55f resampleStep:1.6 minChain:4];
    free(edge);

    UIColor *inkColor = [UIColor colorWithRed:0.08 green:0.07 blue:0.09 alpha:1.0];
    NSMutableArray<PPStroke *> *res = [NSMutableArray array];
    NSUInteger limit = MIN(paths.count, (NSUInteger)650);
    for (NSUInteger i = 0; i < limit; i++) {
        [res addObject:[self makeStrokeWithPoints:paths[i] color:inkColor sizePx:3.8 opacity:0.95]];
    }
    return res;
}

#pragma mark - Monochrome High-Precision Line Art & Sketch Engine

+ (NSArray<PPStroke *> *)monoStrokesFromImage:(UIImage *)image
                                     drawRect:(CGRect)drawRect
                                        style:(PPDrawStyle)style {
    int maxGrid = (style == PPDrawStyleSketch) ? 640 : 768;
    CGSize srcSize = image.size;
    if (srcSize.width < 1 || srcSize.height < 1) return @[];

    CGFloat aspect = srcSize.width / srcSize.height;
    int gw = maxGrid, gh = maxGrid;
    if (aspect >= 1.0) gh = MAX(64, (int)round((double)maxGrid / aspect));
    else gw = MAX(64, (int)round((double)maxGrid * aspect));

    CGFloat scale = MIN(drawRect.size.width / (CGFloat)gw, drawRect.size.height / (CGFloat)gh);
    CGFloat offsetX = drawRect.origin.x + (drawRect.size.width - gw * scale) * 0.5;
    CGFloat offsetY = drawRect.origin.y + (drawRect.size.height - gh * scale) * 0.5;

    uint8_t *rgba = pp_renderImageRGBA(image, gw, gh);
    if (!rgba) return @[];

    int total = gw * gh;
    uint8_t *gray = (uint8_t *)malloc((size_t)total);
    uint8_t *edge = (uint8_t *)calloc((size_t)total, 1);
    uint8_t *solidFill = (uint8_t *)calloc((size_t)total, 1);
    if (!gray || !edge || !solidFill) {
        free(rgba); free(gray); free(edge); free(solidFill);
        return @[];
    }

    int brightCount = 0;
    for (int i = 0; i < total; i++) {
        uint8_t lum = (uint8_t)((77 * rgba[i * 4] + 150 * rgba[i * 4 + 1] + 29 * rgba[i * 4 + 2]) >> 8);
        gray[i] = lum;
        if (lum > 215) brightCount++;
    }
    free(rgba);

    BOOL isLightLineArt = ((float)brightCount / (float)total) > 0.58f;

    if (isLightLineArt) {
        int iw = gw + 1;
        int32_t *integral = (int32_t *)calloc((size_t)(iw * (gh + 1)), sizeof(int32_t));
        if (integral) {
            for (int y = 0; y < gh; y++) {
                int32_t rowSum = 0;
                int gRow = y * gw, iPrev = y * iw, iCurr = (y + 1) * iw;
                for (int x = 0; x < gw; x++) {
                    rowSum += gray[gRow + x];
                    integral[iCurr + x + 1] = integral[iPrev + x + 1] + rowSum;
                }
            }
            int rad = 7;
            for (int y = 1; y < gh - 1; y++) {
                int y0 = MAX(0, y - rad), y1 = MIN(gh - 1, y + rad);
                int r0 = y0 * iw, r1 = (y1 + 1) * iw, row = y * gw;
                for (int x = 1; x < gw - 1; x++) {
                    uint8_t px = gray[row + x];
                    if (px < 178) {
                        edge[row + x] = 1;
                    } else if (px < 242) {
                        int x0 = MAX(0, x - rad), x1 = MIN(gw - 1, x + rad);
                        int area = (x1 - x0 + 1) * (y1 - y0 + 1);
                        int32_t sum = integral[r1 + x1 + 1] - integral[r0 + x1 + 1]
                                    - integral[r1 + x0] + integral[r0 + x0];
                        if ((sum / area) - (int)px >= 13) edge[row + x] = 1;
                    }
                }
            }
            free(integral);
        }

        uint8_t *dark = (uint8_t *)calloc((size_t)total, 1);
        if (dark) {
            for (int i = 0; i < total; i++) if (gray[i] < 105) dark[i] = 1;
            for (int y = 1; y < gh - 1; y++) {
                int row = y * gw;
                for (int x = 1; x < gw - 1; x++) {
                    if (!dark[row + x]) continue;
                    if (dark[row - gw + x - 1] && dark[row - gw + x] && dark[row - gw + x + 1] &&
                        dark[row + x - 1]      &&                        dark[row + x + 1] &&
                        dark[row + gw + x - 1] && dark[row + gw + x] && dark[row + gw + x + 1]) {
                        solidFill[row + x] = 1;
                    }
                }
            }
            free(dark);
        }
    } else {
        uint8_t *blur = (uint8_t *)malloc((size_t)total);
        uint16_t *mag = (uint16_t *)calloc((size_t)total, sizeof(uint16_t));
        int hist[256] = {0};
        if (blur && mag) {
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
            int targetPixels = (int)(total * 0.14f);
            int acc = 0, thresh = 36;
            for (int v = 255; v >= 16; v--) {
                acc += hist[v];
                if (acc >= targetPixels) { thresh = v; break; }
            }
            for (int i = 0; i < total; i++) if (mag[i] >= thresh) edge[i] = 1;
        }
        free(blur); free(mag);
    }

    pp_zhangSuenThinning(edge, gw, gh, 14);
    NSArray<NSArray<NSValue *> *> *ordered = [self tracePathsFromEdge:edge width:gw height:gh
                                                              offsetX:offsetX offsetY:offsetY scale:scale
                                                                  eps:0.42f resampleStep:1.25 minChain:3];

    UIColor *black = [UIColor blackColor];
    NSMutableArray<PPStroke *> *strokes = [NSMutableArray array];
    for (NSArray<NSValue *> *pts in ordered) {
        [strokes addObject:[self makeStrokeWithPoints:pts color:black sizePx:2.2 opacity:1.0]];
    }

    if (isLightLineArt) {
        int fillSpacing = MAX(1, (int)round(1.1 / scale));
        NSArray<NSArray<NSValue *> *> *solidPaths = [self fillPathsFromMask:solidFill width:gw height:gh
                                                                    spacing:fillSpacing
                                                                    offsetX:offsetX offsetY:offsetY scale:scale];
        for (NSArray<NSValue *> *pts in solidPaths) {
            [strokes addObject:[self makeStrokeWithPoints:pts color:black sizePx:2.8 opacity:1.0]];
        }
    }

    if (style == PPDrawStyleSketch) {
        NSArray<NSArray<NSValue *> *> *h1 = [self hatchPathsFromGray:gray width:gw height:gh threshold:130 spacing:11 diagonal:1 offsetX:offsetX offsetY:offsetY scale:scale];
        for (NSArray<NSValue *> *pts in h1) {
            [strokes addObject:[self makeStrokeWithPoints:pts color:black sizePx:1.8 opacity:0.75]];
        }
        if (!isLightLineArt) {
            NSArray<NSArray<NSValue *> *> *h2 = [self hatchPathsFromGray:gray width:gw height:gh threshold:75 spacing:13 diagonal:-1 offsetX:offsetX offsetY:offsetY scale:scale];
            for (NSArray<NSValue *> *pts in h2) {
                [strokes addObject:[self makeStrokeWithPoints:pts color:black sizePx:1.8 opacity:0.75]];
            }
        }
    }

    free(gray); free(edge); free(solidFill);
    if (strokes.count > 4000) return [strokes subarrayWithRange:NSMakeRange(0, 4000)];
    return strokes;
}

#pragma mark - Shared Path Tracing & Resampling Helpers

+ (NSArray<NSArray<NSValue *> *> *)tracePathsFromEdge:(const uint8_t *)edge
                                                width:(int)gw
                                               height:(int)gh
                                              offsetX:(CGFloat)offsetX
                                              offsetY:(CGFloat)offsetY
                                                scale:(CGFloat)scale
                                                  eps:(float)eps
                                         resampleStep:(CGFloat)resampleStep
                                             minChain:(NSUInteger)minChain {
    const int dx[8] = { 1, 1, 0, -1, -1, -1, 0, 1 };
    const int dy[8] = { 0, 1, 1, 1, 0, -1, -1, -1 };
    int total = gw * gh;
    uint8_t *visited = (uint8_t *)calloc((size_t)total, 1);
    NSMutableArray<NSArray<NSValue *> *> *rawContours = [NSMutableArray array];

    if (visited) {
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
                    int cx = x, cy = y, prevDir = -1;
                    while (YES) {
                        visited[cy * gw + cx] = 1;
                        [chain addObject:[NSValue valueWithCGPoint:CGPointMake(cx, cy)]];
                        int bestDir = -1, bestScore = -999;
                        for (int d = 0; d < 8; d++) {
                            int nx = cx + dx[d], ny = cy + dy[d];
                            if (nx <= 0 || nx >= gw - 1 || ny <= 0 || ny >= gh - 1) continue;
                            int ni = ny * gw + nx;
                            if (!edge[ni] || visited[ni]) continue;
                            int score = 12;
                            if (prevDir >= 0) {
                                int diff = abs(d - prevDir);
                                if (diff > 4) diff = 8 - diff;
                                score -= diff * 4;
                            }
                            if (score > bestScore) { bestScore = score; bestDir = d; }
                        }
                        if (bestDir < 0) break;
                        cx += dx[bestDir]; cy += dy[bestDir]; prevDir = bestDir;
                        if (chain.count > 2400) break;
                    }
                    if (chain.count >= minChain) [rawContours addObject:chain];
                }
            }
        }
        free(visited);
    }

    NSMutableArray<NSArray<NSValue *> *> *contourStrokes = [NSMutableArray array];
    for (NSArray<NSValue *> *chain in rawContours) {
        int n = (int)chain.count;
        PPFPoint *pts = (PPFPoint *)malloc((size_t)n * sizeof(PPFPoint));
        uint8_t *keep = (uint8_t *)calloc((size_t)n, 1);
        if (!pts || !keep) { free(pts); free(keep); continue; }
        for (int i = 0; i < n; i++) {
            CGPoint p = [chain[i] CGPointValue];
            pts[i].x = (float)p.x; pts[i].y = (float)p.y;
        }
        keep[0] = 1; keep[n - 1] = 1;
        pp_douglasPeucker(pts, 0, n - 1, eps * eps, keep);

        NSMutableArray<NSValue *> *simp = [NSMutableArray array];
        for (int i = 0; i < n; i++) {
            if (keep[i]) {
                [simp addObject:[NSValue valueWithCGPoint:CGPointMake(offsetX + pts[i].x * scale,
                                                                      offsetY + pts[i].y * scale)]];
            }
        }
        free(pts); free(keep);
        if (simp.count < 2) continue;

        NSMutableArray<NSValue *> *smooth = [NSMutableArray array];
        [smooth addObject:simp.firstObject];
        for (NSUInteger i = 0; i + 1 < simp.count; i++) {
            CGPoint a = [simp[i] CGPointValue], b = [simp[i + 1] CGPointValue];
            [smooth addObject:[NSValue valueWithCGPoint:CGPointMake(a.x * 0.75 + b.x * 0.25, a.y * 0.75 + b.y * 0.25)]];
            [smooth addObject:[NSValue valueWithCGPoint:CGPointMake(a.x * 0.25 + b.x * 0.75, a.y * 0.25 + b.y * 0.75)]];
        }
        [smooth addObject:simp.lastObject];

        NSArray<NSValue *> *resampled = [self resampleStroke:smooth step:resampleStep];
        if (resampled.count >= 2) [contourStrokes addObject:resampled];
    }

    NSArray<NSArray<NSValue *> *> *sortedByLen = [contourStrokes sortedArrayUsingComparator:^NSComparisonResult(NSArray<NSValue *> *a, NSArray<NSValue *> *b) {
        if (a.count > b.count) return NSOrderedAscending;
        if (a.count < b.count) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    NSUInteger majorCount = MIN(sortedByLen.count, MAX((NSUInteger)20, (NSUInteger)(sortedByLen.count * 0.28)));
    NSMutableArray<NSArray<NSValue *> *> *ordered = [NSMutableArray array];
    for (NSUInteger i = 0; i < majorCount; i++) [ordered addObject:sortedByLen[i]];

    NSMutableArray<NSArray<NSValue *> *> *rest = [NSMutableArray array];
    for (NSUInteger i = majorCount; i < sortedByLen.count; i++) [rest addObject:sortedByLen[i]];

    CGPoint lastPt = ordered.lastObject.lastObject ? [ordered.lastObject.lastObject CGPointValue] : CGPointZero;
    while (rest.count > 0) {
        NSUInteger bestIdx = 0;
        CGFloat bestD2 = CGFLOAT_MAX;
        BOOL reverseBest = NO;
        for (NSUInteger i = 0; i < rest.count; i++) {
            NSArray<NSValue *> *s = rest[i];
            CGPoint pStart = [s.firstObject CGPointValue], pEnd = [s.lastObject CGPointValue];
            CGFloat d1 = (pStart.x - lastPt.x) * (pStart.x - lastPt.x) + (pStart.y - lastPt.y) * (pStart.y - lastPt.y);
            CGFloat d2 = (pEnd.x - lastPt.x) * (pEnd.x - lastPt.x) + (pEnd.y - lastPt.y) * (pEnd.y - lastPt.y);
            if (d1 < bestD2) { bestD2 = d1; bestIdx = i; reverseBest = NO; }
            if (d2 < bestD2) { bestD2 = d2; bestIdx = i; reverseBest = YES; }
        }
        NSArray<NSValue *> *chosen = rest[bestIdx];
        [rest removeObjectAtIndex:bestIdx];
        if (reverseBest) chosen = [[chosen reverseObjectEnumerator] allObjects];
        [ordered addObject:chosen];
        lastPt = [chosen.lastObject CGPointValue];
    }
    return ordered;
}

+ (NSArray<NSArray<NSValue *> *> *)fillPathsFromMask:(const uint8_t *)mask
                                               width:(int)gw
                                              height:(int)gh
                                             spacing:(int)spacing
                                             offsetX:(CGFloat)offsetX
                                             offsetY:(CGFloat)offsetY
                                               scale:(CGFloat)scale {
    NSMutableArray<NSArray<NSValue *> *> *strokes = [NSMutableArray array];
    BOOL flip = NO;
    for (int k = 0; k < gw + gh; k += spacing) {
        int xStart = MAX(1, k - (gh - 2)), xEnd = MIN(gw - 2, k - 1), segStart = -1;
        for (int x = xStart; x <= xEnd + 1; x++) {
            int y = k - x;
            BOOL on = (x <= xEnd && y >= 1 && y < gh - 1 && mask[y * gw + x] != 0);
            if (on && segStart < 0) segStart = x;
            else if (!on && segStart >= 0) {
                if (x - segStart >= 2) {
                    CGPoint p1 = CGPointMake(offsetX + segStart * scale, offsetY + (k - segStart) * scale);
                    CGPoint p2 = CGPointMake(offsetX + (x - 1) * scale, offsetY + (k - (x - 1)) * scale);
                    NSArray *raw = flip ? @[[NSValue valueWithCGPoint:p2], [NSValue valueWithCGPoint:p1]]
                                        : @[[NSValue valueWithCGPoint:p1], [NSValue valueWithCGPoint:p2]];
                    [strokes addObject:[self resampleStroke:raw step:1.8]];
                    flip = !flip;
                }
                segStart = -1;
            }
        }
    }
    return strokes;
}

+ (NSArray<NSArray<NSValue *> *> *)hatchPathsFromGray:(const uint8_t *)gray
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
        for (int k = 0; k < gw + gh; k += spacing) {
            int xStart = MAX(1, k - (gh - 2)), xEnd = MIN(gw - 2, k - 1), segStart = -1;
            for (int x = xStart; x <= xEnd + 1; x++) {
                int y = k - x;
                BOOL dark = (x <= xEnd && y >= 1 && y < gh - 1 && gray[y * gw + x] < thresh);
                if (dark && segStart < 0) segStart = x;
                else if (!dark && segStart >= 0) {
                    if (x - segStart >= 5) {
                        CGPoint p1 = CGPointMake(offsetX + segStart * scale, offsetY + (k - segStart) * scale);
                        CGPoint p2 = CGPointMake(offsetX + (x - 1) * scale, offsetY + (k - (x - 1)) * scale);
                        NSArray *raw = flip ? @[[NSValue valueWithCGPoint:p2], [NSValue valueWithCGPoint:p1]]
                                            : @[[NSValue valueWithCGPoint:p1], [NSValue valueWithCGPoint:p2]];
                        [strokes addObject:[self resampleStroke:raw step:2.5]];
                        flip = !flip;
                    }
                    segStart = -1;
                }
            }
        }
    } else {
        for (int k = -(gw - 2); k < gh; k += spacing) {
            int xStart = MAX(1, 1 - k), xEnd = MIN(gw - 2, (gh - 2) - k), segStart = -1;
            for (int x = xStart; x <= xEnd + 1; x++) {
                int y = x + k;
                BOOL dark = (x <= xEnd && y >= 1 && y < gh - 1 && gray[y * gw + x] < thresh);
                if (dark && segStart < 0) segStart = x;
                else if (!dark && segStart >= 0) {
                    if (x - segStart >= 5) {
                        CGPoint p1 = CGPointMake(offsetX + segStart * scale, offsetY + (segStart + k) * scale);
                        CGPoint p2 = CGPointMake(offsetX + (x - 1) * scale, offsetY + ((x - 1) + k) * scale);
                        NSArray *raw = flip ? @[[NSValue valueWithCGPoint:p2], [NSValue valueWithCGPoint:p1]]
                                            : @[[NSValue valueWithCGPoint:p1], [NSValue valueWithCGPoint:p2]];
                        [strokes addObject:[self resampleStroke:raw step:2.5]];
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
        CGFloat dx = curr.x - prev.x, dy = curr.y - prev.y;
        CGFloat dist = hypot(dx, dy);
        if (dist < 0.35) continue;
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
