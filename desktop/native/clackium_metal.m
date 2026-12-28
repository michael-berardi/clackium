// Clackium macOS Metal GPU Compute Kernels & Hardware Media Capability Probe.
// Zero-copy unified-memory Metal compute path on Apple Silicon for high-res (>= 1 MP)
// downscaling and fused glass/rounded-rect compositing.

#import "clackium_metal.h"
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

NS_ASSUME_NONNULL_BEGIN

static const uint64_t CKMetalMinDownscalePixels = 1000000ULL;  // 1 MP threshold gate
static const uint64_t CKMetalMaxPixels = 64000000ULL;          // 64 MP safety ceiling (~256 MiB)
static const size_t CKMetalMaxRetainedScratchBytes = 64ULL * 1024ULL * 1024ULL; // 64 MiB

// Source pixel format tags decoded directly inside the GPU shader (zero CPU swizzle):
// 0 = RGBA premul, 1 = BGRA premul, 2 = RGBX opaque, 3 = BGRX opaque
typedef struct {
    uint32_t srcW;
    uint32_t srcH;
    uint32_t srcStridePx;
    uint32_t srcFmt;
    uint32_t dstW;
    uint32_t dstH;
} CKDownscaleParams;

typedef struct {
    uint32_t outW;
    uint32_t outH;
    uint32_t pageSrcW;
    uint32_t pageSrcH;
    uint32_t pageStridePx;
    uint32_t pageFmt;
    uint32_t chromeSrcW;
    uint32_t chromeSrcH;
    uint32_t chromeStridePx;
    uint32_t chromeFmt;
    float pageX;
    float pageY;
    float pageW;
    float pageH;
    float cornerRadiusPx;
    uint32_t darkBackdrop;
    uint32_t hasPage;
    uint32_t hasChrome;
    uint32_t chromeOnTop;
} CKCompositeParams;

