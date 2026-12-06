/**
 * @file	mackbd.c
 * @brief	macOS 가상 키코드(`kVK_*`) -> PC-98 키코드 변환 (`sdl/kbtrans.c`의 macOS 네이티브 대체)
 *
 * `np2oscfg.MACKBD` 가 OFF 이면 키의 물리적 위치를 기준으로 변환하며
 * (`KEY_KEY106`/`KEY_KEY101`, `np2oscfg.xrollkey`, `np2oscfg.F12KEY`),
 * ON 이면 Mac ASCII 키보드 레이아웃 문자를 기준으로 PC-98 키코드 및 가상 Shift 상태를 매핑한다.
 */

#include "compiler.h"
#include <Carbon/Carbon.h>
#include <string.h>
#include "np2.h"
#include "kbtrans.h"
#include "kbdmng.h"
#include "keystat.h"

#define	MAC_KEY_NC				0xff
#define	MAC_PC98_KEY_SHIFT		0x70
#define	MAC_SHIFT_MASK_LEFT		0x01
#define	MAC_SHIFT_MASK_RIGHT	0x02

/// 가상 Shift 강제 상태.
typedef enum {
	MAC_SHIFT_OVERRIDE_NONE = 0,
	MAC_SHIFT_OVERRIDE_FORCE_ON,
	MAC_SHIFT_OVERRIDE_FORCE_OFF
} MacShiftOverride;

/// `kVK_*` 슬롯별 눌림 상태 및 실제 전송한 PC-98 키코드 기록.
typedef struct {
	BOOL	isPressed;
	UINT8	pc98Keycode;
} MacPressedKeyState;

/// 문자에 대응하는 PC-98 키코드 및 Shift 필요 여부.
typedef struct {
	UINT8	keycode;
	BOOL	requiresShift;
} MacPC98KeyMapping;

/// Carbon 가상 키코드와 PC-98 키코드의 1:1 매핑 엔트리.
typedef struct {
	UINT16	virtualKey;
	UINT8	keycode;
} MACKCNV;

/// US ANSI 폴백 테이블 엔트리.
typedef struct {
	UINT16	virtualKey;
	UniChar	unshiftedChar;
	UniChar	shiftedChar;
} MacAnsiFallbackEntry;

/// `kVK_*` (0x00..0x7f) 에 대응하는 PC-98 물리 키코드 변환 테이블.
static UINT8 s_keyTable[128];
/// 키코드별 현재 눌림 상태 및 전송 키코드 추적 테이블.
static MacPressedKeyState s_pressedKeys[128];
/// 물리 좌/우 Shift 키 눌림 비트마스크 (`MAC_SHIFT_MASK_*`).
static UINT8 s_physicalShiftMask = 0;
/// 현재 PC-98 키보드 컨트롤러에 Shift(`0x70`)가 눌린 것으로 전달되었는지 여부.
static BOOL s_isPC98ShiftDown = FALSE;
/// Mac 레이아웃 매핑을 위해 임시로 적용된 가상 Shift 상태.
static MacShiftOverride s_shiftOverride = MAC_SHIFT_OVERRIDE_NONE;
/// 현재 가상 Shift 오버라이드를 소유한 Mac 가상 키코드.
static UINT s_shiftOverrideVirtualKey = MAC_KEY_NC;

/// F12 키에 할당할 수 있는 PC-98 키코드 목록 (COPY, STOP, 텐키 =, 텐키 ,).
static const UINT8 s_f12Keys[] = { 0x61, 0x60, 0x4d, 0x4f };

