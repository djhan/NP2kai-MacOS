/**
 * @file	macscrn.h
 * @brief	Metal 화면 모듈(`macscrn.m`)이 이벤트 루프 및 창 관리에 제공하는 보조 함수
 */

#pragma once

#if defined(__OBJC__)

/// 메인 창 좌표를 레터박스를 보정한 PC-98 논리 좌표(`0..width-1`, `0..height-1`)로 변환한다.
///
/// - Parameters:
///   - locationInWindow: `NSEvent.locationInWindow` 값 (창 좌표계, 포인트 단위).
///   - logicalX: 변환된 논리 X 좌표를 받을 포인터. 화면 밖이면 가장자리로 잘린 값이 들어간다.
///   - logicalY: 변환된 논리 Y 좌표를 받을 포인터. 화면 밖이면 가장자리로 잘린 값이 들어간다.
/// - Returns: 위치가 PC-98 화면(레터박스 제외) 안이면 `YES`.
///
/// # 예제
/// ```objc
/// int logicalX, logicalY;
/// if (macscrn_window_to_logical(event.locationInWindow, &logicalX, &logicalY)) {
///     // 논리 좌표 사용
/// }
/// ```
BOOL macscrn_window_to_logical(NSPoint locationInWindow, int *logicalX, int *logicalY);

/// 위치가 메인 창의 콘텐츠 영역(타이틀 바 제외) 안인지 반환한다.
///
/// - Parameters:
///   - locationInWindow: `NSEvent.locationInWindow` 값.
/// - Returns: 콘텐츠 영역 안이면 `YES`.
BOOL macscrn_is_in_content(NSPoint locationInWindow);

#endif

#ifdef __cplusplus
extern "C" {
#endif

/// 메인 창 콘텐츠 영역의 중앙을 CoreGraphics 전역 좌표(주 화면 왼쪽 위 원점)로 구한다.
///
/// - Parameters:
///   - globalX: X 좌표를 받을 포인터.
///   - globalY: Y 좌표를 받을 포인터.
/// - Returns: 창이 있어 좌표를 구했으면 `TRUE`.
BOOL macscrn_content_center(double *globalX, double *globalY);

/// 창 크기에 종속되지 않도록 PC-98 기준 해상도(`640×400`) 대비 고정 기준 계수(`0.5`)를 논리 너비에 등방 비례해 반환한다.
///
/// - Parameters:
///   - scaleX: 가로 스케일(`clamp(0.5 * logicalWidth / 640.0, 0.25, 2.0)`)을 받을 포인터 (`NULL` 허용).
///   - scaleY: 세로 스케일(가로와 동일한 등방 스케일)을 받을 포인터 (`NULL` 허용).
/// - Returns: 유효한 논리 해상도가 있어 스케일을 계산했으면 `TRUE`, 아니면 `FALSE`(기본값 `0.5` 설정).
BOOL macscrn_mouse_scale(double *scaleX, double *scaleY);

/// Slang 쉐이더 활성 여부와 프리셋을 실시간으로 적용하고 메인 창 화면을 즉시 갱신한다.
///
/// - Parameters:
///   - enabled: Slang 쉐이더를 활성화하려면 `TRUE`, 내장 1-pass 렌더러로 되돌리려면 `FALSE`.
///   - relativePath: `shaders` 디렉터리 기준 `.slangp` 상대 경로 (`enabled == FALSE` 이면 `NULL` 허용).
///   - errorBuffer: 컴파일/로드 실패 시 오류 메시지를 기록할 UTF-8 버퍼 (`NULL` 허용).
///   - errorBufferSize: `errorBuffer` 크기(바이트).
/// - Returns: 요청한 상태로 적용에 성공하면 `TRUE`, 실패해 내장 렌더러로 폴백하면 `FALSE`.
BOOL macscrn_apply_slang_shader(BOOL enabled,
								const char *relativePath,
								char *errorBuffer,
								size_t errorBufferSize);

/// 현재 Slang 쉐이더가 로드되어 렌더링에 사용 중인지 반환한다.
///
/// - Returns: Slang 쉐이더가 활성 상태이면 `TRUE`.
BOOL macscrn_is_slang_shader_active(void);

#ifdef __cplusplus
}
#endif
