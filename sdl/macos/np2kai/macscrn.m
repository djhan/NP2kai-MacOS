/**
 * @file	macscrn.m
 * @brief	Metal + Cocoa 1-pass 화면 관리자 (`sdl/scrnmng.c`의 macOS 네이티브 대체)
 *
 * PC-98 VRAM (16bpp RGB565 / 32bpp XRGB8888) 및 WAB(CL-GD5430) 버퍼를 BGRA8 텍스처로 올려
 * Metal 프래그먼트 셰이더 1-pass 로 화면 비율 유지 · Sharp Bilinear · 코사인 적분 주사선을 처리한다.
 */

#include "compiler.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include "scrnmng.h"
#include <vram/scrndraw.h>
#include "soundmng.h"
#include "timing.h"
#include "np2.h"
#include <pccore.h>
#include "taskmng.h"
#include "mousemng.h"
#include "kbtrans.h"
#include "keystat.h"
#if defined(SUPPORT_WAB)
#include <wab/wab.h>
#endif
#include "macmodal.h"
#include "macprefs.h"
#include "macscrn.h"
#include "macshader.h"
#include "mactask.h"

/// 동시에 GPU 에 넘겨 둘 수 있는 프레임 수. 텍스처 링 길이와 같다.
#define MACSCRN_INFLIGHT	3

/// 셰이더에 전달하는 유니폼 파라미터. MSL `Params` 구조체와 동일한 레이아웃이어야 한다.
typedef struct {
	float	sourceSize[2];		/* PC-98 / WAB 원본 해상도 */
	float	viewOrigin[2];		/* 뷰포트 왼쪽 위 (drawable 픽셀) */
	float	viewSize[2];		/* 뷰포트 크기 (drawable 픽셀) */
	float	prescale[2];		/* Sharp Bilinear 정수 배율. 0 이면 Nearest */
	float	scanlineStrength;	/* 주사선 진하기 (0 = 끔, 1 = 최대) */
	float	verticalNearest;	/* 1 이면 세로축은 보간하지 않음 (주사선 병용 시) */
} MACSCRNPARAMS;

static const char s_appName[] = "Neko Project II kai";

SCRNMNG		scrnmng;
static	SCRNSURF	scrnsurf;

static	void		*s_pixels;			/* PC-98 / WAB 픽셀 버퍼 (16bpp RGB565 또는 32bpp XRGB8888) */
static	UINT32		*s_convertBuffer;	/* 16bpp -> BGRA8 변환 버퍼 */
static	UINT32		s_rgb565ToBgra[65536];
static	BOOL		s_locked;

@class NP2MetalView;
static	NSWindow					*s_window;
static	NP2MetalView				*s_view;
static	id<MTLDevice>				s_device;
static	id<MTLCommandQueue>			s_commandQueue;
static	id<MTLRenderPipelineState>	s_pipeline;
static	id<MTLTexture>				s_textures[MACSCRN_INFLIGHT];
static	NSUInteger					s_textureIndex;
static	dispatch_semaphore_t		s_inflightSemaphore;
static	id							s_windowDelegate;
static	BOOL						s_pendingWinScale;
static	BOOL						s_isLiveResizing;
static	BOOL						s_isTransitioningFullScreen;


// ---- 내부 상태 보조

/// 현재 메인 창이 Cocoa 네이티브 전체 화면 상태인지 반환한다.
///
/// - Returns: 전체 화면이면 `TRUE`, 창 모드이면 `FALSE`.
static BOOL isWindowFullScreen(void) {

	return ((s_window != nil) && (s_window.styleMask & NSWindowStyleMaskFullScreen)) ? TRUE : FALSE;
}

/// 현재 창 모드 콘텐츠 영역의 스크린 좌표와 크기를 `NSUserDefaults`에 저장한다.
static void saveCurrentWindowFrame(void) {

	NSRect	contentRectInScreen;

	if ((s_window == nil) || (s_view == nil) || (isWindowFullScreen()) ||
		(s_window.isMiniaturized) || (s_isLiveResizing) || (s_isTransitioningFullScreen)) {
		return;
	}
	contentRectInScreen = [s_window contentRectForFrameRect:s_window.frame];
	if ((contentRectInScreen.size.width <= 0.0) || (contentRectInScreen.size.height <= 0.0)) {
		return;
	}
	macprefs_save_window_rect(contentRectInScreen.origin.x,
							  contentRectInScreen.origin.y,
							  contentRectInScreen.size.width,
							  contentRectInScreen.size.height);
}


// ---- 인라인 Metal 셰이더

/// 런타임에 컴파일하는 MSL 소스. 별도 `.metallib` 리소스 없이 Sharp Bilinear 와 주사선을 1-pass 로 처리한다.
static NSString *const s_shaderSource = @
	"#include <metal_stdlib>\n"
	"using namespace metal;\n"
	"\n"
	"struct VertexOut {\n"
	"    float4 position [[position]];\n"
	"    float2 uv;\n"
	"};\n"
	"\n"
	"struct Params {\n"
	"    float2 sourceSize;\n"
	"    float2 viewOrigin;\n"
	"    float2 viewSize;\n"
	"    float2 prescale;\n"
	"    float scanlineStrength;\n"
	"    float verticalNearest;\n"
	"};\n"
	"\n"
	"vertex VertexOut np2_vertex(uint vertexID [[vertex_id]]) {\n"
	"    float2 position = float2((vertexID == 1) ? 3.0 : -1.0, (vertexID == 2) ? 3.0 : -1.0);\n"
	"    VertexOut out;\n"
	"    out.position = float4(position, 0.0, 1.0);\n"
	"    out.uv = float2((position.x + 1.0) * 0.5, (1.0 - position.y) * 0.5);\n"
	"    return out;\n"
	"}\n"
	"\n"
	"static float scanlineArea(float t) {\n"
	"    return (t * 0.5) - (sin(2.0 * M_PI_F * (fract(t) - 0.25)) / (4.0 * M_PI_F));\n"
	"}\n"
	"\n"
	"fragment float4 np2_fragment(VertexOut in [[stage_in]],\n"
	"                             texture2d<float> source [[texture(0)]],\n"
	"                             constant Params &params [[buffer(0)]]) {\n"
	"    constexpr sampler nearestSampler(filter::nearest, address::clamp_to_edge);\n"
	"    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);\n"
	"    float4 color;\n"
	"    if (params.prescale.x > 0.0) {\n"
	"        float2 texel = in.uv * params.sourceSize;\n"
	"        float2 texelFloor = floor(texel);\n"
	"        float2 centerDistance = (texel - texelFloor) - 0.5;\n"
	"        float2 regionRange = 0.5 - (0.5 / params.prescale);\n"
	"        float2 offset = ((centerDistance - clamp(centerDistance, -regionRange, regionRange)) * params.prescale) + 0.5;\n"
	"        if (params.verticalNearest > 0.0) {\n"
	"            offset.y = 0.5;\n"
	"        }\n"
	"        color = source.sample(linearSampler, (texelFloor + offset) / params.sourceSize);\n"
	"    } else {\n"
	"        color = source.sample(nearestSampler, in.uv);\n"
	"    }\n"
	"    if (params.scanlineStrength > 0.0) {\n"
	"        float row = floor(in.position.y - params.viewOrigin.y);\n"
	"        float t0 = (row * params.sourceSize.y) / params.viewSize.y;\n"
	"        float t1 = ((row + 1.0) * params.sourceSize.y) / params.viewSize.y;\n"
	"        float darkness = (scanlineArea(t1) - scanlineArea(t0)) / (t1 - t0);\n"
	"        color.rgb *= 1.0 - (darkness * params.scanlineStrength);\n"
	"    }\n"
	"    return float4(color.rgb, 1.0);\n"
	"}\n";