static const MACKCNV s_keyConversions[] = {
	{kVK_Escape,				0x00},	{kVK_ANSI_1,				0x01},
	{kVK_ANSI_2,				0x02},	{kVK_ANSI_3,				0x03},
	{kVK_ANSI_4,				0x04},	{kVK_ANSI_5,				0x05},
	{kVK_ANSI_6,				0x06},	{kVK_ANSI_7,				0x07},
	{kVK_ANSI_8,				0x08},	{kVK_ANSI_9,				0x09},
	{kVK_ANSI_0,				0x0a},	{kVK_ANSI_Minus,			0x0b},
	{kVK_ANSI_Equal,			0x0c},	{kVK_JIS_Yen,				0x0d},
	{kVK_Delete,				0x0e},	{kVK_Tab,					0x0f},

	{kVK_ANSI_Q,				0x10},	{kVK_ANSI_W,				0x11},
	{kVK_ANSI_E,				0x12},	{kVK_ANSI_R,				0x13},
	{kVK_ANSI_T,				0x14},	{kVK_ANSI_Y,				0x15},
	{kVK_ANSI_U,				0x16},	{kVK_ANSI_I,				0x17},
	{kVK_ANSI_O,				0x18},	{kVK_ANSI_P,				0x19},
	{kVK_ANSI_LeftBracket,		0x1a},	{kVK_ANSI_RightBracket,		0x1b},
	{kVK_Return,				0x1c},	{kVK_ANSI_A,				0x1d},
	{kVK_ANSI_S,				0x1e},	{kVK_ANSI_D,				0x1f},

	{kVK_ANSI_F,				0x20},	{kVK_ANSI_G,				0x21},
	{kVK_ANSI_H,				0x22},	{kVK_ANSI_J,				0x23},
	{kVK_ANSI_K,				0x24},	{kVK_ANSI_L,				0x25},
	{kVK_ANSI_Semicolon,		0x26},	{kVK_ANSI_Quote,			0x27},
	{kVK_ANSI_Backslash,		0x28},	{kVK_ANSI_Z,				0x29},
	{kVK_ANSI_X,				0x2a},	{kVK_ANSI_C,				0x2b},
	{kVK_ANSI_V,				0x2c},	{kVK_ANSI_B,				0x2d},
	{kVK_ANSI_N,				0x2e},	{kVK_ANSI_M,				0x2f},

	{kVK_ANSI_Comma,			0x30},	{kVK_ANSI_Period,			0x31},
	{kVK_ANSI_Slash,			0x32},	{kVK_JIS_Underscore,		0x33},
	{kVK_Space,					0x34},
	{kVK_PageUp,				0x36},	{kVK_PageDown,				0x37},
	{kVK_Help,					0x38},	{kVK_ForwardDelete,			0x39},
	{kVK_UpArrow,				0x3a},	{kVK_LeftArrow,				0x3b},
	{kVK_RightArrow,			0x3c},	{kVK_DownArrow,				0x3d},
	{kVK_Home,					0x3e},	{kVK_End,					0x3f},

	{kVK_ANSI_KeypadMinus,		0x40},	{kVK_ANSI_KeypadDivide,		0x41},
	{kVK_ANSI_Keypad7,			0x42},	{kVK_ANSI_Keypad8,			0x43},
	{kVK_ANSI_Keypad9,			0x44},	{kVK_ANSI_KeypadMultiply,	0x45},
	{kVK_ANSI_Keypad4,			0x46},	{kVK_ANSI_Keypad5,			0x47},
	{kVK_ANSI_Keypad6,			0x48},	{kVK_ANSI_KeypadPlus,		0x49},
	{kVK_ANSI_Keypad1,			0x4a},	{kVK_ANSI_Keypad2,			0x4b},
	{kVK_ANSI_Keypad3,			0x4c},	{kVK_ANSI_KeypadEquals,		0x4d},
	{kVK_ANSI_Keypad0,			0x4e},	{kVK_JIS_KeypadComma,		0x4f},
	{kVK_ANSI_KeypadDecimal,	0x50},	{kVK_ANSI_KeypadEnter,		0x1c},

	{kVK_F15,					0x60},	{kVK_F13,					0x61},
	{kVK_F1,					0x62},	{kVK_F2,					0x63},
	{kVK_F3,					0x64},	{kVK_F4,					0x65},
	{kVK_F5,					0x66},	{kVK_F6,					0x67},
	{kVK_F7,					0x68},	{kVK_F8,					0x69},
	{kVK_F9,					0x6a},	{kVK_F10,					0x6b},

	{kVK_Shift,					MAC_PC98_KEY_SHIFT},	{kVK_RightShift,	MAC_PC98_KEY_SHIFT},
	{kVK_CapsLock,				0x71},
	{kVK_Option,				0x73},	{kVK_RightOption,			0x73},
	{kVK_Control,				0x74},	{kVK_RightControl,			0x74}
};

