/**
 * @file	macmenu.h
 * @brief	macOS 네이티브 상단 메뉴 바, 컨텍스트 팝업 메뉴 및 지연 커맨드 큐 인터페이스
 */

#pragma once

typedef unsigned short MACMENUID;

/// macOS 네이티브 메뉴 공통 제어 상수.
enum {
	MACMENU_NONE = 0
};

#ifdef __cplusplus
extern "C" {
#endif

/// macOS 상단 앱 메뉴 바(`NSMenu`)를 생성하고 `[NSApp mainMenu]`에 등록한다.
void macmenu_create(void);

/// macOS 앱 메뉴 바 컨트롤러 및 대기 중인 커맨드 큐를 정리한다.
void macmenu_destroy(void);

/// 메뉴에서 선택된 커맨드 ID를 큐에서 하나 꺼낸다.
///
/// - Parameters:
///   - outMenuIdentifier: 꺼낸 `MACMENUID` 값을 저장할 포인터.
/// - Returns: 대기 중인 커맨드가 있어 꺼냈으면 `TRUE`, 큐가 비어 있으면 `FALSE`.
BOOL macmenu_dequeue(MACMENUID *outMenuIdentifier);

/// 꺼낸 메뉴 명령을 안전 지점(에뮬레이션 루프)에서 실행한다.
///
/// - Parameters:
///   - menuIdentifier: 실행할 `MACMENUID` (`MID_*` 또는 `MID_MAC_*`).
void macmenu_exec(MACMENUID menuIdentifier);

#ifdef __cplusplus
}
#endif

#if defined(__OBJC__)

/// `F11` 키 또는 비캡처 우클릭 시 Cocoa 컨텍스트 팝업 `NSMenu`를 표시한다.
///
/// - Parameters:
///   - event: 우클릭 `NSEvent`. `F11` 등 키보드 호출 시에는 `nil`.
void macmenu_open_context_menu(NSEvent *event);

#endif
