/*
 XSCMetalRenderer.m — Shared macOS & iOS Metal EWA Gaussian rendering core.

 Compiled identically for arm64 macOS and arm64 iOS/iPadOS with zero AppKit or
 UIKit dependencies. Decoded pages live in unified-memory IOSurfaces (either
 8-bit Gray 'L008' or 32-bit 'BGRA') and bind zero-copy to MTLTexture via
 `newTextureWithDescriptor:iosurface:plane:0`. Zooming, panning, rotating, or
 resizing never triggers a CPU re-decode.
 */

#import "XSCMetalRenderer.h"
#import <simd/simd.h>

static const CGFloat kXSCPageSpacing = 0.0;
static const CGFloat kXSCMinZoomScale = 0.1;
static const CGFloat kXSCMaxZoomScale = 16.0;

typedef struct {
    simd_float4 rectNDC;    // (x0, y0, x1, y1) in Metal NDC [-1, 1]
    simd_float2 texSize;    // raw IOSurface texture pixels (w, h)
    simd_float2 dstSize;    // destination quad size in drawable pixels (w, h)
    uint32_t orientation;   // EXIF orientation 1..8
    uint32_t isGrayscale;   // 1 = R8Unorm (.rrr1 swizzle), 0 = BGRA8Unorm
    uint32_t borderMask;    // bit0=left, bit1=right, bit2=top, bit3=bottom
    uint32_t _pad;
} XSCPageUniforms;

/*
 Literate guide to `kXSCMetalShaderSource` below (minified to keep Mach-O
 `__cstring` compact without needing an external `.metallib`):

   struct U { float4 r; float2 ts, ds; uint o, g, b, p; };
     r  = rectNDC (x0, y0, x1, y1) where y0 is bottom and y1 is top in NDC.
     ts = raw texture pixel dimensions; ds = destination quad pixels.
     o  = EXIF orientation (1..8); g = 1 for R8Unorm grayscale, 0 for BGRA8;
     b  = outer-edge hairline bitmask (bit0=L, bit1=R, bit2=T, bit3=B).

   xsc_vs:
     Emits 2 triangles (6 vertices) covering the page quad. `c.y = 0` maps to
     NDC top (`r.w`) and `c.y = 1` maps to NDC bottom (`r.y`), matching Metal's
     top-left texture origin `(0, 0)` without flipping the decoded bitmap.

   ex(u, o):
     Transforms visual top-left UV into raw stored-pixel UV for all 8 EXIF
     orientations (1=normal, 2=flipH, 3=180, 4=flipV, 5=transpose, 6=90CW,
     7=transverse, 8=90CCW).

   toL / toL4 / toG4:
     Fast 2-FMA FP16 gamma-2.2 linearization (`v^2 * (0.72 + 0.28 * v)`) for
     inner-loop taps and exact `powr(..., 1/2.2)` encode once per pixel,
     preserving accurate halftone midtone brightness without darkening.

   ewa<Gray>:
     Compile-time specialized radial EWA Gaussian (`sigma = 0.55`, radius
     `1.8 * ratio`, `exp2(-2.38462 * d^2)`) with hoisted `wy` and exact
     circle-chord `x` bounds (zero inner-loop divergence, zero local-array
     spills, FP16 inner accumulation). Up to ~4.5x downscale, every source
     texel inside the circle is read directly; above 4.5x, bilinear-strided
     taps bound GPU work.

   xsc_fs:
     Dispatches to `ewa<true>` / `ewa<false>` when downscaling (`> 1.05x`),
     else single-tap hardware bilinear. Outer-edge 1 px hairline frames pages
     (omitting the touching center seam in double-page spreads).
 */