static const MacAnsiFallbackEntry s_ansiFallbackTable[] = {
	{kVK_ANSI_A, 'a', 'A'},		{kVK_ANSI_B, 'b', 'B'},		{kVK_ANSI_C, 'c', 'C'},
	{kVK_ANSI_D, 'd', 'D'},		{kVK_ANSI_E, 'e', 'E'},		{kVK_ANSI_F, 'f', 'F'},
	{kVK_ANSI_G, 'g', 'G'},		{kVK_ANSI_H, 'h', 'H'},		{kVK_ANSI_I, 'i', 'I'},
	{kVK_ANSI_J, 'j', 'J'},		{kVK_ANSI_K, 'k', 'K'},		{kVK_ANSI_L, 'l', 'L'},
	{kVK_ANSI_M, 'm', 'M'},		{kVK_ANSI_N, 'n', 'N'},		{kVK_ANSI_O, 'o', 'O'},
	{kVK_ANSI_P, 'p', 'P'},		{kVK_ANSI_Q, 'q', 'Q'},		{kVK_ANSI_R, 'r', 'R'},
	{kVK_ANSI_S, 's', 'S'},		{kVK_ANSI_T, 't', 'T'},		{kVK_ANSI_U, 'u', 'U'},
	{kVK_ANSI_V, 'v', 'V'},		{kVK_ANSI_W, 'w', 'W'},		{kVK_ANSI_X, 'x', 'X'},
	{kVK_ANSI_Y, 'y', 'Y'},		{kVK_ANSI_Z, 'z', 'Z'},
	{kVK_ANSI_1, '1', '!'},		{kVK_ANSI_2, '2', '@'},		{kVK_ANSI_3, '3', '#'},
	{kVK_ANSI_4, '4', '$'},		{kVK_ANSI_5, '5', '%'},		{kVK_ANSI_6, '6', '^'},
	{kVK_ANSI_7, '7', '&'},		{kVK_ANSI_8, '8', '*'},		{kVK_ANSI_9, '9', '('},
	{kVK_ANSI_0, '0', ')'},
	{kVK_ANSI_Grave, '`', '~'},
	{kVK_ANSI_Minus, '-', '_'},
	{kVK_ANSI_Equal, '=', '+'},
	{kVK_ANSI_LeftBracket, '[', '{'},
	{kVK_ANSI_RightBracket, ']', '}'},
	{kVK_ANSI_Backslash, '\\', '|'},
	{kVK_ANSI_Semicolon, ';', ':'},
	{kVK_ANSI_Quote, '\'', '\"'},
	{kVK_ANSI_Comma, ',', '<'},
	{kVK_ANSI_Period, '.', '>'},
	{kVK_ANSI_Slash, '/', '?'},
	{kVK_JIS_Yen, 0x00a5, '|'},
	{kVK_JIS_Underscore, '_', '_'}
};

/// 물리 Shift 상태와 가상 Shift 오버라이드를 반영해 PC-98 Shift(`0x70`) 상태를 동기화한다.
static void syncPC98ShiftState(void) {

	BOOL	desiredShiftDown;

	if (s_shiftOverride == MAC_SHIFT_OVERRIDE_FORCE_ON) {
		desiredShiftDown = TRUE;
	} else if (s_shiftOverride == MAC_SHIFT_OVERRIDE_FORCE_OFF) {
		desiredShiftDown = FALSE;
	} else {
		desiredShiftDown = (s_physicalShiftMask != 0) ? TRUE : FALSE;
	}

	if (desiredShiftDown != s_isPC98ShiftDown) {
		if (desiredShiftDown) {
			keystat_keydown(MAC_PC98_KEY_SHIFT);
		} else {
			keystat_keyup(MAC_PC98_KEY_SHIFT);
		}
		s_isPC98ShiftDown = desiredShiftDown;
	}
}

/// 지정한 가상 키를 제외한 다른 눌린 키가 동일한 PC-98 키코드를 점유 중인지 확인한다.
///
/// - Parameters:
///   - excludeVirtualKey: 검사에서 제외할 Mac 가상 키코드.
///   - pc98Keycode: 확인할 PC-98 키코드.
/// - Returns: 다른 눌린 가상 키가 해당 PC-98 키코드를 유지 중이면 `TRUE`.
static BOOL isPC98KeyHeldByOtherVirtualKey(UINT excludeVirtualKey, UINT8 pc98Keycode) {

	UINT	index;

	for (index = 0; index < NELEMENTS(s_pressedKeys); index++) {
		if ((index != excludeVirtualKey) &&
			(s_pressedKeys[index].isPressed) &&
			(s_pressedKeys[index].pc98Keycode == pc98Keycode)) {
			return TRUE;
		}
	}
	return FALSE;
}

/// 물리 Control 또는 Option 키가 현재 눌려 있는지 반환한다.
///
/// - Returns: Control 또는 Option 키 중 하나라도 눌려 있으면 `TRUE`.
static BOOL isControlOrOptionPressed(void) {

	return (s_pressedKeys[kVK_Control].isPressed ||
			s_pressedKeys[kVK_RightControl].isPressed ||
			s_pressedKeys[kVK_Option].isPressed ||
			s_pressedKeys[kVK_RightOption].isPressed) ? TRUE : FALSE;
}

