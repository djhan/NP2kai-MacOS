/**
 * @file	mactask.m
 * @brief	Cocoa 이벤트 루프 (`sdl/taskmng.c`의 macOS 네이티브 대체)
 *
 * 에뮬레이션 루프에서 `taskmng_rol()`이 호출될 때마다 쌓인 `NSEvent` 를 모두 꺼내
 * 키보드 · 마우스는 PC-98 / Cocoa 메뉴로 전달하고, 기타 이벤트는 AppKit 에 위임한다.
 */

#include "compiler.h"
#import <Carbon/Carbon.h>
#import <GameController/GameController.h>
#include <IOKit/hidsystem/IOLLEvent.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <unistd.h>
#include "taskmng.h"
#include "kbtrans.h"
#include "mousemng.h"
#include "joymng.h"
#include "np2.h"
#include "scrnmng.h"
#include "macmenu.h"
#include "macmidi.h"
#include "macmodal.h"
#include "macscrn.h"
#include "mactask.h"
#include "sysmng.h"

BOOL task_avail = FALSE;

/// 콘텐츠 영역 안에서 눌린 마우스 버튼 기록 (bit0=좌, bit1=우, bit2=중간).
static UINT8	s_buttonsPressedInContent = 0;
/// `mactask_setmousecapture()` 로 커서를 숨겼는지 여부 (1:1 hide/unhide 가드).
static BOOL		s_isCursorHidden = FALSE;
/// 트랙패드 및 AppKit 경로의 1 미만 소수 이동 델타 누적치.
static double	s_motionRemainderX = 0.0;
static double	s_motionRemainderY = 0.0;
/// `GCMouse` Raw Input 백엔드 전용 큐 · 델타 동기화 락 및 누적 버퍼.
static dispatch_queue_t	s_rawMouseQueue = nil;
static os_unfair_lock	s_rawMouseLock = OS_UNFAIR_LOCK_INIT;
static double			s_rawPendingDeltaX = 0.0;
static double			s_rawPendingDeltaY = 0.0;
static double			s_appKitFallbackDeltaX = 0.0;
static double			s_appKitFallbackDeltaY = 0.0;
static uint64_t			s_lastRawEventNs = 0;
static _Atomic BOOL		s_rawCaptureActive = NO;
/// `CGWarpMouseCursorPosition()` 직후 합성 스파이크를 버릴 마감 시각(ns).
static uint64_t			s_ignoreMotionUntilNs = 0;
/// 연결된 `GCMouse` 인스턴스 및 연결/분리 알림 옵저버.
static NSMutableArray<GCMouse *>	*s_rawMice = nil;
static id							s_rawMouseConnectObserver = nil;
static id							s_rawMouseDisconnectObserver = nil;

UINT16 mactask_normalize_mousespeed(UINT16 speedPercent) {

	static const UINT16 s_supportedSpeeds[] = { 33, 50, 75, 100, 150, 200, 300 };

	for (size_t index = 0; index < NELEMENTS(s_supportedSpeeds); index++) {
		if (s_supportedSpeeds[index] == speedPercent) {
			return speedPercent;
		}
	}
	return 100;
}

/// 설정된 마우스 속도 백분율(`np2oscfg.MOUSESPD`)을 배율 실수로 변환한다.
///
/// - Returns: 지원 프리셋(`33, 50, 75, 100, 150, 200, 300`)에 포함된 값의 배율 실수. 그 외 값은 `1.0`.
static double mouseSpeedScale(void) {

	return (double)mactask_normalize_mousespeed(np2oscfg.MOUSESPD) / 100.0;
}

/// 현재 캡처·모달·Raw 설정 상태를 반영해 원자적 Raw 캡처 플래그를 갱신한다.
static void syncRawCaptureFlag(void) {

	BOOL active = (s_isCursorHidden && (!macmodal_isactive()) && (np2oscfg.MOUSERAW != 0)) ? YES : NO;

	atomic_store(&s_rawCaptureActive, active);
}

/// AppKit 소수 누적치, 틱 내 폴백 버퍼, `GCMouse` 대기 델타를 모두 비운다.
///
/// - Parameters:
///   - clearLastRawTime: `YES`이면 최근 Raw 이벤트 타임스탬프까지 초기화한다.
static void resetPendingMotion(BOOL clearLastRawTime) {

	s_motionRemainderX = 0.0;
	s_motionRemainderY = 0.0;
	s_appKitFallbackDeltaX = 0.0;
	s_appKitFallbackDeltaY = 0.0;
	os_unfair_lock_lock(&s_rawMouseLock);
	s_rawPendingDeltaX = 0.0;
	s_rawPendingDeltaY = 0.0;
	if (clearLastRawTime) {
		s_lastRawEventNs = 0;
	}
	os_unfair_lock_unlock(&s_rawMouseLock);
}