static NSString *const CKMetalKernelSource = @""
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"struct CKDownscaleParams {\n"
"    uint srcW;\n"
"    uint srcH;\n"
"    uint srcStridePx;\n"
"    uint srcFmt;\n"
"    uint dstW;\n"
"    uint dstH;\n"
"};\n"
"\n"
"struct CKCompositeParams {\n"
"    uint outW;\n"
"    uint outH;\n"
"    uint pageSrcW;\n"
"    uint pageSrcH;\n"
"    uint pageStridePx;\n"
"    uint pageFmt;\n"
"    uint chromeSrcW;\n"
"    uint chromeSrcH;\n"
"    uint chromeStridePx;\n"
"    uint chromeFmt;\n"
"    float pageX;\n"
"    float pageY;\n"
"    float pageW;\n"
"    float pageH;\n"
"    float cornerRadiusPx;\n"
"    uint darkBackdrop;\n"
"    uint hasPage;\n"
"    uint hasChrome;\n"
"    uint chromeOnTop;\n"
"};\n"
"\n"
"static inline float4 loadPx(uchar4 raw, uint fmt) {\n"
"    float4 c = float4(raw);\n"
"    if (fmt == 1u) return float4(c.b, c.g, c.r, c.a);\n"
"    if (fmt == 2u) return float4(c.r, c.g, c.b, 255.0f);\n"
"    if (fmt == 3u) return float4(c.b, c.g, c.r, 255.0f);\n"
"    return c;\n"
"}\n"
"\n"
"static inline float4 sampleBox(device const uchar4 *src, uint srcW, uint srcH, uint stridePx, uint fmt,\n"
"                               float x0, float y0, float x1, float y1) {\n"
"    float cx0 = clamp(x0, 0.0f, float(srcW));\n"
"    float cy0 = clamp(y0, 0.0f, float(srcH));\n"
"    float cx1 = clamp(x1, 0.0f, float(srcW));\n"
"    float cy1 = clamp(y1, 0.0f, float(srcH));\n"
"    int ix0 = clamp(int(floor(cx0)), 0, int(srcW) - 1);\n"
"    int iy0 = clamp(int(floor(cy0)), 0, int(srcH) - 1);\n"
"    int ix1 = clamp(max(ix0, min(int(ceil(cx1)), int(srcW)) - 1), 0, int(srcW) - 1);\n"
"    int iy1 = clamp(max(iy0, min(int(ceil(cy1)), int(srcH)) - 1), 0, int(srcH) - 1);\n"
"    int stepX = max(1, (ix1 - ix0 + 1) / 16);\n"
"    int stepY = max(1, (iy1 - iy0 + 1) / 16);\n"
"    float4 acc = float4(0.0f);\n"
"    float wSum = 0.0f;\n"
"    for (int y = iy0; y <= iy1; y += stepY) {\n"
"        float wy = (stepY == 1) ? max(0.0f, min(cy1, float(y + 1)) - max(cy0, float(y))) : 1.0f;\n"
"        if (wy <= 0.0f) continue;\n"
"        uint rowOff = uint(y) * stridePx;\n"
"        for (int x = ix0; x <= ix1; x += stepX) {\n"
"            float wx = (stepX == 1) ? max(0.0f, min(cx1, float(x + 1)) - max(cx0, float(x))) : 1.0f;\n"
"            if (wx <= 0.0f) continue;\n"
"            float w = wx * wy;\n"
"            acc += loadPx(src[rowOff + uint(x)], fmt) * w;\n"
"            wSum += w;\n"
"        }\n"
"    }\n"
"    return (wSum > 0.0f) ? (acc / (wSum * 255.0f)) : float4(0.0f);\n"
"}\n"
"\n"
"static inline float4 sampleBilinear(device const uchar4 *src, uint srcW, uint srcH, uint stridePx, uint fmt, float u, float v) {\n"
"    float fx = clamp(u * float(srcW) - 0.5f, 0.0f, float(srcW - 1));\n"
"    float fy = clamp(v * float(srcH) - 0.5f, 0.0f, float(srcH - 1));\n"
"    uint x0 = uint(floor(fx));\n"
"    uint y0 = uint(floor(fy));\n"
"    uint x1 = min(x0 + 1u, srcW - 1u);\n"
"    uint y1 = min(y0 + 1u, srcH - 1u);\n"
"    float tx = fx - float(x0);\n"
"    float ty = fy - float(y0);\n"
"    float4 c00 = loadPx(src[y0 * stridePx + x0], fmt);\n"
"    float4 c10 = loadPx(src[y0 * stridePx + x1], fmt);\n"
"    float4 c01 = loadPx(src[y1 * stridePx + x0], fmt);\n"
"    float4 c11 = loadPx(src[y1 * stridePx + x1], fmt);\n"
"    return mix(mix(c00, c10, tx), mix(c01, c11, tx), ty) / 255.0f;\n"
"}\n"
"\n"
"static inline uchar4 packRGBA8(float4 c) {\n"
"    float4 q = clamp(c, 0.0f, 1.0f) * 255.0f + 0.5f;\n"
"    return uchar4(uchar(q.r), uchar(q.g), uchar(q.b), uchar(q.a));\n"
"}\n"
"\n"
"static inline float sdRoundedRect(float2 p, float2 halfSize, float radius) {\n"
"    float r = clamp(radius, 0.0f, min(halfSize.x, halfSize.y));\n"
"    float2 q = abs(p) - (halfSize - float2(r));\n"
"    return length(max(q, float2(0.0f))) + min(max(q.x, q.y), 0.0f) - r;\n"
"}\n"
"\n"
"kernel void ck_downscale_box_rgba8(device const uchar4 *src [[buffer(0)]],\n"
"                                   device uchar4 *dst [[buffer(1)]],\n"
"                                   constant CKDownscaleParams &p [[buffer(2)]],\n"
"                                   uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x >= p.dstW || gid.y >= p.dstH) return;\n"
"    float sx = float(p.srcW) / float(p.dstW);\n"
"    float sy = float(p.srcH) / float(p.dstH);\n"
"    float x0 = float(gid.x) * sx;\n"
"    float y0 = float(gid.y) * sy;\n"
"    float4 col = sampleBox(src, p.srcW, p.srcH, p.srcStridePx, p.srcFmt, x0, y0, x0 + sx, y0 + sy);\n"
"    dst[gid.y * p.dstW + gid.x] = packRGBA8(col);\n"
"}\n"
"\n"
"static inline float4 sampleChromeLayer(device const uchar4 *chromeSrc, constant CKCompositeParams &p, uint2 gid, float fx, float fy) {\n"
"    float scaleX = float(p.chromeSrcW) / float(p.outW);\n"
"    float scaleY = float(p.chromeSrcH) / float(p.outH);\n"
"    if (scaleX > 1.05f || scaleY > 1.05f) {\n"
"        float sx0 = float(gid.x) * scaleX;\n"
"        float sy0 = float(gid.y) * scaleY;\n"
"        return sampleBox(chromeSrc, p.chromeSrcW, p.chromeSrcH, p.chromeStridePx, p.chromeFmt, sx0, sy0, sx0 + scaleX, sy0 + scaleY);\n"
"    }\n"
"    return sampleBilinear(chromeSrc, p.chromeSrcW, p.chromeSrcH, p.chromeStridePx, p.chromeFmt, fx / float(p.outW), fy / float(p.outH));\n"
"}\n"
"\n"
"static inline float4 samplePageLayer(device const uchar4 *pageSrc, constant CKCompositeParams &p, float fx, float fy, thread float &outMask) {\n"
"    outMask = 0.0f;\n"
"    float rx = fx - p.pageX;\n"
"    float ry = fy - p.pageY;\n"
"    if (rx < -1.0f || rx > p.pageW + 1.0f || ry < -1.0f || ry > p.pageH + 1.0f) return float4(0.0f);\n"
"    float2 halfSz = float2(p.pageW * 0.5f, p.pageH * 0.5f);\n"
"    float sd = sdRoundedRect(float2(rx, ry) - halfSz, halfSz, p.cornerRadiusPx);\n"
"    float mask = clamp(0.5f - sd, 0.0f, 1.0f);\n"
"    if (mask <= 0.0f) return float4(0.0f);\n"
"    outMask = mask;\n"
"    float scaleX = float(p.pageSrcW) / p.pageW;\n"
"    float scaleY = float(p.pageSrcH) / p.pageH;\n"
"    float4 pc;\n"
"    if (scaleX > 1.05f || scaleY > 1.05f) {\n"
"        float sx0 = (rx - 0.5f) * scaleX;\n"
"        float sy0 = (ry - 0.5f) * scaleY;\n"
"        pc = sampleBox(pageSrc, p.pageSrcW, p.pageSrcH, p.pageStridePx, p.pageFmt, sx0, sy0, sx0 + scaleX, sy0 + scaleY);\n"
"    } else {\n"
"        pc = sampleBilinear(pageSrc, p.pageSrcW, p.pageSrcH, p.pageStridePx, p.pageFmt, rx / p.pageW, ry / p.pageH);\n"
"    }\n"
"    return pc * mask;\n"
"}\n"
"\n"
"kernel void ck_composite_glass_rgba8(device const uchar4 *pageSrc [[buffer(0)]],\n"
"                                     device const uchar4 *chromeSrc [[buffer(1)]],\n"
"                                     device uchar4 *dst [[buffer(2)]],\n"
"                                     constant CKCompositeParams &p [[buffer(3)]],\n"
"                                     uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x >= p.outW || gid.y >= p.outH) return;\n"
"    float fx = float(gid.x) + 0.5f;\n"
"    float fy = float(gid.y) + 0.5f;\n"
"    float grad = fy / max(1.0f, float(p.outH));\n"
"    float4 outCol = (p.darkBackdrop != 0u)\n"
"        ? float4(mix(float3(0.095f, 0.100f, 0.128f), float3(0.075f, 0.080f, 0.102f), grad), 1.0f)\n"
"        : float4(mix(float3(0.945f, 0.952f, 0.968f), float3(0.905f, 0.916f, 0.940f), grad), 1.0f);\n"
"\n"
"    bool doPage = (p.hasPage != 0u && p.pageSrcW > 0u && p.pageSrcH > 0u && p.pageW > 0.5f && p.pageH > 0.5f);\n"
"    bool doChrome = (p.hasChrome != 0u && p.chromeSrcW > 0u && p.chromeSrcH > 0u);\n"
"\n"
"    if (p.chromeOnTop == 0u) {\n"
"        if (doChrome) {\n"
"            float4 cc = sampleChromeLayer(chromeSrc, p, gid, fx, fy);\n"
"            outCol = cc + outCol * (1.0f - cc.a);\n"
"        }\n"
"        if (doPage) {\n"
"            float mask = 0.0f;\n"
"            float4 pc = samplePageLayer(pageSrc, p, fx, fy, mask);\n"
"            if (mask > 0.0f) outCol = pc + outCol * (1.0f - pc.a);\n"
"        }\n"
"    } else {\n"
"        if (doPage) {\n"
"            float mask = 0.0f;\n"
"            float4 pc = samplePageLayer(pageSrc, p, fx, fy, mask);\n"
"            if (mask > 0.0f) outCol = pc + outCol * (1.0f - pc.a);\n"
"        }\n"
"        if (doChrome) {\n"
"            float4 cc = sampleChromeLayer(chromeSrc, p, gid, fx, fy);\n"
"            outCol = cc + outCol * (1.0f - cc.a);\n"
"        }\n"
"    }\n"
"    dst[gid.y * p.outW + gid.x] = packRGBA8(outCol);\n"
"}\n";