static NSString * const kXSCMetalShaderSource = @""
"#include <metal_stdlib>\nusing namespace metal;\n"
"struct U{float4 r;float2 ts,ds;uint o,g,b,p;};\n"
"struct V{float4 p[[position]];float2 uv;};\n"
"vertex V xsc_vs(uint i[[vertex_id]],constant U&u[[buffer(0)]]){\n"
"const float2 k[6]={{0,0},{1,0},{0,1},{1,0},{1,1},{0,1}};\n"
"float2 c=k[i];return{float4(mix(u.r.x,u.r.z,c.x),mix(u.r.w,u.r.y,c.y),0,1),c};}\n"
"static inline float2 ex(float2 u,uint o){\n"
"switch(o){case 2:return{1-u.x,u.y};case 3:return{1-u.x,1-u.y};case 4:return{u.x,1-u.y};"
"case 5:return{u.y,u.x};case 6:return{u.y,1-u.x};case 7:return{1-u.y,1-u.x};case 8:return{1-u.y,u.x};default:return u;}}\n"
"template<typename T>static inline T toL(T v){return v*v*fma(T(0.28h),v,T(0.72h));}\n"
"static inline half4 toL4(half4 p){half a=p.a;half3 r=(a>1e-3h&&a<0.996h)?toL(p.rgb/a)*a:toL(p.rgb);return half4(r,a);}\n"
"static inline float4 toG4(float4 p){float a=clamp(p.a,0.0f,1.0f);"
"float3 r=(a>1e-4f&&a<0.999f)?powr(clamp(p.rgb/a,0.0f,1.0f),0.45454545f)*a:powr(clamp(p.rgb,0.0f,1.0f),0.45454545f);return float4(r,a);}\n"
"template<bool G>static inline float4 ewa(texture2d<half>t,sampler s,float2 ru,float2 ts,float2 rr){\n"
"constexpr float kE=-2.38462f;\n"
"float2 invR=1/rr,co=ru*ts-0.5f,sp=max(float2(1),ceil(rr*0.22f));\n"
"float4 a=0;float ws=0;\n"
"if(max(sp.x,sp.y)<=1.0f){\n"
"int mx=int(ts.x)-1,my=int(ts.y)-1,y0=max(0,int(ceil(co.y-1.8f*rr.y))),y1=min(my,int(floor(co.y+1.8f*rr.y)));\n"
"for(int y=y0;y<=y1;++y){float dy=(float(y)-co.y)*invR.y,dy2=dy*dy;if(dy2>=3.24f)continue;\n"
"float wy=exp2(kE*dy2),rx=sqrt(3.24f-dy2)*rr.x;int x0=max(0,int(ceil(co.x-rx))),x1=min(mx,int(floor(co.x+rx)));\n"
"if(G){half ra=0,rw=0;for(int x=x0;x<=x1;++x){float dx=(float(x)-co.x)*invR.x;half w=half(exp2(kE*dx*dx));ra=fma(toL(t.read(uint2(x,y)).r),w,ra);rw+=w;}\n"
"a.x+=float(ra)*wy;ws+=float(rw)*wy;}else{half4 ra=0;half rw=0;\n"
"for(int x=x0;x<=x1;++x){float dx=(float(x)-co.x)*invR.x;half w=half(exp2(kE*dx*dx));ra=fma(toL4(t.read(uint2(x,y))),w,ra);rw+=w;}\n"
"a+=float4(ra)*wy;ws+=float(rw)*wy;}}\n"
"}else{int ry=int(ceil(1.8f*rr.y/sp.y));float2 tx=1/max(ts,float2(1));\n"
"for(int j=-ry;j<=ry;++j){float dy=float(j)*sp.y*invR.y,dy2=dy*dy;if(dy2>=3.24f)continue;\n"
"float wy=exp2(kE*dy2),vy=(co.y+float(j)*sp.y+0.5f)*tx.y;int rx=int(floor(sqrt(3.24f-dy2)*rr.x/sp.x));\n"
"if(G){half ra=0,rw=0;for(int i=-rx;i<=rx;++i){float dx=float(i)*sp.x*invR.x;half w=half(exp2(kE*dx*dx));ra=fma(toL(t.sample(s,float2((co.x+float(i)*sp.x+0.5f)*tx.x,vy)).r),w,ra);rw+=w;}\n"
"a.x+=float(ra)*wy;ws+=float(rw)*wy;}else{half4 ra=0;half rw=0;\n"
"for(int i=-rx;i<=rx;++i){float dx=float(i)*sp.x*invR.x;half w=half(exp2(kE*dx*dx));ra=fma(toL4(t.sample(s,float2((co.x+float(i)*sp.x+0.5f)*tx.x,vy))),w,ra);rw+=w;}\n"
"a+=float4(ra)*wy;ws+=float(rw)*wy;}}}\n"
"if(G){float v=powr(clamp(a.x/max(ws,1e-5f),0.0f,1.0f),0.45454545f);return float4(v,v,v,1);}\n"
"return toG4(a/max(ws,1e-5f));}\n"
"fragment half4 xsc_fs(V in[[stage_in]],texture2d<half>t[[texture(0)]],constant U&u[[buffer(0)]]){\n"
"constexpr sampler s(address::clamp_to_edge,filter::linear);\n"
"float2 ru=ex(in.uv,u.o),ot=(u.o>=5&&u.o<=8)?u.ts.yx:u.ts,rt=ot/max(u.ds,float2(1));float4 c;\n"
"if(max(rt.x,rt.y)>1.05f){float2 rr=max((u.o>=5&&u.o<=8)?rt.yx:rt,float2(1));c=u.g?ewa<true>(t,s,ru,u.ts,rr):ewa<false>(t,s,ru,u.ts,rr);}\n"
"else{c=float4(t.sample(s,ru));if(u.g)c=float4(c.r,c.r,c.r,1);}\n"
"float2 px=in.uv*u.ds;if(((u.b&1)&&px.x<1)||((u.b&2)&&px.x>u.ds.x-1)||((u.b&4)&&px.y<1)||((u.b&8)&&px.y>u.ds.y-1))c.rgb=mix(c.rgb,float3(0),0.16f);\n"
"return half4(c);}\n";