/// 단일 `GCMouse` 장치에 전용 큐와 Raw 이동 델타 콜백을 연결한다.
///
/// - Parameters:
///   - mouse: 등록할 `GCMouse` 인스턴스.
static void attachRawMouse(GCMouse *mouse) {

	if ((mouse == nil) || (mouse.mouseInput == nil) || (s_rawMice == nil)) {
		return;
	}
	if ([s_rawMice containsObject:mouse]) {
		return;
	}
	[s_rawMice addObject:mouse];
	if (s_rawMouseQueue != nil) {
		mouse.handlerQueue = s_rawMouseQueue;
	}
	mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *mouseInput, float deltaX, float deltaY) {
		(void)mouseInput;
		if (!atomic_load(&s_rawCaptureActive)) {
			return;
		}
		os_unfair_lock_lock(&s_rawMouseLock);
		if (atomic_load(&s_rawCaptureActive)) {
			s_rawPendingDeltaX += (double)deltaX;
			/* GCMouse 는 위쪽이 +deltaY, PC-98 버스 마우스는 아래쪽이 +Y 이므로 반전한다 */
			s_rawPendingDeltaY += (double)(-deltaY);
			s_lastRawEventNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
		}
		os_unfair_lock_unlock(&s_rawMouseLock);
	};
}

/// 분리된 `GCMouse` 장치의 Raw 콜백을 해제하고 목록에서 제거한다.
///
/// - Parameters:
///   - mouse: 해제할 `GCMouse` 인스턴스.
static void detachRawMouse(GCMouse *mouse) {

	if ((mouse == nil) || (s_rawMice == nil)) {
		return;
	}
	if (mouse.mouseInput != nil) {
		mouse.mouseInput.mouseMovedHandler = nil;
	}
	[s_rawMice removeObject:mouse];
}

/// `GCMouse` 전용 큐와 연결/분리 알림을 초기화하고 현재 연결된 마우스들을 등록한다.
static void initializeRawMouse(void) {

	NSNotificationCenter	*notificationCenter;
	dispatch_queue_attr_t	queueAttributes;

	if (s_rawMice != nil) {
		return;
	}
	queueAttributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
															 QOS_CLASS_USER_INTERACTIVE,
															 0);
	s_rawMouseQueue = dispatch_queue_create("com.np2kai.rawmouse", queueAttributes);
	s_rawMice = [NSMutableArray array];
	for (GCMouse *mouse in [GCMouse mice]) {
		attachRawMouse(mouse);
	}
	notificationCenter = [NSNotificationCenter defaultCenter];
	s_rawMouseConnectObserver =
		[notificationCenter addObserverForName:GCMouseDidConnectNotification
										object:nil
										 queue:[NSOperationQueue mainQueue]
									usingBlock:^(NSNotification *notification) {
										GCMouse *mouse = (GCMouse *)notification.object;
										if ([mouse isKindOfClass:[GCMouse class]]) {
											attachRawMouse(mouse);
										}
									}];
	s_rawMouseDisconnectObserver =
		[notificationCenter addObserverForName:GCMouseDidDisconnectNotification
										object:nil
										 queue:[NSOperationQueue mainQueue]
									usingBlock:^(NSNotification *notification) {
										GCMouse *mouse = (GCMouse *)notification.object;
										if ([mouse isKindOfClass:[GCMouse class]]) {
											detachRawMouse(mouse);
										}
									}];
}

