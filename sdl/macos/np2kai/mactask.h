/**
 * @file	mactask.h
 * @brief	Cocoa 이벤트 루프 모듈(`mactask.m`)이 화면/마우스 관리자에게 제공하는 보조 인터페이스
 */

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// 마우스 캡처(커서 숨김 + 위치 고정)를 켜거나 끈다. `mousemng_setcapture()`에서 호출한다.
///
/// - Parameters:
///   - capture: `TRUE`이면 커서를 숨기고 위치를 고정하며 이동량을 delta 로만 전달한다.
/// - Note: 동일 상태로 중복 호출해도 `NSCursor` 숨김 카운터가 틀어지지 않도록 1:1 상태로만 전환한다.
void mactask_setmousecapture(BOOL capture);

/// 콘텐츠 영역에서 눌린 마우스 버튼 추적 비트를 초기화한다. 창이 포커스를 잃을 때 호출한다.
void mactask_resetmousebuttons(void);

/// AppKit 이 타이틀 바 · 리사이즈 테두리가 아닌 순수 콘텐츠 좌클릭으로 전달했음을 기록한다.
void mactask_markcontentleftdown(void);

/// 마우스 캡처 중이면 커서를 메인 창 콘텐츠 영역 중앙으로 다시 고정한다.
void mactask_recentercursor(void);

/// Raw Input 모드 또는 마우스 속도 변경 시 누적 이동 잔여치와 Raw 캡처 플래그를 동기화한다.
void mactask_refreshmousemode(void);

/// 마우스 속도 백분율 값을 지원 프리셋 목록으로 정규화해 반환한다.
///
/// - Parameters:
///   - speedPercent: 검사할 마우스 속도 백분율(`np2oscfg.MOUSESPD`).
/// - Returns: 지원 프리셋(`33, 50, 75, 100, 150, 200, 300`) 중 일치하는 값, 없으면 `100`.
UINT16 mactask_normalize_mousespeed(UINT16 speedPercent);

#ifdef __cplusplus
}
#endif
