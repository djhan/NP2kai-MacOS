/**
 * @file	macjoy.h
 * @brief	게임패드 백엔드(`macjoy.m`: GameController + IOKit HID)가 `joymng.c`에 제공하는 인터페이스
 */

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// 스틱 축 인덱스.
enum {
	MACJOY_AXIS_LEFTX	= 0,
	MACJOY_AXIS_LEFTY	= 1,
	MACJOY_AXIS_RIGHTX	= 2,
	MACJOY_AXIS_RIGHTY	= 3,
	MACJOY_AXES			= 4
};

/// 게임패드 연결 감지를 시작한다 (`GCController` 알림 등록 및 `IOHIDManager` 열기).
void macjoy_initialize(void);

/// 게임패드 연결 감지와 IOKit HID 매니저 자원을 정리한다.
void macjoy_deinitialize(void);

/// 활성 패드의 버튼·스틱 상태를 읽고 변화를 `joymng.c` 로 알린다.
void macjoy_poll(void);

/// 활성 게임패드가 연결되어 있는지 반환한다.
///
/// - Returns: 연결된 활성 패드가 있으면 `TRUE`, 없으면 `FALSE`.
BOOL macjoy_isconnected(void);

/// 활성 패드의 스틱 축 값을 반환한다.
///
/// - Parameters:
///   - axisIndex: `MACJOY_AXIS_LEFTX` ~ `MACJOY_AXIS_RIGHTY`.
/// - Returns: `-32768` ~ `32767` (위쪽/왼쪽이 음수). 미연결 시 `0`.
int macjoy_getaxis(int axisIndex);

/// 활성 게임패드의 장치 이름을 반환한다.
///
/// - Returns: UTF-8 장치 이름. 미연결 시 `NULL`.
const char *macjoy_name(void);

#ifdef __cplusplus
}
#endif