/// 등록된 `GCMouse` 콜백 · 전용 큐 · 연결/분리 알림 옵저버를 정리한다.
static void shutdownRawMouse(void) {

	NSNotificationCenter	*notificationCenter = [NSNotificationCenter defaultCenter];

	atomic_store(&s_rawCaptureActive, NO);
	if (s_rawMouseConnectObserver != nil) {
		[notificationCenter removeObserver:s_rawMouseConnectObserver];
		s_rawMouseConnectObserver = nil;
	}
	if (s_rawMouseDisconnectObserver != nil) {
		[notificationCenter removeObserver:s_rawMouseDisconnectObserver];
		s_rawMouseDisconnectObserver = nil;
	}
	if (s_rawMice != nil) {
		for (GCMouse *mouse in s_rawMice) {
			if (mouse.mouseInput != nil) {
				mouse.mouseInput.mouseMovedHandler = nil;
			}
		}
		[s_rawMice removeAllObjects];
		s_rawMice = nil;
	}
	if (s_rawMouseQueue != nil) {
		/* 실행 중인 GCMouse 콜백이 모두 끝나도록 동기화한 뒤 큐를 해제한다 */
		dispatch_sync(s_rawMouseQueue, ^{});
		s_rawMouseQueue = nil;
	}
	resetPendingMotion(YES);
}

/// 누적된 `GCMouse` Raw 델타를 우선 적용하고, 비활성 장치 입력 시에만 틱 내 AppKit 폴백 델타를 전달한다.
static void drainRawMouseDelta(void) {

	double		rawDeltaX;
	double		rawDeltaY;
	double		fallbackX;
	double		fallbackY;
	double		scaleX = 0.5;
	double		scaleY = 0.5;
	double		speedScale;
	uint64_t	lastRawNs;
	uint64_t	nowNs;
	BOOL		rawRecentlyActive;
	int			moveX;
	int			moveY;

	syncRawCaptureFlag();
	if (!atomic_load(&s_rawCaptureActive)) {
		s_appKitFallbackDeltaX = 0.0;
		s_appKitFallbackDeltaY = 0.0;
		os_unfair_lock_lock(&s_rawMouseLock);
		s_rawPendingDeltaX = 0.0;
		s_rawPendingDeltaY = 0.0;
		os_unfair_lock_unlock(&s_rawMouseLock);
		return;
	}
	os_unfair_lock_lock(&s_rawMouseLock);
	rawDeltaX = s_rawPendingDeltaX;
	rawDeltaY = s_rawPendingDeltaY;
	lastRawNs = s_lastRawEventNs;
	s_rawPendingDeltaX = 0.0;
	s_rawPendingDeltaY = 0.0;
	os_unfair_lock_unlock(&s_rawMouseLock);

	fallbackX = s_appKitFallbackDeltaX;
	fallbackY = s_appKitFallbackDeltaY;
	s_appKitFallbackDeltaX = 0.0;
	s_appKitFallbackDeltaY = 0.0;

	nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	if (nowNs < s_ignoreMotionUntilNs) {
		return;
	}
	speedScale = mouseSpeedScale();
	if ((rawDeltaX != 0.0) || (rawDeltaY != 0.0)) {
		/* 이번 틱에 Raw 델타가 도착했으면 AppKit 폴백 버퍼는 이중 카운트 방지를 위해 폐기한다 */
		s_motionRemainderX += rawDeltaX * speedScale;
		s_motionRemainderY += rawDeltaY * speedScale;
	} else if ((fallbackX != 0.0) || (fallbackY != 0.0)) {
		rawRecentlyActive = ((lastRawNs != 0) &&
							 ((nowNs < lastRawNs) || ((nowNs - lastRawNs) < 150000000ULL))) ? YES : NO;
		if (rawRecentlyActive) {
			return;
		}
		macscrn_mouse_scale(&scaleX, &scaleY);
		s_motionRemainderX += fallbackX * scaleX * speedScale;
		s_motionRemainderY += fallbackY * scaleY * speedScale;
	} else {
		return;
	}
	moveX = (int)s_motionRemainderX;
	moveY = (int)s_motionRemainderY;
	s_motionRemainderX -= moveX;
	s_motionRemainderY -= moveY;
	if ((moveX != 0) || (moveY != 0)) {
		mousemng_motion(moveX, moveY);
	}
}

void taskmng_initialize(void) {

	task_avail = TRUE;
	initializeRawMouse();
}

void taskmng_exit(void) {

	task_avail = FALSE;
	mactask_setmousecapture(FALSE);
	shutdownRawMouse();
}

/// 커서를 메인 창 콘텐츠 영역의 가운데로 이동시키고 직전 누적 델타 폐기 및 25ms 스파이크 가드를 건다.
///
/// - Note: `CGAssociateMouseAndMouseCursorPosition(false)` 이후 호출해 워프로 인한 억제/합성 이동을 회피한다.
static void warpCursorToContentCenter(void) {

	double	centerX;
	double	centerY;
	int32_t	discardedX = 0;
	int32_t	discardedY = 0;

	if (macscrn_content_center(&centerX, &centerY)) {
		CGWarpMouseCursorPosition(CGPointMake(centerX, centerY));
		CGGetLastMouseDelta(&discardedX, &discardedY);
		s_ignoreMotionUntilNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 25000000ULL;
	}
}

