/**
 * @file	macshader.h
 * @brief	OpenEmuShaders 프레임워크와 Metal 렌더러(`macscrn.m`)를 연결하는 Slang 쉐이더 브리지 인터페이스
 */

#pragma once

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 프리셋 열거 콜백 함수 포인터 타입.
///
/// - Parameters:
///   - relativePath: `shaders` 루트 기준 `.slangp` 프리셋의 상대 경로 (UTF-8).
///   - context: 호출자가 전달한 컨텍스트 포인터.
typedef void (*MACSHADER_ENUM_CALLBACK)(const char *relativePath, void *context);

/// Slang 쉐이더 매니저(`FilterChain`)를 지정한 Metal 장치로 초기화한다.
///
/// - Parameters:
///   - metalDevice: `(__bridge void *)` 로 전달한 `id<MTLDevice>` 포인터.
/// - Returns: 초기화에 성공하면 `true`, 실패하면 `false`.
bool macshader_initialize(void *metalDevice);

/// Slang 쉐이더 매니저와 보유한 Metal 리소스를 해제한다.
void macshader_shutdown(void);

/// `~/Library/Application Support/np2kai/shaders` 디렉터리를 확인하고,
/// 폴더가 없거나 `.slangp` 프리셋이 비어 있으면 번들된 기본 쉐이더를 설치한다.
void macshader_ensure_default_shaders(void);

/// `shaders` 디렉터리 아래의 모든 `.slangp` 프리셋 상대 경로를 자연 정렬 순서로 열거한다.
///
/// - Parameters:
///   - callback: 각 프리셋 경로마다 호출될 콜백 함수.
///   - context: 콜백에 그대로 전달할 사용자 컨텍스트 포인터.
void macshader_enumerate_presets(MACSHADER_ENUM_CALLBACK callback, void *context);

/// 지정한 상대 경로의 `.slangp` 프리셋을 컴파일하여 활성 `FilterChain`에 적용한다.
///
/// - Parameters:
///   - relativePath: `shaders` 디렉터리 기준 상대 경로 (예: `"crt/crt-geom.slangp"`).
///   - errorBuffer: 실패 시 오류 메시지를 기록할 UTF-8 버퍼 (`NULL` 허용).
///   - errorBufferSize: `errorBuffer`의 크기(바이트).
/// - Returns: 컴파일 및 적용에 성공하면 `true`, 실패하면 `false`.
bool macshader_load_preset(const char *relativePath, char *errorBuffer, size_t errorBufferSize);

/// 현재 활성화된 Slang 쉐이더를 해제하고 비활성 상태로 되돌린다.
void macshader_unload(void);

/// 현재 유효한 Slang 쉐이더가 로드되어 활성화되어 있는지 반환한다.
///
/// - Returns: Slang 쉐이더가 활성 상태이면 `true`, 아니면 `false`.
bool macshader_is_active(void);

/// 활성 `FilterChain`을 사용해 원본 텍스처에 Slang 멀티패스 쉐이더를 적용하여 렌더링한다.
///
/// - Parameters:
///   - sourceTexture: `(__bridge void *)` 로 전달한 원본 `id<MTLTexture>`.
///   - sourceWidth: 원본 PC-98 / WAB 화면 너비(픽셀).
///   - sourceHeight: 원본 PC-98 / WAB 화면 높이(픽셀).
///   - drawableWidth: 출력 drawable 너비(픽셀).
///   - drawableHeight: 출력 drawable 높이(픽셀).
///   - commandBuffer: `(__bridge void *)` 로 전달한 `id<MTLCommandBuffer>`.
///   - renderPassDescriptor: `(__bridge void *)` 로 전달한 최종 출력용 `MTLRenderPassDescriptor *`.
/// - Returns: 렌더링 인코딩을 수행했으면 `true`, 쉐이더가 비활성이거나 인자가 잘못되었으면 `false`.
bool macshader_render(void *sourceTexture,
                      int sourceWidth,
                      int sourceHeight,
                      double drawableWidth,
                      double drawableHeight,
                      void *commandBuffer,
                      void *renderPassDescriptor);

#ifdef __cplusplus
}
#endif