// ---- Cocoa 뷰 & 창 델리게이트

/// `CAMetalLayer` 를 배킹 레이어로 사용하는 콘텐츠 뷰.
@interface NP2MetalView : NSView
@end

@implementation NP2MetalView

- (instancetype)initWithFrame:(NSRect)frameRect {

	self = [super initWithFrame:frameRect];
	if (self != nil) {
		self.wantsLayer = YES;
		self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawNever;
	}
	return self;
}

- (CALayer *)makeBackingLayer {

	CAMetalLayer *metalLayer = [CAMetalLayer layer];
	metalLayer.device = s_device;
	metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
	metalLayer.framebufferOnly = YES;
	/* VSync 대기를 끄고 에뮬레이터 56.4Hz 및 No Wait 최대 속도 타이밍을 유지한다 */
	metalLayer.displaySyncEnabled = NO;
	return metalLayer;
}

- (BOOL)acceptsFirstResponder {

	return YES;
}

/// AppKit 이 타이틀 바·리사이즈 테두리가 아닌 순수 콘텐츠 영역 좌클릭으로 전달한 경우 캡처 대기 상태를 기록한다.
///
/// - Parameters:
///   - event: AppKit 이 전달한 좌클릭 `NSEvent`.
- (void)mouseDown:(NSEvent *)event {

	(void)event;
	if ((!mousemng_iscaptured()) && (!macmodal_isactive()) && (NSApp.isActive) && (self.window.isKeyWindow)) {
		mactask_markcontentleftdown();
	}
}

/// 현재 뷰 크기와 백킹 배율에 맞춰 `CAMetalLayer.drawableSize` 를 갱신한다.
- (void)updateDrawableSize {

	CAMetalLayer *metalLayer = (CAMetalLayer *)self.layer;
	CGFloat scale = (self.window != nil) ? self.window.backingScaleFactor : 1.0;
	NSSize size = self.bounds.size;

	metalLayer.contentsScale = scale;
	metalLayer.drawableSize = CGSizeMake(MAX(1.0, size.width * scale), MAX(1.0, size.height * scale));
}

@end

/// 메인 창 수명주기(닫기·크기 변경·전체 화면·포커스)를 처리하는 윈도우 델리게이트.
@interface NP2MainWindowDelegate : NSObject <NSWindowDelegate>
@end

@implementation NP2MainWindowDelegate

- (BOOL)windowShouldClose:(NSWindow *)sender {

	(void)sender;
	taskmng_exit();
	return NO;
}

/// 창 크기나 디스플레이 배율 변경 후 drawable 을 갱신하고 화면을 다시 그린다.
- (void)refreshAfterGeometryChange {

	[s_view updateDrawableSize];
	if (scrnmng.enable) {
		scrndraw_redraw();
	}
	if (!s_isTransitioningFullScreen) {
		mactask_recentercursor();
	}
}

- (void)windowDidResize:(NSNotification *)notification {

	(void)notification;
	[self refreshAfterGeometryChange];
	saveCurrentWindowFrame();
}

- (void)windowDidMove:(NSNotification *)notification {

	(void)notification;
	mactask_recentercursor();
	saveCurrentWindowFrame();
}

- (void)windowDidChangeBackingProperties:(NSNotification *)notification {

	(void)notification;
	[self refreshAfterGeometryChange];
}

- (void)windowDidChangeOcclusionState:(NSNotification *)notification {

	(void)notification;
	if (s_window.occlusionState & NSWindowOcclusionStateVisible) {
		[s_view updateDrawableSize];
		if (scrnmng.enable) {
			scrndraw_redraw();
		}
	}
}

- (void)windowWillEnterFullScreen:(NSNotification *)notification {

	(void)notification;
	s_isTransitioningFullScreen = TRUE;
	s_window.resizeIncrements = NSMakeSize(1.0, 1.0);
}

- (void)windowDidFailToEnterFullScreen:(NSWindow *)window {

	(void)window;
	s_isTransitioningFullScreen = FALSE;
	scrnmng.flag &= ~SCRNFLAG_FULLSCREEN;
	if ((scrnmng.width > 0) && (scrnmng.height > 0)) {
		s_window.contentAspectRatio = NSMakeSize(scrnmng.width, scrnmng.height);
	}
}

- (void)windowDidEnterFullScreen:(NSNotification *)notification {

	(void)notification;
	s_isTransitioningFullScreen = FALSE;
	scrnmng.flag |= SCRNFLAG_FULLSCREEN;
	scrnmode |= SCRNMODE_FULLSCREEN;
	[self refreshAfterGeometryChange];
}