void mactask_setmousecapture(BOOL capture) {

	BOOL	shouldHide;

	shouldHide = capture ? TRUE : FALSE;
	if (shouldHide == s_isCursorHidden) {
		return;
	}
	atomic_store(&s_rawCaptureActive, NO);
	s_isCursorHidden = shouldHide;
	s_buttonsPressedInContent = 0;
	resetPendingMotion(YES);
	CGAssociateMouseAndMouseCursorPosition(shouldHide ? false : true);
	if (shouldHide) {
		warpCursorToContentCenter();
		[NSCursor hide];
		syncRawCaptureFlag();
	} else {
		[NSCursor unhide];
	}
}

void mactask_recentercursor(void) {

	if (!s_isCursorHidden) {
		return;
	}
	atomic_store(&s_rawCaptureActive, NO);
	CGAssociateMouseAndMouseCursorPosition(false);
	warpCursorToContentCenter();
	resetPendingMotion(NO);
	syncRawCaptureFlag();
}

void mactask_refreshmousemode(void) {

	atomic_store(&s_rawCaptureActive, NO);
	resetPendingMotion(YES);
	syncRawCaptureFlag();
}

void mactask_resetmousebuttons(void) {

	s_buttonsPressedInContent = 0;
}

void mactask_markcontentleftdown(void) {

	s_buttonsPressedInContent |= 0x01;
}

/// 메인 창 `NSWindow` 를 반환한다.
///
/// - Returns: 메인 `NSWindow`.
static NSWindow *mainWindow(void) {

	return (__bridge NSWindow *)scrnmng_getnativewindow();
}

/// `NSEventTypeKeyDown` 을 처리한다. `Cmd` 조합은 메뉴로 보내고 `F11`/`F12` 및 일반 키를 분기한다.
///
/// - Parameters:
///   - event: 처리할 키 누름 이벤트.
static void handleKeyDown(NSEvent *event) {

	UINT	keyCode;

	if (event.modifierFlags & NSEventModifierFlagCommand) {
		[NSApp sendEvent:event];
		return;
	}
	if (macmodal_isactive()) {
		[NSApp sendEvent:event];
		return;
	}
	keyCode = (UINT)event.keyCode;
	if (keyCode == kVK_F11) {
		if (!event.isARepeat) {
			mousemng_setcapture(FALSE);
			macmenu_open_context_menu(nil);
		}
	} else if ((keyCode == kVK_F12) && (np2oscfg.F12KEY == 0)) {
		if (!event.isARepeat) {
			mousemng_toggle(MOUSEPROC_SYSTEM);
		}
	} else {
		NSEventModifierFlags modifierFlags = event.modifierFlags;
		BOOL isLeftShiftDown = (modifierFlags & NX_DEVICELSHIFTKEYMASK) ? TRUE : FALSE;
		BOOL isRightShiftDown = (modifierFlags & NX_DEVICERSHIFTKEYMASK) ? TRUE : FALSE;
		if ((!isLeftShiftDown) && (!isRightShiftDown) && (modifierFlags & NSEventModifierFlagShift)) {
			isLeftShiftDown = TRUE;
		}
		sdlkbd_sync_shift(isLeftShiftDown, isRightShiftDown);
		sdlkbd_keydown(keyCode);
	}
}

/// `NSEventTypeKeyUp` 을 처리한다. `Cmd` 여부와 무관하게 항상 PC-98 로 전달해 키 고착을 막는다.
///
/// - Parameters:
///   - event: 처리할 키 뗌 이벤트.
static void handleKeyUp(NSEvent *event) {

	UINT	keyCode;

	keyCode = (UINT)event.keyCode;
	if ((keyCode == kVK_F12) && (np2oscfg.F12KEY == 0)) {
		return;
	}
	sdlkbd_keyup(keyCode);
}