@implementation XSCMetalRenderer {
    id<MTLDevice> _device;
    id<MTLCommandQueue> _commandQueue;
    id<MTLRenderPipelineState> _pipeline;

    XSCDecodedPage *_leftPage;
    XSCDecodedPage *_rightPage;
    id<MTLTexture> _leftTexture;
    id<MTLTexture> _rightTexture;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _zoomMode = XSCZoomModeFit;
        _customScale = 1.0;
        _panOffset = CGPointZero;
        _canvasInset = 12.0;

        _device = MTLCreateSystemDefaultDevice();
        if (_device) {
            _commandQueue = [_device newCommandQueue];
            NSError *err = nil;
            id<MTLLibrary> lib = [_device newLibraryWithSource:kXSCMetalShaderSource options:nil error:&err];
            if (lib) {
                id<MTLFunction> vs = [lib newFunctionWithName:@"xsc_vs"];
                id<MTLFunction> fs = [lib newFunctionWithName:@"xsc_fs"];
                MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
                desc.vertexFunction = vs;
                desc.fragmentFunction = fs;
                desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
                desc.colorAttachments[0].blendingEnabled = YES;
                desc.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
                desc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
                desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                _pipeline = [_device newRenderPipelineStateWithDescriptor:desc error:&err];
            }
        }
    }
    return self;
}

- (void)configureMetalLayer:(CAMetalLayer *)layer {
    if (![layer isKindOfClass:[CAMetalLayer class]]) return;
    layer.device = _device ?: MTLCreateSystemDefaultDevice();
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    layer.framebufferOnly = YES;
    layer.presentsWithTransaction = NO;
}

- (nullable id<MTLTexture>)textureForPage:(nullable XSCDecodedPage *)page __attribute__((objc_direct)) {
    IOSurfaceRef surf = page ? page.surface : NULL;
    if (!page || !_device || !surf) {
        return nil;
    }
    if (![page pinNonVolatile]) {
        return nil;
    }
    MTLPixelFormat fmt = page.isGrayscale ? MTLPixelFormatR8Unorm : MTLPixelFormatBGRA8Unorm;
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                                                    width:page.pixelWidth
                                                                                   height:page.pixelHeight
                                                                                mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModeShared;
    return [_device newTextureWithDescriptor:desc iosurface:surf plane:0];
}

- (void)setLeftPage:(nullable XSCDecodedPage *)leftPage
          rightPage:(nullable XSCDecodedPage *)rightPage {
    if (_leftPage != leftPage || (leftPage && !_leftTexture)) {
        _leftPage = leftPage;
        _leftTexture = [self textureForPage:leftPage];
    }
    if (_rightPage != rightPage || (rightPage && !_rightTexture)) {
        _rightPage = rightPage;
        _rightTexture = [self textureForPage:rightPage];
    }
}

#pragma mark - Layout & Zoom Geometry

- (CGFloat)computeFitScaleForBounds:(CGRect)bounds {
    CGFloat availW = fmax(1.0, bounds.size.width - 2.0 * _canvasInset);
    CGFloat availH = fmax(1.0, bounds.size.height - 2.0 * _canvasInset);

    if (!_leftPage && !_rightPage) {
        return 1.0;
    }
    if (_leftPage && _rightPage) {
        CGSize ls = _leftPage.orientedPixelSize;
        CGSize rs = _rightPage.orientedPixelSize;
        CGFloat totalW = fmax(1.0, ls.width + rs.width);
        CGFloat maxH = fmax(1.0, fmax(ls.height, rs.height));
        CGFloat usableW = fmax(1.0, availW - kXSCPageSpacing);
        return fmin(usableW / totalW, availH / maxH);
    }
    XSCDecodedPage *single = _leftPage ?: _rightPage;
    CGSize s = single.orientedPixelSize;
    return fmin(availW / fmax(1.0, s.width), availH / fmax(1.0, s.height));
}

