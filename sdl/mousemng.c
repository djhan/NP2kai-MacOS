#include	"compiler.h"
#include	"mousemng.h"

#if defined(NP2_MACOS_NATIVE)

#include	"joymng.h"
#include	"mactask.h"

MOUSEMNG	mousemng;
static BOOL		s_capture = FALSE;
static SINT16	s_mouseX = 0;
static SINT16	s_mouseY = 0;
static UINT8	s_mouseBtn = uPD8255A_LEFTBIT | uPD8255A_RIGHTBIT;
/// 에뮬레이터 코어에 1회 이상 전달된 눌림 버튼 비트 마스크.
static UINT8	s_buttonSampled = 0;
/// 1프레임 내 빠른 `Down -> Up` 유실을 막기 위해 코어 샘플링까지 해제를 보류한 버튼 비트 마스크.
static UINT8	s_pendingRelease = 0;

/// 현재 누적된 마우스 이동량과 버튼 상태를 읽고, 게임패드 마우스 입력을 합산한다.
///
/// - Parameters:
///   - x: X 이동량을 받을 포인터.
///   - y: Y 이동량을 받을 포인터.
///   - clear: 0이 아니면 읽은 뒤 누적 이동량을 초기화하고 보류된 버튼 해제를 반영한다.
/// - Returns: 마우스 및 게임패드 버튼 비트 (0이면 눌림).
UINT8 mousemng_getstat(SINT16 *x, SINT16 *y, int clear) {

	SINT16	padX = 0;
	SINT16	padY = 0;
	UINT8	padBtn;
	UINT8	currentButtons;

	padBtn = joymng_getmouse(&padX, &padY);
	s_mouseX += padX;
	s_mouseY += padY;
	*x = s_mouseX;
	*y = s_mouseY;
	currentButtons = s_mouseBtn & padBtn;
	if (clear) {
		UINT8 pressedMask = (UINT8)((~s_mouseBtn) & (uPD8255A_LEFTBIT | uPD8255A_RIGHTBIT));

		s_mouseX = 0;
		s_mouseY = 0;
		s_buttonSampled |= pressedMask;
		if (s_pendingRelease != 0) {
			s_mouseBtn |= s_pendingRelease;
			s_buttonSampled &= (UINT8)~s_pendingRelease;
			s_pendingRelease = 0;
		}
	}
	mousemng.x = *x;
	mousemng.y = *y;
	mousemng.btn = currentButtons;
	return currentButtons;
}

/// 마우스 관리자 상태를 초기화한다.
void mousemng_initialize(void) {

	ZeroMemory(&mousemng, sizeof(mousemng));
	s_capture = FALSE;
	s_mouseX = 0;
	s_mouseY = 0;
	s_mouseBtn = uPD8255A_LEFTBIT | uPD8255A_RIGHTBIT;
	s_buttonSampled = 0;
	s_pendingRelease = 0;
	mousemng.btn = s_mouseBtn;
	mousemng.flag = (1 << MOUSEPROC_SYSTEM);
}

/// 외부 상대 이동량을 누적한다.
///
/// - Parameters:
///   - pmx: X 이동량.
///   - pmy: Y 이동량.
void mousemng_sync(int pmx, int pmy) {

	mousemng_motion(pmx, pmy);
}

/// 현재 마우스가 캡처 상태인지 반환한다.
///
/// - Returns: 캡처 중이면 `TRUE`, 아니면 `FALSE`.
BOOL mousemng_iscaptured(void) {

	return s_capture;
}

/// 마우스 캡처 상태를 설정하고 커서 숨김/고정을 동기화한다.
///
/// - Parameters:
///   - capture: `TRUE`이면 캡처를 켜고, `FALSE`이면 해제한다.
void mousemng_setcapture(BOOL capture) {

	s_capture = capture ? TRUE : FALSE;
	s_mouseX = 0;
	s_mouseY = 0;
	s_mouseBtn = uPD8255A_LEFTBIT | uPD8255A_RIGHTBIT;
	s_buttonSampled = 0;
	s_pendingRelease = 0;
	mousemng.x = 0;
	mousemng.y = 0;
	mousemng.btn = s_mouseBtn;
	if (s_capture) {
		mousemng.flag = 0;
	} else {
		mousemng.flag |= (1 << MOUSEPROC_SYSTEM);
	}
	mactask_setmousecapture(s_capture);
}

/// 지정한 처리 비트의 마우스 캡처를 활성화한다.
///
/// - Parameters:
///   - proc: `MOUSEPROC_*` 비트 인덱스.
void mousemng_enable(UINT proc) {

	UINT	bit = 1 << proc;

	if (mousemng.flag & bit) {
		mousemng.flag &= ~bit;
		if (!mousemng.flag) {
			mousemng_setcapture(TRUE);
		}
	}
}