/// 수식 키(Shift / Control / Option / CapsLock)의 `NSEventTypeFlagsChanged` 를 PC-98 키 이벤트로 변환한다.
///
/// - Parameters:
///   - event: 처리할 수식 키 변화 이벤트.
static void handleFlagsChanged(NSEvent *event) {

	NSEventModifierFlags	flags;
	NSUInteger				deviceMask;
	BOOL					isDown;

	if (macmodal_isactive()) {
		return;
	}
	flags = event.modifierFlags;
	switch (event.keyCode) {
		case kVK_Shift:			deviceMask = NX_DEVICELSHIFTKEYMASK;	break;
		case kVK_RightShift:	deviceMask = NX_DEVICERSHIFTKEYMASK;	break;
		case kVK_Control:		deviceMask = NX_DEVICELCTLKEYMASK;		break;
		case kVK_RightControl:	deviceMask = NX_DEVICERCTLKEYMASK;		break;
		case kVK_Option:		deviceMask = NX_DEVICELALTKEYMASK;		break;
		case kVK_RightOption:	deviceMask = NX_DEVICERALTKEYMASK;		break;
		case kVK_CapsLock:		deviceMask = 0;							break;
		default:
			return;
	}
	if (deviceMask != 0) {
		isDown = (flags & deviceMask) ? TRUE : FALSE;
	} else {
		isDown = (flags & NSEventModifierFlagCapsLock) ? TRUE : FALSE;
	}
	if (isDown) {
		sdlkbd_keydown((UINT)event.keyCode);
	} else {
		sdlkbd_keyup((UINT)event.keyCode);
	}
}

/// 마우스 이벤트의 버튼 추적 비트를 반환한다.
///
/// - Parameters:
///   - event: 마우스 이벤트.
/// - Returns: bit0=좌, bit1=우, bit2=가운데, 처리 대상 외 버튼이면 `0`.
static UINT8 buttonBit(NSEvent *event) {

	switch (event.type) {
		case NSEventTypeLeftMouseDown:
		case NSEventTypeLeftMouseUp:
			return 0x01;
		case NSEventTypeRightMouseDown:
		case NSEventTypeRightMouseUp:
			return 0x02;
		default:
			return (event.buttonNumber == 2) ? 0x04 : 0;
	}
}

/// 콘텐츠 영역 내 마우스 누름을 처리한다.
///
/// - Parameters:
///   - event: 마우스 버튼 누름 이벤트.
/// - Returns: 직접 처리했으면 `YES`, AppKit 으로 넘겨야 하면 `NO`.
static BOOL handleMouseDown(NSEvent *event) {

	NSWindow	*window;
	UINT8		bit;

	window = mainWindow();
	bit = buttonBit(event);
	if ((bit == 0) || (macmodal_isactive()) || (window == nil) || (event.window != window) ||
		(!NSApp.isActive) || (!window.isKeyWindow) || (!macscrn_is_in_content(event.locationInWindow))) {
		return NO;
	}
	if ((!mousemng_iscaptured()) && (bit == 0x01)) {
		return NO;
	}
	s_buttonsPressedInContent |= bit;
	if (mousemng_iscaptured()) {
		if (bit == 0x01) {
			mousemng_button(uPD8255A_LEFTBIT, TRUE);
		} else if (bit == 0x02) {
			mousemng_button(uPD8255A_RIGHTBIT, TRUE);
		}
		return YES;
	}
	return YES;
}

/// 콘텐츠 영역 내 마우스 뗌을 처리한다 (캡처 진입 · Cocoa 우클릭 메뉴 · 가운데 버튼 토글).
///
/// - Parameters:
///   - event: 마우스 버튼 뗌 이벤트.
/// - Returns: 직접 처리했으면 `YES`, AppKit 으로 넘겨야 하면 `NO`.
static BOOL handleMouseUp(NSEvent *event) {

	UINT8	bit;

	bit = buttonBit(event);
	if ((bit == 0) || (!(s_buttonsPressedInContent & bit))) {
		return NO;
	}
	s_buttonsPressedInContent &= ~bit;
	if (mousemng_iscaptured()) {
		if (bit == 0x01) {
			mousemng_button(uPD8255A_LEFTBIT, FALSE);
		} else if (bit == 0x02) {
			mousemng_button(uPD8255A_RIGHTBIT, FALSE);
		} else {
			mousemng_toggle(MOUSEPROC_SYSTEM);
		}
		return YES;
	}
	if (bit == 0x01) {
		if ((!macmodal_isactive()) && (macscrn_is_in_content(event.locationInWindow))) {
			mousemng_setcapture(TRUE);
		}
	} else if (bit == 0x02) {
		if (!macmodal_isactive()) {
			macmenu_open_context_menu(event);
		}
	} else if (!macmodal_isactive()) {
		mousemng_toggle(MOUSEPROC_SYSTEM);
	}
	return YES;
}