- (void)windowWillExitFullScreen:(NSNotification *)notification {

	(void)notification;
	s_isTransitioningFullScreen = TRUE;
}

- (void)windowDidFailToExitFullScreen:(NSWindow *)window {

	(void)window;
	s_isTransitioningFullScreen = FALSE;
}

- (void)windowDidExitFullScreen:(NSNotification *)notification {

	(void)notification;
	s_isTransitioningFullScreen = FALSE;
	scrnmng.flag &= ~SCRNFLAG_FULLSCREEN;
	scrnmode &= ~SCRNMODE_FULLSCREEN;
	if ((scrnmng.width > 0) && (scrnmng.height > 0)) {
		s_window.contentAspectRatio = NSMakeSize(scrnmng.width, scrnmng.height);
	}
	if (s_pendingWinScale) {
		s_pendingWinScale = FALSE;
		scrnmng_setwinscale();
	}
	[self refreshAfterGeometryChange];
	saveCurrentWindowFrame();
}

- (void)windowWillStartLiveResize:(NSNotification *)notification {

	(void)notification;
	mactask_resetmousebuttons();
	if ((!s_isLiveResizing) && (!macmodal_isactive())) {
		s_isLiveResizing = TRUE;
		soundmng_stop();
	}
}

- (void)windowDidEndLiveResize:(NSNotification *)notification {

	(void)notification;
	if (s_isLiveResizing) {
		s_isLiveResizing = FALSE;
		if (!macmodal_isactive()) {
			timing_reset();
			soundmng_play();
		}
	}
	[self refreshAfterGeometryChange];
	saveCurrentWindowFrame();
}

- (void)windowDidResignKey:(NSNotification *)notification {

	(void)notification;
	mousemng_setcapture(FALSE);
	keystat_allrelease();
	sdlkbd_reset();
	mactask_resetmousebuttons();
}

@end


// ---- Metal 리소스 및 프레임 표시

/// RGB565 -> BGRA8 65,536-entry 룩업 테이블을 초기화한다.
static void buildConversionTable(void) {

	UINT32	color;
	UINT32	red;
	UINT32	green;
	UINT32	blue;

	for (color = 0; color < 65536; color++) {
		red = (color >> 11) & 0x1f;
		green = (color >> 5) & 0x3f;
		blue = color & 0x1f;
		red = (red << 3) | (red >> 2);
		green = (green << 2) | (green >> 4);
		blue = (blue << 3) | (blue >> 2);
		s_rgb565ToBgra[color] = 0xff000000 | (red << 16) | (green << 8) | blue;
	}
}

/// 지정한 해상도의 3-ring `MTLTexture` 배열을 생성한다.
///
/// - Parameters:
///   - width: 텍스처 너비(픽셀).
///   - height: 텍스처 높이(픽셀).
/// - Returns: 모든 텍스처 생성에 성공하면 `YES`.
static BOOL allocateTextures(int width, int height) {

	MTLTextureDescriptor *textureDescriptor =
		[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
														   width:(NSUInteger)width
														  height:(NSUInteger)height
													   mipmapped:NO];
	textureDescriptor.usage = MTLTextureUsageShaderRead;
	for (NSUInteger index = 0; index < MACSCRN_INFLIGHT; index++) {
		id<MTLTexture> texture = [s_device newTextureWithDescriptor:textureDescriptor];
		if (texture == nil) {
			fprintf(stderr, "Error: Metal texture allocation failed (%dx%d)\n", width, height);
			return NO;
		}
		s_textures[index] = texture;
	}
	s_textureIndex = 0;
	return YES;
}

/// Metal 장치 · 파이프라인 · 초기 텍스처를 생성한다.
///
/// - Parameters:
///   - width: 초기 PC-98 화면 너비.
///   - height: 초기 PC-98 화면 높이.
/// - Returns: 성공하면 `YES`.
static BOOL createMetalResources(int width, int height) {

	NSError	*error = nil;

	s_device = MTLCreateSystemDefaultDevice();
	if (s_device == nil) {
		fprintf(stderr, "Error: Metal device not available\n");
		return NO;
	}
	s_commandQueue = [s_device newCommandQueue];
	if (s_commandQueue == nil) {
		fprintf(stderr, "Error: Metal command queue creation failed\n");
		return NO;
	}

	id<MTLLibrary> library = [s_device newLibraryWithSource:s_shaderSource options:nil error:&error];
	if (library == nil) {
		fprintf(stderr, "Error: Metal shader compile: %s\n", error.localizedDescription.UTF8String);
		return NO;
	}
	MTLRenderPipelineDescriptor *pipelineDescriptor = [[MTLRenderPipelineDescriptor alloc] init];
	pipelineDescriptor.vertexFunction = [library newFunctionWithName:@"np2_vertex"];
	pipelineDescriptor.fragmentFunction = [library newFunctionWithName:@"np2_fragment"];
	pipelineDescriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
	s_pipeline = [s_device newRenderPipelineStateWithDescriptor:pipelineDescriptor error:&error];
	if (s_pipeline == nil) {
		fprintf(stderr, "Error: Metal pipeline creation: %s\n", error.localizedDescription.UTF8String);
		return NO;
	}

	if (!allocateTextures(width, height)) {
		return NO;
	}
	s_inflightSemaphore = dispatch_semaphore_create(MACSCRN_INFLIGHT);
	buildConversionTable();
	if (!macshader_initialize((__bridge void *)s_device)) {
		fprintf(stderr, "Warning: Slang shader FilterChain initialization failed\n");
	}
	macshader_ensure_default_shaders();
	return YES;
}

/// GPU 에 제출된 모든 in-flight 프레임이 완료될 때까지 대기한다.
static void drainInflightFrames(void) {

	if (s_inflightSemaphore == nil) {
		return;
	}
	for (int index = 0; index < MACSCRN_INFLIGHT; index++) {
		dispatch_semaphore_wait(s_inflightSemaphore, DISPATCH_TIME_FOREVER);
	}
	for (int index = 0; index < MACSCRN_INFLIGHT; index++) {
		dispatch_semaphore_signal(s_inflightSemaphore);
	}
}