/// Mac 키보드 레이아웃 문자 변환 대상(메인 문자·기호 블록)인지 판정한다.
///
/// - Parameters:
///   - virtualKey: `NSEvent.keyCode` (`kVK_*`).
/// - Returns: 문자/기호 변환 대상이면 `TRUE`, 텐키·기능키·제어키 등이면 `FALSE`.
static BOOL isLayoutTranslatableVirtualKey(UINT virtualKey) {

	switch (virtualKey) {
		case kVK_ANSI_A:			case kVK_ANSI_S:			case kVK_ANSI_D:
		case kVK_ANSI_F:			case kVK_ANSI_H:			case kVK_ANSI_G:
		case kVK_ANSI_Z:			case kVK_ANSI_X:			case kVK_ANSI_C:
		case kVK_ANSI_V:			case kVK_ISO_Section:		case kVK_ANSI_B:
		case kVK_ANSI_Q:			case kVK_ANSI_W:			case kVK_ANSI_E:
		case kVK_ANSI_R:			case kVK_ANSI_Y:			case kVK_ANSI_T:
		case kVK_ANSI_1:			case kVK_ANSI_2:			case kVK_ANSI_3:
		case kVK_ANSI_4:			case kVK_ANSI_6:			case kVK_ANSI_5:
		case kVK_ANSI_Equal:		case kVK_ANSI_9:			case kVK_ANSI_7:
		case kVK_ANSI_Minus:		case kVK_ANSI_8:			case kVK_ANSI_0:
		case kVK_ANSI_RightBracket:	case kVK_ANSI_O:			case kVK_ANSI_U:
		case kVK_ANSI_LeftBracket:	case kVK_ANSI_I:			case kVK_ANSI_P:
		case kVK_ANSI_L:			case kVK_ANSI_J:			case kVK_ANSI_Quote:
		case kVK_ANSI_K:			case kVK_ANSI_Semicolon:	case kVK_ANSI_Backslash:
		case kVK_ANSI_Comma:		case kVK_ANSI_Slash:		case kVK_ANSI_N:
		case kVK_ANSI_M:			case kVK_ANSI_Period:		case kVK_ANSI_Grave:
		case kVK_JIS_Yen:			case kVK_JIS_Underscore:
			return TRUE;

		default:
			return FALSE;
	}
}

/// 현재 시스템 ASCII 키보드 레이아웃(`uchr`)으로 가상 키코드의 문자를 조회한다.
///
/// - Parameters:
///   - virtualKey: `NSEvent.keyCode` (`kVK_*`).
///   - isShiftDown: Shift 조합으로 조회할지 여부.
///   - outCharacter: 변환된 `UniChar` 를 저장할 포인터.
/// - Returns: 유효한 단일 문자를 얻었으면 `TRUE`, 실패 시 `FALSE`.
static BOOL translateVirtualKeyWithSystemLayout(UINT virtualKey, BOOL isShiftDown, UniChar *outCharacter) {

	TISInputSourceRef	inputSource = NULL;
	CFDataRef			layoutData = NULL;
	const UCKeyboardLayout *keyboardLayout = NULL;
	UInt32				modifierKeyState;
	UInt32				deadKeyState = 0;
	UniChar				characters[4];
	UniCharCount		actualLength = 0;
	OSStatus			status;
	BOOL				translated = FALSE;

	if (outCharacter == NULL) {
		return FALSE;
	}

	inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
	if (inputSource == NULL) {
		return FALSE;
	}

	layoutData = (CFDataRef)TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData);
	if ((layoutData == NULL) || (CFDataGetLength(layoutData) <= 0)) {
		CFRelease(inputSource);
		return FALSE;
	}

	keyboardLayout = (const UCKeyboardLayout *)CFDataGetBytePtr(layoutData);
	if (keyboardLayout == NULL) {
		CFRelease(inputSource);
		return FALSE;
	}

	modifierKeyState = isShiftDown ? (((UInt32)shiftKey >> 8) & 0xffU) : 0U;
	status = UCKeyTranslate(keyboardLayout,
							(UInt16)virtualKey,
							kUCKeyActionDown,
							modifierKeyState,
							LMGetKbdType(),
							kUCKeyTranslateNoDeadKeysMask,
							&deadKeyState,
							(UniCharCount)NELEMENTS(characters),
							&actualLength,
							characters);
	if ((status == noErr) && (actualLength == 0) && (deadKeyState != 0)) {
		status = UCKeyTranslate(keyboardLayout,
								(UInt16)kVK_Space,
								kUCKeyActionDown,
								0U,
								LMGetKbdType(),
								kUCKeyTranslateNoDeadKeysMask,
								&deadKeyState,
								(UniCharCount)NELEMENTS(characters),
								&actualLength,
								characters);
	}
	if ((status == noErr) && (actualLength > 0)) {
		*outCharacter = characters[0];
		translated = TRUE;
	}

	CFRelease(inputSource);
	return translated;
}

