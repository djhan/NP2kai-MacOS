/**
 * @file	mactask.m
 * @brief	Cocoa 이벤트 루프 (`sdl/taskmng.c`의 macOS 네이티브 대체)
 *
 * 에뮬레이션 루프에서 `taskmng_rol()`이 호출될 때마다 쌓인 `NSEvent` 를 모두 꺼내
 * 키보드 · 마우스는 PC-98 / Cocoa 메뉴로 전달하고, 기타 이벤트는 AppKit 에 위임한다.
 */

#include "compiler.h"
#import <Carbon/Carbon.h>
#include <IOKit/hidsystem/IOLLEvent.h>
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
/// 트랙패드의 1 미만 소수 이동 델타 누적치.
static double	s_motionRemainderX = 0.0;
static double	s_motionRemainderY = 0.0;

void taskmng_initialize(void) {

	task_avail = TRUE;
}

void taskmng_exit(void) {

	task_avail = FALSE;
}

/// 커서를 메인 창 콘텐츠 영역의 가운데로 이동시킨다.
static void warpCursorToContentCenter(void) {

	double	centerX;
	double	centerY;

	if (macscrn_content_center(&centerX, &centerY)) {
		CGWarpMouseCursorPosition(CGPointMake(centerX, centerY));
	}
}

void mactask_setmousecapture(BOOL capture) {

	BOOL	shouldHide;

	shouldHide = capture ? TRUE : FALSE;
	if (shouldHide == s_isCursorHidden) {
		return;
	}
	s_isCursorHidden = shouldHide;
	s_buttonsPressedInContent = 0;
	s_motionRemainderX = 0.0;
	s_motionRemainderY = 0.0;
	if (shouldHide) {
		warpCursorToContentCenter();
	}
	CGAssociateMouseAndMouseCursorPosition(shouldHide ? false : true);
	if (shouldHide) {
		[NSCursor hide];
	} else {
		[NSCursor unhide];
	}
}

void mactask_recentercursor(void) {

	if (!s_isCursorHidden) {
		return;
	}
	warpCursorToContentCenter();
	CGAssociateMouseAndMouseCursorPosition(false);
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

/// 마우스 이동을 처리한다 (트랙패드 소수 델타 누적).
///
/// - Parameters:
///   - event: 마우스 이동/드래그 이벤트.
/// - Returns: 캡처 상태에서 PC-98 로 전달했으면 `YES`, 아니면 `NO`.
static BOOL handleMouseMoved(NSEvent *event) {

	int	moveX;
	int	moveY;

	if ((!mousemng_iscaptured()) || (macmodal_isactive())) {
		return NO;
	}
	s_motionRemainderX += event.deltaX;
	s_motionRemainderY += event.deltaY;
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