typedef struct {
    BOOL initialized;
    BOOL available;
} CKMetalInitFlags;

static pthread_mutex_t gMetalMutex = PTHREAD_MUTEX_INITIALIZER;
static CKMetalInitFlags gMetalFlags = { NO, NO };
static id<MTLDevice> _Nullable gMetalDevice = nil;
static id<MTLCommandQueue> _Nullable gMetalQueue = nil;
static id<MTLComputePipelineState> _Nullable gDownscalePipe = nil;
static id<MTLComputePipelineState> _Nullable gCompositePipe = nil;
static id<MTLBuffer> _Nullable gScratchSrc = nil;
static id<MTLBuffer> _Nullable gScratchAux = nil;

static id<MTLDevice> _Nullable CKCreateDefaultMetalDevice(void) {
    typedef id<MTLDevice> (*CreateDeviceFn)(void);
    static CreateDeviceFn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_LAZY | RTLD_LOCAL);
        if (handle) fn = (CreateDeviceFn)dlsym(handle, "MTLCreateSystemDefaultDevice");
    });
    return fn ? fn() : nil;
}

static BOOL CKMetalEnsureInitLocked(void) {
    if (gMetalFlags.initialized) return gMetalFlags.available;
    gMetalFlags.initialized = YES;
    gMetalFlags.available = NO;
    @autoreleasepool {
        id<MTLDevice> dev = CKCreateDefaultMetalDevice();
        if (!dev) return NO;
        id<MTLCommandQueue> q = [dev newCommandQueue];
        if (!q) return NO;
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:CKMetalKernelSource options:nil error:&err];
        if (!lib) return NO;
        id<MTLFunction> fnDown = [lib newFunctionWithName:@"ck_downscale_box_rgba8"];
        id<MTLFunction> fnComp = [lib newFunctionWithName:@"ck_composite_glass_rgba8"];
        if (!fnDown || !fnComp) return NO;
        id<MTLComputePipelineState> pDown = [dev newComputePipelineStateWithFunction:fnDown error:&err];
        if (!pDown) return NO;
        id<MTLComputePipelineState> pComp = [dev newComputePipelineStateWithFunction:fnComp error:&err];
        if (!pComp) return NO;
        gMetalDevice = dev;
        gMetalQueue = q;
        gDownscalePipe = pDown;
        gCompositePipe = pComp;
        gMetalFlags.available = YES;
    }
    return gMetalFlags.available;
}

