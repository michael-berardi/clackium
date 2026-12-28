// Clackium macOS Metal GPU Compute Kernels & Hardware Media Capability Probe.
// Provides Apple Silicon unified-memory Metal compute kernels for high-resolution
// (>= 1 MP) screenshot downscaling and fused chrome+page layer compositing, plus
// VideoToolbox hardware video decode diagnostics (H.264, HEVC, VP9, AV1).

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

BOOL CKMetalIsAvailable(void);
NSString *CKMetalDeviceName(void);
NSDictionary *CKHardwareDecodeCapabilities(void);

// Downscales `src` to `dstW x dstH` via Metal box-filter compute kernel.
// Threshold-gated: returns NULL immediately if srcW * srcH < 1,000,000 pixels,
// not a downscale, or Metal is unavailable (callers fall back to CPU/ImageIO).
// Caller owns the returned CGImageRef and must CGImageRelease() it.
CGImageRef _Nullable CKMetalDownscaleCGImage(CGImageRef src, size_t dstW, size_t dstH);

// Fused Metal compute composite: glass backdrop + optional chrome & rounded-rect clipped page.
// `chromeOnTop == NO` draws backdrop -> chrome -> clipped page (standard browser layout).
// `chromeOnTop == YES` draws backdrop -> clipped page -> chrome (overlay/modal layout).
// `pageRectPx` is in top-left pixel coordinates matching CSS layoutRect * scale.
// Caller owns the returned CGImageRef and must CGImageRelease() it.
CGImageRef _Nullable CKMetalCompositeLayers(CGImageRef _Nullable pageImg,
                                            CGRect pageRectPx,
                                            CGImageRef _Nullable chromeImg,
                                            size_t outW,
                                            size_t outH,
                                            float cornerRadiusPx,
                                            BOOL darkBackdrop,
                                            BOOL chromeOnTop);

// Releases cached Metal scratch textures under system memory pressure.
void CKMetalPurgeCaches(void);

NS_ASSUME_NONNULL_END