/// 원본 종횡비를 유지한 레터박스 보정 뷰포트 영역을 계산한다.
///
/// - Parameters:
///   - outputWidth: 출력 drawable 너비.
///   - outputHeight: 출력 drawable 높이.
///   - viewRect: 계산된 뷰포트 영역이 저장될 포인터.
static void calcViewRect(double outputWidth, double outputHeight, CGRect *viewRect) {

	double	viewWidth;
	double	viewHeight;

	if ((scrnmng.width <= 0) || (scrnmng.height <= 0)) {
		*viewRect = CGRectMake(0.0, 0.0, outputWidth, outputHeight);
		return;
	}
	if ((outputWidth * scrnmng.height) < (outputHeight * scrnmng.width)) {
		viewWidth = outputWidth;
		viewHeight = floor((outputWidth * scrnmng.height) / scrnmng.width);
	} else {
		viewWidth = floor((outputHeight * scrnmng.width) / scrnmng.height);
		viewHeight = outputHeight;
	}
	viewRect->origin.x = floor((outputWidth - viewWidth) / 2.0);
	viewRect->origin.y = floor((outputHeight - viewHeight) / 2.0);
	viewRect->size.width = viewWidth;
	viewRect->size.height = viewHeight;
}

/// 현재 `s_pixels` 내용을 Metal 텍스처로 업로드하고 화면에 표시한다.
static void presentFrame(void) {

	if ((!scrnmng.enable) || (s_view == nil) || (s_pixels == NULL)) {
		return;
	}
	if (!(s_window.occlusionState & NSWindowOcclusionStateVisible)) {
		return;
	}
	@autoreleasepool {
		CAMetalLayer *metalLayer = (CAMetalLayer *)s_view.layer;
		CGSize drawableSize = metalLayer.drawableSize;
		CGRect viewRect;
		MACSCRNPARAMS params;
		const void *uploadBytes;
		int width = scrnmng.width;
		int height = scrnmng.height;

		if ((width <= 0) || (height <= 0) || (drawableSize.width <= 0.0) || (drawableSize.height <= 0.0)) {
			return;
		}

		BOOL useSlangShader = macshader_is_active() ? TRUE : FALSE;
		if (useSlangShader) {
			/* FilterChain 패스별 단일 유니폼 버퍼와 중간 렌더타깃의 CPU/GPU 경합을 방지한다 */
			drainInflightFrames();
		}

		dispatch_semaphore_wait(s_inflightSemaphore, DISPATCH_TIME_FOREVER);
		id<CAMetalDrawable> drawable = [metalLayer nextDrawable];
		if (drawable == nil) {
			dispatch_semaphore_signal(s_inflightSemaphore);
			return;
		}
		s_textureIndex = (s_textureIndex + 1) % MACSCRN_INFLIGHT;
		id<MTLTexture> texture = s_textures[s_textureIndex];

		if (scrnmng.bpp == 32) {
			if (useSlangShader) {
				/* XRGB8888 의 미정의 알파 바이트를 0xFF 로 채워 Slang 셰이더의 알파 샘플링 오류를 방지한다 */
				int pixelCount = width * height;
				const UINT32 *sourcePixels = (const UINT32 *)s_pixels;
				for (int index = 0; index < pixelCount; index++) {
					s_convertBuffer[index] = sourcePixels[index] | 0xff000000u;
				}
				uploadBytes = s_convertBuffer;
			} else {
				/* 32bpp XRGB8888 (B,G,R,X) 은 BGRA8Unorm 텍스처로 무변환 업로드하고 셰이더에서 알파를 1.0 고정한다 */
				uploadBytes = s_pixels;
			}
		} else {
			int pixelCount = width * height;
			const UINT16 *sourcePixels = (const UINT16 *)s_pixels;
			for (int index = 0; index < pixelCount; index++) {
				s_convertBuffer[index] = s_rgb565ToBgra[sourcePixels[index]];
			}
			uploadBytes = s_convertBuffer;
		}

		[texture replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)width, (NSUInteger)height)
				   mipmapLevel:0
					 withBytes:uploadBytes
				   bytesPerRow:(NSUInteger)width * sizeof(UINT32)];

		MTLRenderPassDescriptor *passDescriptor = [MTLRenderPassDescriptor renderPassDescriptor];
		passDescriptor.colorAttachments[0].texture = drawable.texture;
		passDescriptor.colorAttachments[0].loadAction = MTLLoadActionClear;
		passDescriptor.colorAttachments[0].storeAction = MTLStoreActionStore;
		passDescriptor.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);

		id<MTLCommandBuffer> commandBuffer = [s_commandQueue commandBuffer];
		BOOL renderedWithSlang = FALSE;
		if (useSlangShader) {
			renderedWithSlang = macshader_render((__bridge void *)texture,
												 width,
												 height,
												 drawableSize.width,
												 drawableSize.height,
												 (__bridge void *)commandBuffer,
												 (__bridge void *)passDescriptor) ? TRUE : FALSE;
		}

		if (!renderedWithSlang) {
			calcViewRect(drawableSize.width, drawableSize.height, &viewRect);
			ZeroMemory(&params, sizeof(params));
			params.sourceSize[0] = (float)width;
			params.sourceSize[1] = (float)height;
			params.viewOrigin[0] = (float)viewRect.origin.x;
			params.viewOrigin[1] = (float)viewRect.origin.y;
			params.viewSize[0] = (float)viewRect.size.width;
			params.viewSize[1] = (float)viewRect.size.height;

			BOOL scanlineVisible = (np2oscfg.SCANLINE != 0) && (np2oscfg.SCANPCT > 0) &&
								   (viewRect.size.height >= (height * 2));
			if (np2oscfg.SMOOTH != 0) {
				params.prescale[0] = (float)MAX(1, (int)viewRect.size.width / width);
				params.prescale[1] = (float)MAX(1, (int)viewRect.size.height / height);
				params.verticalNearest = scanlineVisible ? 1.0f : 0.0f;
			}
			if (scanlineVisible) {
				params.scanlineStrength = (float)MIN(np2oscfg.SCANPCT, 100) / 100.0f;
			}

			id<MTLRenderCommandEncoder> encoder = [commandBuffer renderCommandEncoderWithDescriptor:passDescriptor];
			[encoder setRenderPipelineState:s_pipeline];
			[encoder setViewport:(MTLViewport){viewRect.origin.x, viewRect.origin.y,
												viewRect.size.width, viewRect.size.height, 0.0, 1.0}];
			[encoder setFragmentTexture:texture atIndex:0];
			[encoder setFragmentBytes:&params length:sizeof(params) atIndex:0];
			[encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
			[encoder endEncoding];
		}

		dispatch_semaphore_t semaphore = s_inflightSemaphore;
		[commandBuffer addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
			(void)buffer;
			dispatch_semaphore_signal(semaphore);
		}];
		[commandBuffer presentDrawable:drawable];
		[commandBuffer commit];
	}
}