static id<MTLBuffer> _Nullable CKMetalScratchLocked(id<MTLBuffer> _Nullable __strong *slot, size_t bytes) {
    if (bytes == 0) bytes = 16;
    if (*slot && (*slot).length >= bytes) return *slot;
    id<MTLBuffer> buf = [gMetalDevice newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    if (!buf) return nil;
    if (bytes <= CKMetalMaxRetainedScratchBytes) *slot = buf;
    return buf;
}

void CKMetalPurgeCaches(void) {
    pthread_mutex_lock(&gMetalMutex);
    gScratchSrc = nil;
    gScratchAux = nil;
    pthread_mutex_unlock(&gMetalMutex);
}

static CGColorSpaceRef CKMetalSRGBColorSpace(void) {
    static CGColorSpaceRef cs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    });
    return cs;
}

// Fast direct-pixel path avoiding CGContextDrawImage CPU rasterization for standard 32bpp sRGB CGImages.
static id<MTLBuffer> _Nullable CKMetalAcquireSourceLocked(CGImageRef img,
                                                          id<MTLBuffer> _Nullable __strong *slot,
                                                          CGColorSpaceRef cs,
                                                          uint32_t *outStridePx,
                                                          uint32_t *outFmt) {
    size_t w = CGImageGetWidth(img);
    size_t h = CGImageGetHeight(img);
    if (w == 0 || h == 0) return nil;

    size_t bpc = CGImageGetBitsPerComponent(img);
    size_t bpp = CGImageGetBitsPerPixel(img);
    size_t bpr = CGImageGetBytesPerRow(img);
    CGBitmapInfo bi = CGImageGetBitmapInfo(img);
    CGImageAlphaInfo alpha = (CGImageAlphaInfo)(bi & kCGBitmapAlphaInfoMask);
    CGBitmapInfo order = (bi & kCGBitmapByteOrderMask);
    CGColorSpaceRef imgCS = CGImageGetColorSpace(img);
    CFStringRef name = imgCS ? CGColorSpaceGetName(imgCS) : NULL;
    BOOL isSRGB = name && CFEqual(name, kCGColorSpaceSRGB);

    int directFmt = -1;
    if (bpc == 8 && bpp == 32 && (bpr % 4 == 0) && bpr >= w * 4 && isSRGB) {
        if (order == kCGBitmapByteOrderDefault || order == kCGBitmapByteOrder32Big) {
            if (alpha == kCGImageAlphaPremultipliedLast) directFmt = 0;
            else if (alpha == kCGImageAlphaNoneSkipLast) directFmt = 2;
        } else if (order == kCGBitmapByteOrder32Little) {
            if (alpha == kCGImageAlphaPremultipliedFirst) directFmt = 1;
            else if (alpha == kCGImageAlphaNoneSkipFirst) directFmt = 3;
        }
    }

    if (directFmt >= 0) {
        CGDataProviderRef prov = CGImageGetDataProvider(img);
        CFDataRef raw = prov ? CGDataProviderCopyData(prov) : NULL;
        if (raw) {
            size_t need = bpr * h;
            size_t len = (size_t)CFDataGetLength(raw);
            const uint8_t *ptr = CFDataGetBytePtr(raw);
            if (ptr && len >= need) {
                id<MTLBuffer> buf = CKMetalScratchLocked(slot, need);
                if (buf) {
                    memcpy(buf.contents, ptr, need);
                    CFRelease(raw);
                    *outStridePx = (uint32_t)(bpr / 4);
                    *outFmt = (uint32_t)directFmt;
                    return buf;
                }
            }
            CFRelease(raw);
        }
    }

    // Fallback: rasterize exotic color spaces / non-32bpp formats into RGBA8 premul.
    size_t dstBpr = w * 4;
    if (h > SIZE_MAX / dstBpr) return nil;
    id<MTLBuffer> buf = CKMetalScratchLocked(slot, dstBpr * h);
    if (!buf) return nil;
    CGBitmapInfo dstBi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big;
    CGContextRef ctx = CGBitmapContextCreate(buf.contents, w, h, 8, dstBpr, cs, dstBi);
    if (!ctx) return nil;
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), img);
    CGContextRelease(ctx);
    *outStridePx = (uint32_t)w;
    *outFmt = 0u;
    return buf;
}