/// US ANSI 기본 테이블을 이용해 가상 키코드의 문자를 조회한다 (`uchr` 조회 실패 시 폴백).
///
/// - Parameters:
///   - virtualKey: `NSEvent.keyCode` (`kVK_*`).
///   - isShiftDown: Shift 조합으로 조회할지 여부.
///   - outCharacter: 변환된 `UniChar` 를 저장할 포인터.
/// - Returns: 폴백 매핑이 존재하면 `TRUE`, 없으면 `FALSE`.
static BOOL translateVirtualKeyWithAnsiFallback(UINT virtualKey, BOOL isShiftDown, UniChar *outCharacter) {

	size_t	index;

	if (outCharacter == NULL) {
		return FALSE;
	}
	for (index = 0; index < NELEMENTS(s_ansiFallbackTable); index++) {
		if (s_ansiFallbackTable[index].virtualKey == virtualKey) {
			*outCharacter = isShiftDown
				? s_ansiFallbackTable[index].shiftedChar
				: s_ansiFallbackTable[index].unshiftedChar;
			return TRUE;
		}
	}
	return FALSE;
}

/// Mac 키보드 레이아웃에서 얻은 `UniChar` 를 PC-98 키코드와 Shift 필요 여부로 변환한다.
///
/// - Parameters:
///   - character: 변환할 ASCII / `¥` 문자.
///   - outMapping: 대응하는 PC-98 키코드와 Shift 필요 여부를 저장할 포인터.
/// - Returns: PC-98 키보드(`bios/keytable.res`)에 대응하는 문자이면 `TRUE`, 아니면 `FALSE`.
static BOOL mapUnicodeToPC98(UniChar character, MacPC98KeyMapping *outMapping) {

	UINT8	keycode = MAC_KEY_NC;
	BOOL	requiresShift = FALSE;

	if (outMapping == NULL) {
		return FALSE;
	}

	switch (character) {
		case '1':	keycode = 0x01;	requiresShift = FALSE;	break;
		case '!':	keycode = 0x01;	requiresShift = TRUE;	break;
		case '2':	keycode = 0x02;	requiresShift = FALSE;	break;
		case '\"':	keycode = 0x02;	requiresShift = TRUE;	break;
		case '3':	keycode = 0x03;	requiresShift = FALSE;	break;
		case '#':	keycode = 0x03;	requiresShift = TRUE;	break;
		case '4':	keycode = 0x04;	requiresShift = FALSE;	break;
		case '$':	keycode = 0x04;	requiresShift = TRUE;	break;
		case '5':	keycode = 0x05;	requiresShift = FALSE;	break;
		case '%':	keycode = 0x05;	requiresShift = TRUE;	break;
		case '6':	keycode = 0x06;	requiresShift = FALSE;	break;
		case '&':	keycode = 0x06;	requiresShift = TRUE;	break;
		case '7':	keycode = 0x07;	requiresShift = FALSE;	break;
		case '\'':	keycode = 0x07;	requiresShift = TRUE;	break;
		case '8':	keycode = 0x08;	requiresShift = FALSE;	break;
		case '(':	keycode = 0x08;	requiresShift = TRUE;	break;
		case '9':	keycode = 0x09;	requiresShift = FALSE;	break;
		case ')':	keycode = 0x09;	requiresShift = TRUE;	break;
		case '0':	keycode = 0x0a;	requiresShift = FALSE;	break;

		case '-':	keycode = 0x0b;	requiresShift = FALSE;	break;
		case '=':	keycode = 0x0b;	requiresShift = TRUE;	break;
		case '^':	keycode = 0x0c;	requiresShift = FALSE;	break;
		case '`':	keycode = 0x0c;	requiresShift = TRUE;	break;
		case '\\':
		case 0x00a5:
					keycode = 0x0d;	requiresShift = FALSE;	break;
		case '|':	keycode = 0x0d;	requiresShift = TRUE;	break;

		case '@':	keycode = 0x1a;	requiresShift = FALSE;	break;
		case '~':	keycode = 0x1a;	requiresShift = TRUE;	break;
		case '[':	keycode = 0x1b;	requiresShift = FALSE;	break;
		case '{':	keycode = 0x1b;	requiresShift = TRUE;	break;

		case ';':	keycode = 0x26;	requiresShift = FALSE;	break;
		case '+':	keycode = 0x26;	requiresShift = TRUE;	break;
		case ':':	keycode = 0x27;	requiresShift = FALSE;	break;
		case '*':	keycode = 0x27;	requiresShift = TRUE;	break;
		case ']':	keycode = 0x28;	requiresShift = FALSE;	break;
		case '}':	keycode = 0x28;	requiresShift = TRUE;	break;

		case ',':	keycode = 0x30;	requiresShift = FALSE;	break;
		case '<':	keycode = 0x30;	requiresShift = TRUE;	break;
		case '.':	keycode = 0x31;	requiresShift = FALSE;	break;
		case '>':	keycode = 0x31;	requiresShift = TRUE;	break;
		case '/':	keycode = 0x32;	requiresShift = FALSE;	break;
		case '?':	keycode = 0x32;	requiresShift = TRUE;	break;
		case '_':	keycode = 0x33;	requiresShift = TRUE;	break;

		case 'q':	keycode = 0x10;	requiresShift = FALSE;	break;
		case 'Q':	keycode = 0x10;	requiresShift = TRUE;	break;
		case 'w':	keycode = 0x11;	requiresShift = FALSE;	break;
		case 'W':	keycode = 0x11;	requiresShift = TRUE;	break;
		case 'e':	keycode = 0x12;	requiresShift = FALSE;	break;
		case 'E':	keycode = 0x12;	requiresShift = TRUE;	break;
		case 'r':	keycode = 0x13;	requiresShift = FALSE;	break;
		case 'R':	keycode = 0x13;	requiresShift = TRUE;	break;
		case 't':	keycode = 0x14;	requiresShift = FALSE;	break;
		case 'T':	keycode = 0x14;	requiresShift = TRUE;	break;
		case 'y':	keycode = 0x15;	requiresShift = FALSE;	break;
		case 'Y':	keycode = 0x15;	requiresShift = TRUE;	break;
		case 'u':	keycode = 0x16;	requiresShift = FALSE;	break;
		case 'U':	keycode = 0x16;	requiresShift = TRUE;	break;
		case 'i':	keycode = 0x17;	requiresShift = FALSE;	break;
		case 'I':	keycode = 0x17;	requiresShift = TRUE;	break;
		case 'o':	keycode = 0x18;	requiresShift = FALSE;	break;
		case 'O':	keycode = 0x18;	requiresShift = TRUE;	break;
		case 'p':	keycode = 0x19;	requiresShift = FALSE;	break;
		case 'P':	keycode = 0x19;	requiresShift = TRUE;	break;

		case 'a':	keycode = 0x1d;	requiresShift = FALSE;	break;
		case 'A':	keycode = 0x1d;	requiresShift = TRUE;	break;
		case 's':	keycode = 0x1e;	requiresShift = FALSE;	break;
		case 'S':	keycode = 0x1e;	requiresShift = TRUE;	break;
		case 'd':	keycode = 0x1f;	requiresShift = FALSE;	break;
		case 'D':	keycode = 0x1f;	requiresShift = TRUE;	break;
		case 'f':	keycode = 0x20;	requiresShift = FALSE;	break;
		case 'F':	keycode = 0x20;	requiresShift = TRUE;	break;
		case 'g':	keycode = 0x21;	requiresShift = FALSE;	break;
		case 'G':	keycode = 0x21;	requiresShift = TRUE;	break;
		case 'h':	keycode = 0x22;	requiresShift = FALSE;	break;
		case 'H':	keycode = 0x22;	requiresShift = TRUE;	break;
		case 'j':	keycode = 0x23;	requiresShift = FALSE;	break;
		case 'J':	keycode = 0x23;	requiresShift = TRUE;	break;
		case 'k':	keycode = 0x24;	requiresShift = FALSE;	break;
		case 'K':	keycode = 0x24;	requiresShift = TRUE;	break;
		case 'l':	keycode = 0x25;	requiresShift = FALSE;	break;
		case 'L':	keycode = 0x25;	requiresShift = TRUE;	break;

		case 'z':	keycode = 0x29;	requiresShift = FALSE;	break;
		case 'Z':	keycode = 0x29;	requiresShift = TRUE;	break;
		case 'x':	keycode = 0x2a;	requiresShift = FALSE;	break;
		case 'X':	keycode = 0x2a;	requiresShift = TRUE;	break;
		case 'c':	keycode = 0x2b;	requiresShift = FALSE;	break;
		case 'C':	keycode = 0x2b;	requiresShift = TRUE;	break;
		case 'v':	keycode = 0x2c;	requiresShift = FALSE;	break;
		case 'V':	keycode = 0x2c;	requiresShift = TRUE;	break;
		case 'b':	keycode = 0x2d;	requiresShift = FALSE;	break;
		case 'B':	keycode = 0x2d;	requiresShift = TRUE;	break;
		case 'n':	keycode = 0x2e;	requiresShift = FALSE;	break;
		case 'N':	keycode = 0x2e;	requiresShift = TRUE;	break;
		case 'm':	keycode = 0x2f;	requiresShift = FALSE;	break;
		case 'M':	keycode = 0x2f;	requiresShift = TRUE;	break;

		default:
			return FALSE;
	}

	outMapping->keycode = keycode;
	outMapping->requiresShift = requiresShift;
	return TRUE;
}