/// 동적 해상도 변경 시 GPU 완료를 기다린 뒤 픽셀 버퍼 · 변환 버퍼 · 3-ring Metal 텍스처를 안전하게 재할당한다.
///
/// - Parameters:
///   - newWidth: 새 화면 너비(픽셀).
///   - newHeight: 새 화면 높이(픽셀).
static void resizeScreenBuffers(int newWidth, int newHeight) {

	void		*newPixels;
	UINT32		*newConvertBuffer;
	id<MTLTexture>	newTextures[MACSCRN_INFLIGHT];
	int			index;

	if ((!scrnmng.enable) || (s_device == nil) || (newWidth <= 0) || (newHeight <= 0)) {
		return;
	}
	if ((newWidth == scrnmng.width) && (newHeight == scrnmng.height)) {
		return;
	}

	newPixels = calloc((size_t)newWidth * (size_t)newHeight, (size_t)(scrnmng.bpp / 8));
	newConvertBuffer = (UINT32 *)calloc((size_t)newWidth * (size_t)newHeight, sizeof(UINT32));
	if ((newPixels == NULL) || (newConvertBuffer == NULL)) {
		free(newPixels);
		free(newConvertBuffer);
		return;
	}

	MTLTextureDescriptor *textureDescriptor =
		[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
														   width:(NSUInteger)newWidth
														  height:(NSUInteger)newHeight
													   mipmapped:NO];
	textureDescriptor.usage = MTLTextureUsageShaderRead;
	for (index = 0; index < MACSCRN_INFLIGHT; index++) {
		newTextures[index] = [s_device newTextureWithDescriptor:textureDescriptor];
		if (newTextures[index] == nil) {
			free(newPixels);
			free(newConvertBuffer);
			return;
		}
	}

	/* GPU 가 이전 텍스처를 모두 반납할 때까지 동기화한다 */
	for (index = 0; index < MACSCRN_INFLIGHT; index++) {
		dispatch_semaphore_wait(s_inflightSemaphore, DISPATCH_TIME_FOREVER);
	}

	free(s_pixels);
	free(s_convertBuffer);
	s_pixels = newPixels;
	s_convertBuffer = newConvertBuffer;
	for (index = 0; index < MACSCRN_INFLIGHT; index++) {
		s_textures[index] = newTextures[index];
	}
	s_textureIndex = 0;

	scrnmng.width = newWidth;
	scrnmng.height = newHeight;
	scrnmng.pc98surf = s_pixels;
	scrnmng.dispsurf = s_pixels;
	scrnsurf.width = newWidth;
	scrnsurf.height = newHeight;
	scrnsurf.bpp = scrnmng.bpp;
	scrnsurf.xalign = scrnmng.bpp / 8;
	scrnsurf.yalign = newWidth * scrnsurf.xalign;

	for (index = 0; index < MACSCRN_INFLIGHT; index++) {
		dispatch_semaphore_signal(s_inflightSemaphore);
	}

	if (s_window != nil) {
		s_window.contentMinSize = NSMakeSize(MAX(160, newWidth / 2), MAX(100, newHeight / 2));
		if (!isWindowFullScreen()) {
			s_window.contentAspectRatio = NSMakeSize(newWidth, newHeight);
		}
		[s_view updateDrawableSize];
	}
}


// ---- 창 크기 · 배치 보조

/// 설정된 창 배율(`np2oscfg.WINSCALE`)을 정규화해 반환한다 (`1` 또는 `2`).
///
/// - Returns: 창 배율 (`1` 또는 `2`).
static int winscale(void) {

	return (np2oscfg.WINSCALE >= 2) ? 2 : 1;
}

/// 지정한 화면의 가시 영역 안에 들어가도록 콘텐츠 크기를 원본 비율을 유지해 보정한다.
///
/// - Parameters:
///   - window: 프레임 여백 계산에 사용할 창.
///   - screen: 크기를 제한할 대상 화면 (`nil`이면 최소 크기와 비율만 보정).
///   - desiredSize: 희망 콘텐츠 크기.
///   - baseWidth: 원본 PC-98 화면 너비.
///   - baseHeight: 원본 PC-98 화면 높이.
/// - Returns: 화면 가시 영역을 넘지 않는 보정된 콘텐츠 크기.
static NSSize fitContentSizeToScreen(NSWindow *window,
									  NSScreen *screen,
									  NSSize desiredSize,
									  int baseWidth,
									  int baseHeight) {

	CGFloat	minWidth;
	CGFloat	minHeight;
	NSSize	result;

	minWidth = (CGFloat)baseWidth / 2.0;
	minHeight = (CGFloat)baseHeight / 2.0;
	result.width = MAX(desiredSize.width, minWidth);
	result.height = round((result.width * (CGFloat)baseHeight) / (CGFloat)baseWidth);
	if (result.height < minHeight) {
		result.height = minHeight;
		result.width = round((result.height * (CGFloat)baseWidth) / (CGFloat)baseHeight);
	}
	if (screen != nil) {
		NSRect	probeContent = NSMakeRect(0.0, 0.0, result.width, result.height);
		NSRect	probeFrame = [window frameRectForContentRect:probeContent];
		CGFloat	frameDeltaWidth = probeFrame.size.width - result.width;
		CGFloat	frameDeltaHeight = probeFrame.size.height - result.height;
		NSRect	visibleFrame = screen.visibleFrame;
		CGFloat	maxContentWidth = MAX(minWidth, visibleFrame.size.width - frameDeltaWidth);
		CGFloat	maxContentHeight = MAX(minHeight, visibleFrame.size.height - frameDeltaHeight);

		if ((result.width > maxContentWidth) || (result.height > maxContentHeight)) {
			CGFloat scale = MIN(maxContentWidth / (CGFloat)baseWidth, maxContentHeight / (CGFloat)baseHeight);
			result.width = MAX(minWidth, floor((CGFloat)baseWidth * scale));
			result.height = MAX(minHeight, round((result.width * (CGFloat)baseHeight) / (CGFloat)baseWidth));
		}
	}
	return result;
}