/// 지정한 처리 비트의 마우스 캡처를 비활성화한다.
///
/// - Parameters:
///   - proc: `MOUSEPROC_*` 비트 인덱스.
void mousemng_disable(UINT proc) {

	if (!mousemng.flag) {
		mousemng_setcapture(FALSE);
	}
	mousemng.flag |= (1 << proc);
}

/// 마우스 캡처 상태를 반전한다.
///
/// - Parameters:
///   - proc: `MOUSEPROC_*` 비트 인덱스.
void mousemng_toggle(UINT proc) {

	(void)proc;
	mousemng_setcapture(!s_capture);
}

/// 캡처 중 마우스 상대 이동량을 16비트 포화 연산으로 누적한다.
///
/// - Parameters:
///   - dx: 가로 이동량.
///   - dy: 세로 이동량.
void mousemng_motion(int dx, int dy) {

	SINT32	nextX;
	SINT32	nextY;

	if (!s_capture) {
		return;
	}
	nextX = (SINT32)s_mouseX + (SINT32)dx;
	nextY = (SINT32)s_mouseY + (SINT32)dy;
	if (nextX > 32767) {
		nextX = 32767;
	} else if (nextX < -32768) {
		nextX = -32768;
	}
	if (nextY > 32767) {
		nextY = 32767;
	} else if (nextY < -32768) {
		nextY = -32768;
	}
	s_mouseX = (SINT16)nextX;
	s_mouseY = (SINT16)nextY;
}

/// 캡처 중 마우스 버튼 상태를 갱신한다 (코어 미샘플링 상태의 빠른 클릭은 해제를 1프레임 보류).
///
/// - Parameters:
///   - bit: `uPD8255A_LEFTBIT` 또는 `uPD8255A_RIGHTBIT`.
///   - down: 눌렸으면 `TRUE`, 떼었으면 `FALSE`.
void mousemng_button(UINT8 bit, BOOL down) {

	if (!s_capture) {
		return;
	}
	if (down) {
		s_mouseBtn &= (UINT8)~bit;
		s_pendingRelease &= (UINT8)~bit;
		s_buttonSampled &= (UINT8)~bit;
	} else if (((s_mouseBtn & bit) == 0) && ((s_buttonSampled & bit) == 0)) {
		s_pendingRelease |= bit;
	} else {
		s_mouseBtn |= bit;
		s_pendingRelease &= (UINT8)~bit;
		s_buttonSampled &= (UINT8)~bit;
	}
}

#else	/* !NP2_MACOS_NATIVE */

MOUSEMNG	mousemng;
#if defined(EMSCRIPTEN) && !defined(__LIBRETRO__)
int captured=0;
#endif

UINT8 mousemng_getstat(SINT16 *x, SINT16 *y, int clear) {
	*x = mousemng.x;
	*y = mousemng.y;
	if (clear) {
		mousemng.x = 0;
		mousemng.y = 0;
	}
	return(mousemng.btn);
}

static void mousecapture(BOOL capture) {
#if !defined(DEBUG)
#if defined(EMSCRIPTEN) && !defined(__LIBRETRO__)
	captured = capture;
	if(captured)
	{
#if USE_SDL >= 2
		SDL_CaptureMouse(TRUE);
#else
		SDL_WM_GrabInput(SDL_GRAB_ON);
#endif
		mousemng_hidecursor();
	}	
	else
	{
		mousemng_showcursor();
#if USE_SDL >= 2
		SDL_CaptureMouse(FALSE);
#else
		SDL_WM_GrabInput(SDL_GRAB_OFF);
#endif
	}
#endif
#endif
}

#if defined(EMSCRIPTEN) && !defined(__LIBRETRO__)
int ismouse_captured(void){
	return captured;
}
#endif

void mousemng_initialize(void) {

	ZeroMemory(&mousemng, sizeof(mousemng));
	mousemng.btn = uPD8255A_LEFTBIT | uPD8255A_RIGHTBIT;
	mousemng.flag = (1 << MOUSEPROC_SYSTEM);
#if !defined(__LIBRETRO__)
	mousemng.showcount = 1;
#endif	/* __LIBRETRO__ */
}

void mousemng_sync(int pmx,int pmy) {

		mousemng.x += pmx;
		mousemng.y += pmy;
}