/// 마우스 이동을 처리한다 (해상도 기준 정규화 · 속도 배율 · 트랙패드 소수 델타 누적 및 `GCMouse` 중복 방지).
///
/// - Parameters:
///   - event: 마우스 이동/드래그 이벤트.
/// - Returns: 캡처 상태에서 PC-98 로 전달했거나 중복/가드/폴백 버퍼로 소비했으면 `YES`, 아니면 `NO`.
static BOOL handleMouseMoved(NSEvent *event) {

	double	scaleX = 0.5;
	double	scaleY = 0.5;
	double	speedScale;
	int		moveX;
	int		moveY;

	if ((!mousemng_iscaptured()) || (macmodal_isactive())) {
		return NO;
	}
	if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < s_ignoreMotionUntilNs) {
		return YES;
	}
	if (np2oscfg.MOUSERAW != 0) {
		/* Raw 델타와의 이중 카운트를 막기 위해 틱 끝 drainRawMouseDelta() 에서 판정하도록 임시 누적한다 */
		s_appKitFallbackDeltaX += event.deltaX;
		s_appKitFallbackDeltaY += event.deltaY;
		return YES;
	}
	macscrn_mouse_scale(&scaleX, &scaleY);
	speedScale = mouseSpeedScale();
	s_motionRemainderX += event.deltaX * scaleX * speedScale;
	s_motionRemainderY += event.deltaY * scaleY * speedScale;
	moveX = (int)s_motionRemainderX;
	moveY = (int)s_motionRemainderY;
	s_motionRemainderX -= moveX;
	s_motionRemainderY -= moveY;
	if ((moveX != 0) || (moveY != 0)) {
		mousemng_motion(moveX, moveY);
	}
	return YES;
}

/// 단일 `NSEvent` 를 검사해 에뮬레이터 입력 또는 AppKit 으로 분배한다.
///
/// - Parameters:
///   - event: 디스패치할 `NSEvent`.
static void dispatchEvent(NSEvent *event) {

	BOOL	handled = NO;

	if (((event.type == NSEventTypeKeyDown) || (event.type == NSEventTypeKeyUp) ||
		 (event.type == NSEventTypeFlagsChanged)) && (event.window != mainWindow())) {
		[NSApp sendEvent:event];
		return;
	}
	switch (event.type) {
		case NSEventTypeKeyDown:
			handleKeyDown(event);
			return;

		case NSEventTypeKeyUp:
			handleKeyUp(event);
			return;

		case NSEventTypeFlagsChanged:
			handleFlagsChanged(event);
			break;

		case NSEventTypeLeftMouseDown:
		case NSEventTypeRightMouseDown:
		case NSEventTypeOtherMouseDown:
			handled = handleMouseDown(event);
			break;

		case NSEventTypeLeftMouseUp:
		case NSEventTypeRightMouseUp:
		case NSEventTypeOtherMouseUp:
			handled = handleMouseUp(event);
			break;

		case NSEventTypeMouseMoved:
		case NSEventTypeLeftMouseDragged:
		case NSEventTypeRightMouseDragged:
		case NSEventTypeOtherMouseDragged:
			handled = handleMouseMoved(event);
			break;

		default:
			break;
	}
	if (!handled) {
		[NSApp sendEvent:event];
	}
}

void taskmng_rol(void) {

	MACMENUID	menuIdentifier;
	NSEvent		*event;

	if (!task_avail) {
		return;
	}
	if (macmidi_consume_disconnect()) {
		macmidi_apply_pending();
		sysmng_update(SYS_UPDATEOSCFG);
	}
	while ((task_avail) && (macmenu_dequeue(&menuIdentifier))) {
		macmenu_exec(menuIdentifier);
	}
	if (!task_avail) {
		return;
	}
	joymng_poll();
	@autoreleasepool {
		while ((event = [NSApp nextEventMatchingMask:NSEventMaskAny
										   untilDate:[NSDate distantPast]
											  inMode:NSDefaultRunLoopMode
											 dequeue:YES]) != nil) {
			dispatchEvent(event);
		}
	}
	drainRawMouseDelta();
}

BOOL taskmng_sleep(UINT32 tick) {

	UINT32	base;

	base = GETTICK();
	while ((task_avail) && ((GETTICK() - base) < tick)) {
		taskmng_rol();
		usleep(1000);
	}
	return task_avail;
}