/// `NSUserDefaults`에 저장된 창 위치·크기를 복원하고, 모니터 범위를 벗어나면 안전하게 보정한다.
///
/// - Parameters:
///   - baseWidth: 초기 PC-98 화면 너비.
///   - baseHeight: 초기 PC-98 화면 높이.
static void restoreWindowFrame(int baseWidth, int baseHeight) {

	double		savedX;
	double		savedY;
	double		savedWidth;
	double		savedHeight;
	NSRect		desiredContentRect;
	NSRect		desiredFrame;
	NSScreen	*targetScreen;
	CGFloat		bestIntersectionArea;
	NSSize		fittedContentSize;

	if (!macprefs_load_window_rect(&savedX, &savedY, &savedWidth, &savedHeight)) {
		[s_window center];
		return;
	}
	fittedContentSize = fitContentSizeToScreen(s_window, nil, NSMakeSize(savedWidth, savedHeight), baseWidth, baseHeight);
	desiredContentRect = NSMakeRect(savedX, savedY, fittedContentSize.width, fittedContentSize.height);
	desiredFrame = [s_window frameRectForContentRect:desiredContentRect];

	targetScreen = nil;
	bestIntersectionArea = 0.0;
	for (NSScreen *screen in NSScreen.screens) {
		NSRect intersection = NSIntersectionRect(desiredFrame, screen.visibleFrame);
		CGFloat area = intersection.size.width * intersection.size.height;
		if (area > bestIntersectionArea) {
			bestIntersectionArea = area;
			targetScreen = screen;
		}
	}

	if (targetScreen == nil) {
		NSScreen *fallbackScreen = (NSScreen.mainScreen != nil) ? NSScreen.mainScreen : NSScreen.screens.firstObject;
		fittedContentSize = fitContentSizeToScreen(s_window, fallbackScreen, fittedContentSize, baseWidth, baseHeight);
		[s_window setContentSize:fittedContentSize];
		[s_window center];
		return;
	}

	fittedContentSize = fitContentSizeToScreen(s_window, targetScreen, fittedContentSize, baseWidth, baseHeight);
	desiredContentRect = NSMakeRect(savedX, savedY, fittedContentSize.width, fittedContentSize.height);
	desiredFrame = [s_window frameRectForContentRect:desiredContentRect];

	NSRect visibleFrame = targetScreen.visibleFrame;
	if (desiredFrame.size.width <= visibleFrame.size.width) {
		desiredFrame.origin.x = MIN(MAX(desiredFrame.origin.x, NSMinX(visibleFrame)),
									NSMaxX(visibleFrame) - desiredFrame.size.width);
	} else {
		desiredFrame.origin.x = NSMinX(visibleFrame);
	}
	if (desiredFrame.size.height <= visibleFrame.size.height) {
		desiredFrame.origin.y = MIN(MAX(desiredFrame.origin.y, NSMinY(visibleFrame)),
									NSMaxY(visibleFrame) - desiredFrame.size.height);
	} else {
		desiredFrame.origin.y = NSMaxY(visibleFrame) - desiredFrame.size.height;
	}
	[s_window setFrame:desiredFrame display:NO];
}


// ---- scrnmng 공개 API (`sdl/scrnmng.h`)

void scrnmng_initialize(void) {

	ZeroMemory(&scrnmng, sizeof(scrnmng));
	ZeroMemory(&scrnsurf, sizeof(scrnsurf));
	scrnmng.width = 640;
	scrnmng.height = 400;
	scrnmng.bpp = 16;
	s_locked = FALSE;
}

void scrnmng_getsize(int *pw, int *ph) {

	if (pw != NULL) {
		*pw = scrnmng.width;
	}
	if (ph != NULL) {
		*ph = scrnmng.height;
	}
}