#if defined(__LIBRETRO__)
BOOL mousemng_buttonevent(UINT event) {
	switch(event) {
		case MOUSEMNG_LEFTDOWN:
			mousemng.btn &= ~(uPD8255A_LEFTBIT);
			break;

		case MOUSEMNG_LEFTUP:
			mousemng.btn |= uPD8255A_LEFTBIT;
			break;

		case MOUSEMNG_RIGHTDOWN:
			mousemng.btn &= ~(uPD8255A_RIGHTBIT);
			break;

		case MOUSEMNG_RIGHTUP:
			mousemng.btn |= uPD8255A_RIGHTBIT;
			break;
	}
	return(TRUE);
}
#else	/* __LIBRETRO__ */
void mousemng_buttonevent(SDL_MouseButtonEvent *button) {
	UINT8 bit;
#if defined(EMSCRIPTEN) && !defined(__LIBRETRO__)
/*	if(!captured)
	{
		if (button->button == SDL_BUTTON_LEFT && button->type == SDL_MOUSEBUTTONUP)
			mousemng_enable(MOUSEPROC_SYSTEM);
	}*/
	if(captured) {
#endif
	switch (button->button) {
	case SDL_BUTTON_LEFT:
		bit = uPD8255A_LEFTBIT;
		break;
	case SDL_BUTTON_RIGHT:
		bit = uPD8255A_RIGHTBIT;
		break;
	default:
		return;
	}
#if USE_SDL >= 3
	if (button->type == SDL_EVENT_MOUSE_BUTTON_DOWN)
#else
	if (button->type == SDL_MOUSEBUTTONDOWN)
#endif
		mousemng.btn &= ~bit;
	else
		mousemng.btn |= bit;
#if defined(EMSCRIPTEN) && !defined(__LIBRETRO__)
	}
#endif
}
#endif	/* __LIBRETRO__ */

void mousemng_enable(UINT proc) {

	UINT	bit;

	bit = 1 << proc;
	if (mousemng.flag & bit) {
		mousemng.flag &= ~bit;
		if (!mousemng.flag) {
			mousecapture(TRUE);
		}
	}
}

void mousemng_disable(UINT proc) {

	if (!mousemng.flag) {
		mousecapture(FALSE);
	}
	mousemng.flag |= (1 << proc);
}

void mousemng_toggle(UINT proc) {

	if (!mousemng.flag) {
		mousecapture(FALSE);
	}
	mousemng.flag ^= (1 << proc);
	if (!mousemng.flag) {
		mousecapture(TRUE);
	}
}

#if !defined(__LIBRETRO__)
void mousemng_hidecursor(SDL_Window *window) {
#if !defined(DEBUG)
#if defined(EMSCRIPTEN) && !defined(__LIBRETRO__)
	if(captured) {
#if USE_SDL >= 3
		SDL_HideCursor();
#else
		SDL_ShowCursor(SDL_DISABLE);
#endif
#if USE_SDL >= 3
		SDL_SetWindowRelativeMouseMode(window, true);
#elif USE_SDL == 2
		SDL_SetRelativeMouseMode(SDL_TRUE);
#else
		SDL_WM_GrabInput(SDL_GRAB_ON);
#endif
	}
#else
	if (!--mousemng.showcount) {
#if USE_SDL >= 3
		SDL_HideCursor();
#else
		SDL_ShowCursor(SDL_DISABLE);
#endif
#if USE_SDL >= 3
		SDL_SetWindowRelativeMouseMode(window, true);
#elif USE_SDL == 2
		SDL_SetRelativeMouseMode(SDL_TRUE);
#else
		SDL_WM_GrabInput(SDL_GRAB_ON);
#endif
	}
#endif
#endif
}

void mousemng_showcursor(SDL_Window *window) {
#if !defined(DEBUG)
#if defined(EMSCRIPTEN) && !defined(__LIBRETRO__)
#if USE_SDL >= 3
	SDL_HidrCursor();
#else
	SDL_ShowCursor(SDL_ENABLE);
#endif
#if USE_SDL >= 3
	SDL_SetWindowRelativeMouseMode(window, false);
#elif USE_SDL == 2
	SDL_SetRelativeMouseMode(SDL_FALSE);
#else
	SDL_WM_GrabInput(SDL_GRAB_OFF);
#endif
#else
	if (!mousemng.showcount++) {
#if USE_SDL >= 3
		SDL_ShowCursor();
#else
		SDL_ShowCursor(SDL_ENABLE);
#endif
#if USE_SDL >= 3
		SDL_SetWindowRelativeMouseMode(window, false);
#elif USE_SDL == 2
		SDL_SetRelativeMouseMode(SDL_FALSE);
#else
		SDL_WM_GrabInput(SDL_GRAB_OFF);
#endif
	}
#endif
#endif
}

void mousemng_onmove(SDL_MouseMotionEvent *motion) {
#if defined(EMSCRIPTEN) && !defined(__LIBRETRO__)
	if(captured) {
		mousemng.x += motion->xrel;
		mousemng.y += motion->yrel;
	}
#else
	mousemng.x += motion->xrel;
	mousemng.y += motion->yrel;
#endif
}
#else	/* __LIBRETRO__ */
void mousemng_onmove(int x, int y) {
	mousemng.x += x;
	mousemng.y += y;
}
#endif	/* __LIBRETRO__ */

#endif	/* NP2_MACOS_NATIVE */