/// Carbon 가상 키코드를 현재 물리 키보드 설정에 맞는 PC-98 키코드로 변환한다.
///
/// - Parameters:
///   - key: `NSEvent.keyCode` (`kVK_*`).
/// - Returns: PC-98 키코드 (`0x00`..`0x7f`). 대응 키가 없으면 `MAC_KEY_NC`.
static UINT8 mapVirtualKeyToPC98(UINT key) {

	if (key == kVK_F12) {
		UINT f12Index = np2oscfg.F12KEY - 1;
		return (f12Index < NELEMENTS(s_f12Keys)) ? s_f12Keys[f12Index] : MAC_KEY_NC;
	}
	if (np2oscfg.xrollkey) {
		if (key == kVK_PageUp) {
			key = kVK_PageDown;
		} else if (key == kVK_PageDown) {
			key = kVK_PageUp;
		}
	}
	if ((np2oscfg.KEYBOARD == KEY_KEY101) && (key == kVK_ANSI_Grave)) {
		return 0x0d;
	}
	return (key < NELEMENTS(s_keyTable)) ? s_keyTable[key] : MAC_KEY_NC;
}

/// Mac 키보드 레이아웃 옵션을 반영해 가상 키코드를 PC-98 키코드와 Shift 오버라이드로 변환한다.
///
/// - Parameters:
///   - key: `NSEvent.keyCode` (`kVK_*`).
///   - outKeycode: 전송할 PC-98 키코드를 저장할 포인터.
///   - outOverride: 이 키 입력 동안 필요한 가상 Shift 오버라이드를 저장할 포인터.
/// - Returns: 유효한 PC-98 키코드로 변환되었으면 `TRUE`, 아니면 `FALSE`.
static BOOL resolvePC98KeyAndShiftOverride(UINT key, UINT8 *outKeycode, MacShiftOverride *outOverride) {

	BOOL				isPhysicalShiftDown;
	UniChar				translatedChar = 0;
	MacPC98KeyMapping	mapping;

	if ((outKeycode == NULL) || (outOverride == NULL)) {
		return FALSE;
	}

	*outOverride = MAC_SHIFT_OVERRIDE_NONE;
	if ((np2oscfg.MACKBD != 0) && isLayoutTranslatableVirtualKey(key)) {
		isPhysicalShiftDown = (s_physicalShiftMask != 0) ? TRUE : FALSE;
		if ((translateVirtualKeyWithSystemLayout(key, isPhysicalShiftDown, &translatedChar) ||
			 translateVirtualKeyWithAnsiFallback(key, isPhysicalShiftDown, &translatedChar)) &&
			mapUnicodeToPC98(translatedChar, &mapping)) {
			*outKeycode = mapping.keycode;
			if (!isControlOrOptionPressed()) {
				if (mapping.requiresShift && (!isPhysicalShiftDown)) {
					*outOverride = MAC_SHIFT_OVERRIDE_FORCE_ON;
				} else if ((!mapping.requiresShift) && isPhysicalShiftDown) {
					*outOverride = MAC_SHIFT_OVERRIDE_FORCE_OFF;
				}
			}
			return TRUE;
		}
	}

	*outKeycode = mapVirtualKeyToPC98(key);
	return (*outKeycode != MAC_KEY_NC) ? TRUE : FALSE;
}