- (CGFloat)effectiveScaleForBounds:(CGRect)bounds {
    if (_zoomMode == XSCZoomModeCustom) {
        return _customScale;
    }
    return [self computeFitScaleForBounds:bounds];
}

- (void)computeLeftRect:(nullable CGRect *)outLeft
              rightRect:(nullable CGRect *)outRight
              totalSize:(nullable CGSize *)outTotal
              forBounds:(CGRect)bounds
                flipped:(BOOL)flipped {
    (void)flipped;
    CGFloat scale = [self effectiveScaleForBounds:bounds];
    CGRect leftR = CGRectZero;
    CGRect rightR = CGRectZero;
    CGSize total = CGSizeZero;

    if (_leftPage && _rightPage) {
        CGSize ls = _leftPage.orientedPixelSize;
        CGSize rs = _rightPage.orientedPixelSize;
        CGFloat lw = ls.width * scale;
        CGFloat lh = ls.height * scale;
        CGFloat rw = rs.width * scale;
        CGFloat rh = rs.height * scale;
        total = CGSizeMake(lw + kXSCPageSpacing + rw, fmax(lh, rh));
        CGFloat cx = bounds.size.width * 0.5 + _panOffset.x;
        CGFloat cy = bounds.size.height * 0.5 + _panOffset.y;
        CGFloat startX = cx - total.width * 0.5;
        leftR = CGRectMake(startX, cy - lh * 0.5, lw, lh);
        rightR = CGRectMake(startX + lw + kXSCPageSpacing, cy - rh * 0.5, rw, rh);
    } else if (_leftPage || _rightPage) {
        XSCDecodedPage *p = _leftPage ?: _rightPage;
        CGSize s = p.orientedPixelSize;
        CGFloat pw = s.width * scale;
        CGFloat ph = s.height * scale;
        total = CGSizeMake(pw, ph);
        CGFloat cx = bounds.size.width * 0.5 + _panOffset.x;
        CGFloat cy = bounds.size.height * 0.5 + _panOffset.y;
        CGRect r = CGRectMake(cx - pw * 0.5, cy - ph * 0.5, pw, ph);
        if (_leftPage) {
            leftR = r;
        } else {
            rightR = r;
        }
    }

    if (outLeft) *outLeft = leftR;
    if (outRight) *outRight = rightR;
    if (outTotal) *outTotal = total;
}

- (void)clampPanOffsetForBounds:(CGRect)bounds {
    if (_zoomMode == XSCZoomModeFit) {
        _panOffset = CGPointZero;
        return;
    }
    CGSize total = CGSizeZero;
    [self computeLeftRect:NULL rightRect:NULL totalSize:&total forBounds:bounds flipped:NO];
    CGFloat maxX = fmax(0.0, (total.width - bounds.size.width) * 0.5 + _canvasInset);
    CGFloat maxY = fmax(0.0, (total.height - bounds.size.height) * 0.5 + _canvasInset);
    _panOffset.x = fmin(maxX, fmax(-maxX, _panOffset.x));
    _panOffset.y = fmin(maxY, fmax(-maxY, _panOffset.y));
}

- (BOOL)zoomByFactor:(CGFloat)factor
        anchorInView:(CGPoint)anchorInView
              bounds:(CGRect)bounds {
    if (!_leftPage && !_rightPage) return NO;
    CGFloat oldScale = (_zoomMode == XSCZoomModeFit)
        ? [self computeFitScaleForBounds:bounds]
        : _customScale;
    CGFloat safeFactor = fmax(0.05, factor);
    CGFloat newScale = fmin(kXSCMaxZoomScale, fmax(kXSCMinZoomScale, oldScale * safeFactor));
    if (fabs(newScale - oldScale) < 1e-5) {
        return NO;
    }
    if (_zoomMode == XSCZoomModeFit) {
        _customScale = oldScale;
        _zoomMode = XSCZoomModeCustom;
        _panOffset = CGPointZero;
    }

    CGFloat dx = anchorInView.x - bounds.size.width * 0.5;
    CGFloat dy = anchorInView.y - bounds.size.height * 0.5;
    CGFloat ratio = newScale / oldScale;

    _customScale = newScale;
    _panOffset.x = dx - (dx - _panOffset.x) * ratio;
    _panOffset.y = dy - (dy - _panOffset.y) * ratio;
    [self clampPanOffsetForBounds:bounds];
    return YES;
}