static void CKMetalReleaseMTLBufferCallback(void * _Nullable info, const void *data, size_t size) {
    (void)data; (void)size;
    if (info) CFRelease(info);
}

// Zero-copy unified-memory output: CGImage directly wraps the Metal shared buffer!
static CGImageRef _Nullable CKMetalWrapOutputBufferAsCGImage(id<MTLBuffer> dstBuf, size_t w, size_t h, CGColorSpaceRef cs) {
    if (!dstBuf || w == 0 || h == 0) return NULL;
    size_t bpr = w * 4;
    if (h > SIZE_MAX / bpr) return NULL;
    size_t total = bpr * h;
    if (dstBuf.length < total) return NULL;
    void *retained = (void *)CFBridgingRetain(dstBuf);
    CGDataProviderRef provider = CGDataProviderCreateWithData(retained, dstBuf.contents, total, CKMetalReleaseMTLBufferCallback);
    if (!provider) {
        CFRelease(retained);
        return NULL;
    }
    CGBitmapInfo bi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big;
    CGImageRef out = CGImageCreate(w, h, 8, 32, bpr, cs, bi, provider, NULL, true, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return out;
}

BOOL CKMetalIsAvailable(void) {
    pthread_mutex_lock(&gMetalMutex);
    BOOL ok = CKMetalEnsureInitLocked();
    pthread_mutex_unlock(&gMetalMutex);
    return ok;
}

NSString *CKMetalDeviceName(void) {
    pthread_mutex_lock(&gMetalMutex);
    NSString *name = CKMetalEnsureInitLocked() ? (gMetalDevice.name ?: @"") : @"";
    pthread_mutex_unlock(&gMetalMutex);
    return name;
}

NSDictionary *CKHardwareDecodeCapabilities(void) {
    static NSDictionary *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        typedef Boolean (*VTHwDecodeFn)(uint32_t codecType);
        VTHwDecodeFn vtFn = NULL;
        void *handle = dlopen("/System/Library/Frameworks/VideoToolbox.framework/VideoToolbox", RTLD_LAZY | RTLD_LOCAL);
        if (handle) vtFn = (VTHwDecodeFn)dlsym(handle, "VTIsHardwareDecodeSupported");
        const uint32_t kH264 = 0x61766331u; // 'avc1'
        const uint32_t kHEVC = 0x68766331u; // 'hvc1'
        const uint32_t kVP9  = 0x76703039u; // 'vp09'
        const uint32_t kAV1  = 0x61763031u; // 'av01'
        BOOL h264 = vtFn ? (vtFn(kH264) ? YES : NO) : NO;
        BOOL hevc = vtFn ? (vtFn(kHEVC) ? YES : NO) : NO;
        BOOL vp9  = vtFn ? (vtFn(kVP9)  ? YES : NO) : NO;
        BOOL av1  = vtFn ? (vtFn(kAV1)  ? YES : NO) : NO;
        cached = @{
            @"h264": @(h264),
            @"hevc": @(hevc),
            @"vp9": @(vp9),
            @"av1": @(av1),
            @"metal": @(CKMetalIsAvailable()),
            @"device": CKMetalDeviceName()
        };
    });
    return cached;
}