void sdlkbd_initialize(void) {

	size_t	index;

	memset(s_keyTable, MAC_KEY_NC, sizeof(s_keyTable));
	for (index = 0; index < NELEMENTS(s_keyConversions); index++) {
		if (s_keyConversions[index].virtualKey < NELEMENTS(s_keyTable)) {
			s_keyTable[s_keyConversions[index].virtualKey] = s_keyConversions[index].keycode;
		}
	}
	sdlkbd_reset();
}

void sdlkbd_reset(void) {

	size_t	index;

	for (index = 0; index < NELEMENTS(s_pressedKeys); index++) {
		s_pressedKeys[index].isPressed = FALSE;
		s_pressedKeys[index].pc98Keycode = MAC_KEY_NC;
	}
	s_physicalShiftMask = 0;
	s_isPC98ShiftDown = FALSE;
	s_shiftOverride = MAC_SHIFT_OVERRIDE_NONE;
	s_shiftOverrideVirtualKey = MAC_KEY_NC;
}

/// Cocoa 이벤트의 현재 물리 좌/우 Shift 상태와 내부 추적 상태를 동기화한다.
///
/// - Parameters:
///   - isLeftShiftDown: 왼쪽 Shift 키가 현재 눌려 있으면 `TRUE`.
///   - isRightShiftDown: 오른쪽 Shift 키가 현재 눌려 있으면 `TRUE`.
void sdlkbd_sync_shift(BOOL isLeftShiftDown, BOOL isRightShiftDown) {

	UINT8	newShiftMask = 0;

	if (isLeftShiftDown) {
		newShiftMask |= MAC_SHIFT_MASK_LEFT;
	}
	if (isRightShiftDown) {
		newShiftMask |= MAC_SHIFT_MASK_RIGHT;
	}
	if (newShiftMask != s_physicalShiftMask) {
		s_physicalShiftMask = newShiftMask;
		s_pressedKeys[kVK_Shift].isPressed = isLeftShiftDown ? TRUE : FALSE;
		s_pressedKeys[kVK_Shift].pc98Keycode = isLeftShiftDown ? MAC_PC98_KEY_SHIFT : MAC_KEY_NC;
		s_pressedKeys[kVK_RightShift].isPressed = isRightShiftDown ? TRUE : FALSE;
		s_pressedKeys[kVK_RightShift].pc98Keycode = isRightShiftDown ? MAC_PC98_KEY_SHIFT : MAC_KEY_NC;
		syncPC98ShiftState();
	}
}