#pragma mark - Metal Rendering

- (void)renderIntoMetalLayer:(CAMetalLayer *)layer
                      bounds:(CGRect)bounds
                backingScale:(CGFloat)backingScale
                     flipped:(BOOL)flipped
                  clearColor:(MTLClearColor)clearColor {
    if (!_pipeline || !_commandQueue || ![layer isKindOfClass:[CAMetalLayer class]]) {
        return;
    }
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        return;
    }
    CGFloat scale = (backingScale > 0.0) ? backingScale : 2.0;
    layer.contentsScale = scale;
    CGFloat w = fmax(1.0, round(bounds.size.width * scale));
    CGFloat h = fmax(1.0, round(bounds.size.height * scale));
    if (layer.drawableSize.width != w || layer.drawableSize.height != h) {
        layer.drawableSize = CGSizeMake(w, h);
    }

    @autoreleasepool {
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        if (!drawable) {
            return;
        }

        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = drawable.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = clearColor;

        id<MTLCommandBuffer> cmd = [_commandQueue commandBuffer];
        if (!cmd) return;
        id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:pass];
        if (!enc) return;

        [enc setRenderPipelineState:_pipeline];

        CGRect leftR = CGRectZero, rightR = CGRectZero;
        [self computeLeftRect:&leftR rightRect:&rightR totalSize:NULL forBounds:bounds flipped:flipped];

        BOOL isSpread = (_leftPage != nil && _rightPage != nil);
        if (_leftPage && _leftTexture && !_leftPage.isAnimatedGIF) {
            uint32_t mask = isSpread ? 0xDu : 0xFu; // omit inner right hairline in spreads
            [self encodeQuadForPage:_leftPage texture:_leftTexture rect:leftR viewBounds:bounds backingScale:scale flipped:flipped borderMask:mask encoder:enc];
        }
        if (_rightPage && _rightTexture && !_rightPage.isAnimatedGIF) {
            uint32_t mask = isSpread ? 0xEu : 0xFu; // omit inner left hairline in spreads
            [self encodeQuadForPage:_rightPage texture:_rightTexture rect:rightR viewBounds:bounds backingScale:scale flipped:flipped borderMask:mask encoder:enc];
        }

        [enc endEncoding];
        [cmd presentDrawable:drawable];
        [cmd commit];
    }
}

- (void)encodeQuadForPage:(XSCDecodedPage *)page
                  texture:(id<MTLTexture>)texture
                     rect:(CGRect)rect
               viewBounds:(CGRect)bounds
             backingScale:(CGFloat)backingScale
                  flipped:(BOOL)flipped
               borderMask:(uint32_t)borderMask
                  encoder:(id<MTLRenderCommandEncoder>)enc __attribute__((objc_direct)) {
    if (rect.size.width < 0.5 || rect.size.height < 0.5) {
        return;
    }
    float x0 = (float)((rect.origin.x / bounds.size.width) * 2.0 - 1.0);
    float x1 = (float)((CGRectGetMaxX(rect) / bounds.size.width) * 2.0 - 1.0);
    float y0, y1;
    if (flipped) {
        // UIKit top-left origin: rect.origin.y is top (NDC +1), MaxY is bottom (NDC -1).
        y1 = (float)(1.0 - (rect.origin.y / bounds.size.height) * 2.0);
        y0 = (float)(1.0 - (CGRectGetMaxY(rect) / bounds.size.height) * 2.0);
    } else {
        // AppKit bottom-left origin: rect.origin.y is bottom (NDC -1), MaxY is top (NDC +1).
        y0 = (float)((rect.origin.y / bounds.size.height) * 2.0 - 1.0);
        y1 = (float)((CGRectGetMaxY(rect) / bounds.size.height) * 2.0 - 1.0);
    }

    XSCPageUniforms u;
    u.rectNDC = simd_make_float4(x0, y0, x1, y1);
    u.texSize = simd_make_float2((float)page.pixelWidth, (float)page.pixelHeight);
    u.dstSize = simd_make_float2((float)(rect.size.width * backingScale), (float)(rect.size.height * backingScale));
    u.orientation = page.exifOrientation;
    u.isGrayscale = page.isGrayscale ? 1u : 0u;
    u.borderMask = borderMask;
    u._pad = 0u;

    [enc setVertexBytes:&u length:sizeof(u) atIndex:0];
    [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [enc setFragmentTexture:texture atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
}

@end