CGImageRef _Nullable CKMetalDownscaleCGImage(CGImageRef src, size_t dstW, size_t dstH) {
    if (!src || dstW == 0 || dstH == 0) return NULL;
    size_t srcW = CGImageGetWidth(src);
    size_t srcH = CGImageGetHeight(src);
    if (srcW == 0 || srcH == 0) return NULL;
    uint64_t srcPixels = (uint64_t)srcW * (uint64_t)srcH;
    uint64_t dstPixels = (uint64_t)dstW * (uint64_t)dstH;
    if (srcPixels < CKMetalMinDownscalePixels) return NULL;
    if (srcPixels > CKMetalMaxPixels || dstPixels > CKMetalMaxPixels) return NULL;
    if (dstW >= srcW && dstH >= srcH) return NULL;
    if (srcW > UINT32_MAX || srcH > UINT32_MAX || dstW > UINT32_MAX || dstH > UINT32_MAX) return NULL;

    pthread_mutex_lock(&gMetalMutex);
    CGImageRef result = NULL;
    @autoreleasepool {
        if (CKMetalEnsureInitLocked()) {
            CGColorSpaceRef cs = CKMetalSRGBColorSpace();
            uint32_t srcStride = 0, srcFmt = 0;
            id<MTLBuffer> srcBuf = CKMetalAcquireSourceLocked(src, &gScratchSrc, cs, &srcStride, &srcFmt);
            size_t dstBytes = (size_t)dstPixels * 4;
            id<MTLBuffer> dstBuf = srcBuf ? [gMetalDevice newBufferWithLength:dstBytes options:MTLResourceStorageModeShared] : nil;
            if (srcBuf && dstBuf) {
                id<MTLCommandBuffer> cmd = [gMetalQueue commandBuffer];
                id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
                if (cmd && enc) {
                    CKDownscaleParams params = {
                        .srcW = (uint32_t)srcW,
                        .srcH = (uint32_t)srcH,
                        .srcStridePx = srcStride,
                        .srcFmt = srcFmt,
                        .dstW = (uint32_t)dstW,
                        .dstH = (uint32_t)dstH
                    };
                    [enc setComputePipelineState:gDownscalePipe];
                    [enc setBuffer:srcBuf offset:0 atIndex:0];
                    [enc setBuffer:dstBuf offset:0 atIndex:1];
                    [enc setBytes:&params length:sizeof(params) atIndex:2];
                    MTLSize tg = MTLSizeMake(16, 16, 1);
                    MTLSize groups = MTLSizeMake((dstW + 15) / 16, (dstH + 15) / 16, 1);
                    [enc dispatchThreadgroups:groups threadsPerThreadgroup:tg];
                    [enc endEncoding];
                    [cmd commit];
                    [cmd waitUntilCompleted];
                    if (cmd.status == MTLCommandBufferStatusCompleted) {
                        result = CKMetalWrapOutputBufferAsCGImage(dstBuf, dstW, dstH, cs);
                    }
                }
            }
        }
    }
    pthread_mutex_unlock(&gMetalMutex);
    return result;
}

