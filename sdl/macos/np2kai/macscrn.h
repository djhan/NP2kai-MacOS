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

#ifdef __cplusplus
}
#endif