void sdlkbd_keydown(UINT key) {

	UINT8				pc98Keycode = MAC_KEY_NC;
	MacShiftOverride	desiredOverride = MAC_SHIFT_OVERRIDE_NONE;
	BOOL				isModifierKey;

	if (key >= NELEMENTS(s_pressedKeys)) {
		return;
	}

	if ((key == kVK_Shift) || (key == kVK_RightShift)) {
		UINT8 bitMask = (key == kVK_Shift) ? MAC_SHIFT_MASK_LEFT : MAC_SHIFT_MASK_RIGHT;
		s_physicalShiftMask |= bitMask;
		s_pressedKeys[key].isPressed = TRUE;
		s_pressedKeys[key].pc98Keycode = MAC_PC98_KEY_SHIFT;
		syncPC98ShiftState();
		return;
	}

	if (s_pressedKeys[key].isPressed) {
		return;
	}

	if (!resolvePC98KeyAndShiftOverride(key, &pc98Keycode, &desiredOverride)) {
		return;
	}

	isModifierKey = ((key == kVK_Control) || (key == kVK_RightControl) ||
					 (key == kVK_Option) || (key == kVK_RightOption) ||
					 (key == kVK_CapsLock)) ? TRUE : FALSE;
	if (!isModifierKey) {
		s_shiftOverride = desiredOverride;
		s_shiftOverrideVirtualKey = (desiredOverride != MAC_SHIFT_OVERRIDE_NONE) ? key : MAC_KEY_NC;
		syncPC98ShiftState();
	}

	if (!isPC98KeyHeldByOtherVirtualKey(key, pc98Keycode)) {
		keystat_keydown(pc98Keycode);
	}
	s_pressedKeys[key].isPressed = TRUE;
	s_pressedKeys[key].pc98Keycode = pc98Keycode;
}

void sdlkbd_keyup(UINT key) {

	UINT8	pc98Keycode;

	if (key >= NELEMENTS(s_pressedKeys)) {
		return;
	}

	if ((key == kVK_Shift) || (key == kVK_RightShift)) {
		UINT8 bitMask = (key == kVK_Shift) ? MAC_SHIFT_MASK_LEFT : MAC_SHIFT_MASK_RIGHT;
		s_physicalShiftMask &= (UINT8)~bitMask;
		s_pressedKeys[key].isPressed = FALSE;
		s_pressedKeys[key].pc98Keycode = MAC_KEY_NC;
		syncPC98ShiftState();
		return;
	}

	if (!s_pressedKeys[key].isPressed) {
		return;
	}

	pc98Keycode = s_pressedKeys[key].pc98Keycode;
	s_pressedKeys[key].isPressed = FALSE;
	s_pressedKeys[key].pc98Keycode = MAC_KEY_NC;

	if ((pc98Keycode != MAC_KEY_NC) && (!isPC98KeyHeldByOtherVirtualKey(key, pc98Keycode))) {
		keystat_keyup(pc98Keycode);
	}

	if (s_shiftOverrideVirtualKey == key) {
		s_shiftOverride = MAC_SHIFT_OVERRIDE_NONE;
		s_shiftOverrideVirtualKey = MAC_KEY_NC;
		syncPC98ShiftState();
	}
}

void sdlkbd_resetf12(void) {

	size_t	index;

	for (index = 0; index < NELEMENTS(s_f12Keys); index++) {
		keystat_forcerelease(s_f12Keys[index]);
	}
	if (kVK_F12 < NELEMENTS(s_pressedKeys)) {
		s_pressedKeys[kVK_F12].isPressed = FALSE;
		s_pressedKeys[kVK_F12].pc98Keycode = MAC_KEY_NC;
	}
}