BRESULT scrnmng_create(UINT8 mode) {

	int		width;
	int		height;
	NSRect	contentRect;

	width = (scrnmng.width > 0) ? scrnmng.width : 640;
	height = (scrnmng.height > 0) ? scrnmng.height : 400;
	scrnmng.width = width;
	scrnmng.height = height;
	scrnmng.bpp = draw32bit ? 32 : 16;

	s_pixels = calloc((size_t)width * (size_t)height, (size_t)(scrnmng.bpp / 8));
	s_convertBuffer = (UINT32 *)calloc((size_t)width * (size_t)height, sizeof(UINT32));
	if ((s_pixels == NULL) || (s_convertBuffer == NULL)) {
		free(s_pixels);
		free(s_convertBuffer);
		s_pixels = NULL;
		s_convertBuffer = NULL;
		fprintf(stderr, "Error: Couldn't allocate screen buffer\n");
		return FAILURE;
	}
	scrnmng.pc98surf = s_pixels;
	scrnmng.dispsurf = s_pixels;

	if (!createMetalResources(width, height)) {
		free(s_pixels);
		free(s_convertBuffer);
		s_pixels = NULL;
		s_convertBuffer = NULL;
		scrnmng.pc98surf = NULL;
		scrnmng.dispsurf = NULL;
		return FAILURE;
	}

	contentRect = NSMakeRect(0.0, 0.0, width * winscale(), height * winscale());
	s_window = [[NSWindow alloc] initWithContentRect:contentRect
										   styleMask:(NSWindowStyleMaskTitled |
													  NSWindowStyleMaskClosable |
													  NSWindowStyleMaskMiniaturizable |
													  NSWindowStyleMaskResizable)
											 backing:NSBackingStoreBuffered
											   defer:NO];
	s_window.releasedWhenClosed = NO;
	s_window.title = [NSString stringWithUTF8String:s_appName];
	s_window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
	s_window.contentMinSize = NSMakeSize(MAX(160, width / 2), MAX(100, height / 2));
	s_window.contentAspectRatio = NSMakeSize(width, height);
	s_window.acceptsMouseMovedEvents = YES;

	s_pendingWinScale = FALSE;
	s_isLiveResizing = FALSE;
	s_isTransitioningFullScreen = FALSE;

	s_view = [[NP2MetalView alloc] initWithFrame:contentRect];
	s_window.contentView = s_view;
	restoreWindowFrame(width, height);
	[s_view updateDrawableSize];

	s_windowDelegate = [[NP2MainWindowDelegate alloc] init];
	s_window.delegate = s_windowDelegate;
	[s_window makeKeyAndOrderFront:nil];
	[s_window makeFirstResponder:s_view];
	[NSApp activateIgnoringOtherApps:YES];

	scrnsurf.width = width;
	scrnsurf.height = height;
	scrnsurf.bpp = scrnmng.bpp;
	scrnsurf.xalign = scrnmng.bpp / 8;
	scrnsurf.yalign = width * scrnsurf.xalign;
	scrnsurf.extend = 0;
	scrnsurf.ptr = NULL;

	scrnmng.flag = SCRNFLAG_ENABLE;
	scrnmng.enable = TRUE;
	s_locked = FALSE;

	if ((np2oscfg.SLANGON != 0) && (np2oscfg.SLANGSHD[0] != '\0')) {
		char shaderError[256];
		if (!macshader_load_preset(np2oscfg.SLANGSHD, shaderError, sizeof(shaderError))) {
			fprintf(stderr, "Warning: Failed to load Slang shader '%s': %s\n",
					np2oscfg.SLANGSHD, shaderError);
		}
	}

	if (mode & SCRNMODE_FULLSCREEN) {
		scrnmng_setfullscreen(TRUE);
	}
	return SUCCESS;
}

void scrnmng_destroy(void) {

	int	index;

	scrnmng.enable = FALSE;
	scrnmng.flag = 0;
	s_locked = FALSE;

	if (s_window != nil) {
		saveCurrentWindowFrame();
		s_window.delegate = nil;
		[s_window orderOut:nil];
		[s_window close];
		s_window = nil;
	}
	s_windowDelegate = nil;
	s_view = nil;

	if (s_inflightSemaphore != nil) {
		for (index = 0; index < MACSCRN_INFLIGHT; index++) {
			dispatch_semaphore_wait(s_inflightSemaphore, DISPATCH_TIME_FOREVER);
		}
		for (index = 0; index < MACSCRN_INFLIGHT; index++) {
			s_textures[index] = nil;
			dispatch_semaphore_signal(s_inflightSemaphore);
		}
		s_inflightSemaphore = nil;
	}
	macshader_shutdown();
	s_pipeline = nil;
	s_commandQueue = nil;
	s_device = nil;

	free(s_pixels);
	free(s_convertBuffer);
	s_pixels = NULL;
	s_convertBuffer = NULL;
	scrnmng.pc98surf = NULL;
	scrnmng.dispsurf = NULL;
}

RGB16 scrnmng_makepal16(RGB32 pal32) {

	RGB16	ret;

	ret = (pal32.p.r & 0xf8) << 8;
	ret += (pal32.p.g & 0xfc) << 3;
	ret += pal32.p.b >> 3;
	return ret;
}

void scrnmng_setwidth(int posx, int width) {

	(void)posx;
	if ((width > 0) && (width != scrnmng.width)) {
		resizeScreenBuffers(width, scrnmng.height);
	}
}

void scrnmng_setheight(int posy, int height) {

	(void)posy;
	if ((height > 0) && (height != scrnmng.height)) {
		resizeScreenBuffers(scrnmng.width, height);
	}
}

const SCRNSURF *scrnmng_surflock(void) {

	if ((!scrnmng.enable) || (s_pixels == NULL)) {
		return NULL;
	}
	s_locked = TRUE;
	scrnsurf.width = scrnmng.width;
	scrnsurf.height = scrnmng.height;
	scrnsurf.bpp = scrnmng.bpp;
	scrnsurf.xalign = scrnmng.bpp / 8;
	scrnsurf.yalign = scrnmng.width * scrnsurf.xalign;
	scrnsurf.extend = 0;
	scrnsurf.ptr = (UINT8 *)s_pixels;
	return &scrnsurf;
}

void scrnmng_surfunlock(const SCRNSURF *surf) {

	if ((surf != NULL) && (s_locked)) {
		s_locked = FALSE;
		presentFrame();
	}
}

void scrnmng_update(void) {

	presentFrame();
}

void scrnmng_updatecursor(void) {
}

void scrnmng_updatefsres(void) {

#if defined(SUPPORT_WAB)
	if ((np2wab.relay & 0x3) && (np2wab.wndWidth > 0) && (np2wab.wndHeight > 0)) {
		resizeScreenBuffers(np2wab.wndWidth, np2wab.wndHeight);
	}
#endif
}

void scrnmng_blthdc(void) {
}

void scrnmng_bltwab(void) {

#if defined(SUPPORT_WAB)
	size_t	pixelCount;
	size_t	maxWabPixels;

	if ((!scrnmng.enable) || (s_pixels == NULL) || (np2wabwnd.pBuffer == NULL)) {
		return;
	}
	pixelCount = (size_t)scrnmng.width * (size_t)scrnmng.height;
	maxWabPixels = (size_t)WAB_MAX_WIDTH * (size_t)WAB_MAX_HEIGHT;
	if (pixelCount > maxWabPixels) {
		pixelCount = maxWabPixels;
	}
	if (scrnmng.bpp == 32) {
		memcpy(s_pixels, np2wabwnd.pBuffer, pixelCount * sizeof(UINT32));
	} else {
		const UINT32 *src = (const UINT32 *)np2wabwnd.pBuffer;
		UINT16 *dst = (UINT16 *)s_pixels;
		for (size_t index = 0; index < pixelCount; index++) {
			UINT32 pixel = src[index];
			UINT16 r5 = (UINT16)((pixel >> 19) & 0x1f);
			UINT16 g6 = (UINT16)((pixel >> 10) & 0x3f);
			UINT16 b5 = (UINT16)((pixel >> 3) & 0x1f);
			dst[index] = (UINT16)((r5 << 11) | (g6 << 5) | b5);
		}
	}
	presentFrame();
#endif
}