CGImageRef _Nullable CKMetalCompositeLayers(CGImageRef _Nullable pageImg,
                                            CGRect pageRectPx,
                                            CGImageRef _Nullable chromeImg,
                                            size_t outW,
                                            size_t outH,
                                            float cornerRadiusPx,
                                            BOOL darkBackdrop,
                                            BOOL chromeOnTop) {
    if (outW == 0 || outH == 0) return NULL;
    if (outW > UINT32_MAX || outH > UINT32_MAX) return NULL;
    uint64_t outPixels = (uint64_t)outW * (uint64_t)outH;
    if (outPixels > CKMetalMaxPixels) return NULL;

    size_t pageW = pageImg ? CGImageGetWidth(pageImg) : 0;
    size_t pageH = pageImg ? CGImageGetHeight(pageImg) : 0;
    size_t chromeW = chromeImg ? CGImageGetWidth(chromeImg) : 0;
    size_t chromeH = chromeImg ? CGImageGetHeight(chromeImg) : 0;
    if ((uint64_t)pageW * (uint64_t)pageH > CKMetalMaxPixels) return NULL;
    if ((uint64_t)chromeW * (uint64_t)chromeH > CKMetalMaxPixels) return NULL;

    pthread_mutex_lock(&gMetalMutex);
    CGImageRef result = NULL;
    @autoreleasepool {
        if (CKMetalEnsureInitLocked()) {
            CGColorSpaceRef cs = CKMetalSRGBColorSpace();
            BOOL hasPage = (pageImg != NULL && pageW > 0 && pageH > 0 && pageRectPx.size.width > 0.5 && pageRectPx.size.height > 0.5);
            BOOL hasChrome = (chromeImg != NULL && chromeW > 0 && chromeH > 0);
            uint32_t pageStride = 1, pageFmt = 0, chromeStride = 1, chromeFmt = 0;
            id<MTLBuffer> pageBuf = hasPage
                ? CKMetalAcquireSourceLocked(pageImg, &gScratchSrc, cs, &pageStride, &pageFmt)
                : CKMetalScratchLocked(&gScratchSrc, 16);
            id<MTLBuffer> chromeBuf = hasChrome
                ? CKMetalAcquireSourceLocked(chromeImg, &gScratchAux, cs, &chromeStride, &chromeFmt)
                : CKMetalScratchLocked(&gScratchAux, 16);
            size_t dstBytes = (size_t)outPixels * 4;
            id<MTLBuffer> dstBuf = (pageBuf && chromeBuf)
                ? [gMetalDevice newBufferWithLength:dstBytes options:MTLResourceStorageModeShared]
                : nil;
            if (pageBuf && chromeBuf && dstBuf) {
                id<MTLCommandBuffer> cmd = [gMetalQueue commandBuffer];
                id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
                if (cmd && enc) {
                    CKCompositeParams params = {
                        .outW = (uint32_t)outW,
                        .outH = (uint32_t)outH,
                        .pageSrcW = (uint32_t)pageW,
                        .pageSrcH = (uint32_t)pageH,
                        .pageStridePx = pageStride,
                        .pageFmt = pageFmt,
                        .chromeSrcW = (uint32_t)chromeW,
                        .chromeSrcH = (uint32_t)chromeH,
                        .chromeStridePx = chromeStride,
                        .chromeFmt = chromeFmt,
                        .pageX = (float)pageRectPx.origin.x,
                        .pageY = (float)pageRectPx.origin.y,
                        .pageW = (float)pageRectPx.size.width,
                        .pageH = (float)pageRectPx.size.height,
                        .cornerRadiusPx = cornerRadiusPx > 0.0f ? cornerRadiusPx : 0.0f,
                        .darkBackdrop = darkBackdrop ? 1u : 0u,
                        .hasPage = hasPage ? 1u : 0u,
                        .hasChrome = hasChrome ? 1u : 0u,
                        .chromeOnTop = chromeOnTop ? 1u : 0u
                    };
                    [enc setComputePipelineState:gCompositePipe];
                    [enc setBuffer:pageBuf offset:0 atIndex:0];
                    [enc setBuffer:chromeBuf offset:0 atIndex:1];
                    [enc setBuffer:dstBuf offset:0 atIndex:2];
                    [enc setBytes:&params length:sizeof(params) atIndex:3];
                    MTLSize tg = MTLSizeMake(16, 16, 1);
                    MTLSize groups = MTLSizeMake((outW + 15) / 16, (outH + 15) / 16, 1);
                    [enc dispatchThreadgroups:groups threadsPerThreadgroup:tg];
                    [enc endEncoding];
                    [cmd commit];
                    [cmd waitUntilCompleted];
                    if (cmd.status == MTLCommandBufferStatusCompleted) {
                        result = CKMetalWrapOutputBufferAsCGImage(dstBuf, outW, outH, cs);
                    }
                }
            }
        }
    }
    pthread_mutex_unlock(&gMetalMutex);
    return result;
}

NS_ASSUME_NONNULL_END