void *scrnmng_getnativewindow(void) {

	return (__bridge void *)s_window;
}

void scrnmng_setfullscreen(BOOL full) {

	BOOL	wantFullScreen;

	wantFullScreen = full ? TRUE : FALSE;
	if ((s_window == nil) || (wantFullScreen == isWindowFullScreen())) {
		return;
	}
	[s_window toggleFullScreen:nil];
}

int scrnmng_getwinscale(void) {

	NSSize	size;

	if ((s_window == nil) || (s_view == nil) || (isWindowFullScreen()) ||
		(scrnmng.width <= 0) || (scrnmng.height <= 0)) {
		return 0;
	}
	size = s_view.bounds.size;
	if ((fabs(size.width - (double)scrnmng.width) < 0.5) &&
		(fabs(size.height - (double)scrnmng.height) < 0.5)) {
		return 1;
	}
	if ((fabs(size.width - (double)(scrnmng.width * 2)) < 0.5) &&
		(fabs(size.height - (double)(scrnmng.height * 2)) < 0.5)) {
		return 2;
	}
	return 0;
}

void scrnmng_setwinscale(void) {

	NSSize	contentSize;

	if (s_window == nil) {
		return;
	}
	if (isWindowFullScreen()) {
		s_pendingWinScale = TRUE;
		return;
	}
	s_pendingWinScale = FALSE;
	contentSize = NSMakeSize(scrnmng.width * winscale(), scrnmng.height * winscale());
	contentSize = fitContentSizeToScreen(s_window, s_window.screen, contentSize, scrnmng.width, scrnmng.height);
	if (NSEqualSizes(s_window.contentView.frame.size, contentSize)) {
		return;
	}
	[s_window setContentSize:contentSize];
	[s_window center];
	saveCurrentWindowFrame();
}


// ---- 이벤트 루프용 보조 함수 (`macscrn.h`)

BOOL macscrn_content_center(double *globalX, double *globalY) {

	NSRect	rectInScreen;
	CGFloat	primaryScreenHeight;

	if ((s_view == nil) || (s_window == nil) || (NSScreen.screens.count == 0)) {
		return FALSE;
	}
	rectInScreen = [s_window convertRectToScreen:[s_view convertRect:s_view.bounds toView:nil]];
	primaryScreenHeight = NSScreen.screens[0].frame.size.height;
	*globalX = NSMidX(rectInScreen);
	*globalY = primaryScreenHeight - NSMidY(rectInScreen);
	return TRUE;
}

BOOL macscrn_mouse_scale(double *scaleX, double *scaleY) {

	NSSize	boundsSize;
	CGRect	viewRect;

	if (scaleX != NULL) {
		*scaleX = 1.0;
	}
	if (scaleY != NULL) {
		*scaleY = 1.0;
	}
	if ((s_view == nil) || (scrnmng.width <= 0) || (scrnmng.height <= 0)) {
		return FALSE;
	}
	boundsSize = s_view.bounds.size;
	calcViewRect(boundsSize.width, boundsSize.height, &viewRect);
	if ((viewRect.size.width <= 0.0) || (viewRect.size.height <= 0.0)) {
		return FALSE;
	}
	if (scaleX != NULL) {
		*scaleX = (double)scrnmng.width / viewRect.size.width;
	}
	if (scaleY != NULL) {
		*scaleY = (double)scrnmng.height / viewRect.size.height;
	}
	return TRUE;
}

BOOL macscrn_is_in_content(NSPoint locationInWindow) {

	if (s_view == nil) {
		return NO;
	}
	NSPoint point = [s_view convertPoint:locationInWindow fromView:nil];
	return NSPointInRect(point, s_view.bounds);
}

BOOL macscrn_window_to_logical(NSPoint locationInWindow, int *logicalX, int *logicalY) {

	CGRect	viewRect;
	NSRect	bounds;
	NSPoint	point;
	double	logicalCoordX;
	double	logicalCoordY;

	if ((s_view == nil) || (scrnmng.width <= 0) || (scrnmng.height <= 0)) {
		return NO;
	}
	bounds = s_view.bounds;
	point = [s_view convertPoint:locationInWindow fromView:nil];
	calcViewRect(bounds.size.width, bounds.size.height, &viewRect);
	if ((viewRect.size.width <= 0.0) || (viewRect.size.height <= 0.0)) {
		return NO;
	}
	logicalCoordX = ((point.x - viewRect.origin.x) * scrnmng.width) / viewRect.size.width;
	logicalCoordY = (((bounds.size.height - point.y) - viewRect.origin.y) * scrnmng.height) / viewRect.size.height;
	*logicalX = (int)MIN(MAX(floor(logicalCoordX), 0.0), (double)(scrnmng.width - 1));
	*logicalY = (int)MIN(MAX(floor(logicalCoordY), 0.0), (double)(scrnmng.height - 1));
	return ((logicalCoordX >= 0.0) && (logicalCoordX < scrnmng.width) &&
			(logicalCoordY >= 0.0) && (logicalCoordY < scrnmng.height)) ? YES : NO;
}

BOOL macscrn_apply_slang_shader(BOOL enabled,
								const char *relativePath,
								char *errorBuffer,
								size_t errorBufferSize) {

	if ((errorBuffer != NULL) && (errorBufferSize > 0)) {
		errorBuffer[0] = '\0';
	}
	drainInflightFrames();

	if ((!enabled) || (relativePath == NULL) || (relativePath[0] == '\0')) {
		macshader_unload();
		presentFrame();
		return TRUE;
	}

	bool loaded = macshader_load_preset(relativePath, errorBuffer, errorBufferSize);
	presentFrame();
	return loaded ? TRUE : FALSE;
}

BOOL macscrn_is_slang_shader_active(void) {

	return macshader_is_active() ? TRUE : FALSE;
}
