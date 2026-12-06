/*-
 * Copyright (C) 2004 NONAKA Kimihiro <nonakap@gmail.com>
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
 * IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
 * OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
 * IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT, INDIRECT,
 * INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
 * NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
 * THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#include <errno.h>
#include <compiler.h>

#if defined(__LIBRETRO__)
#include "libretro.h"
extern retro_input_state_t input_cb;

static UINT8 s_cJoyFlag = 0;

enum
{
	JOY_LEFT_BIT	= 0x04,
	JOY_RIGHT_BIT	= 0x08,
	JOY_UP_BIT	= 0x01,
	JOY_DOWN_BIT	= 0x02,
	JOY_BTN1_BIT	= 0x40,
	JOY_BTN2_BIT	= 0x20,
	JOY_BTN3_BIT	= 0x80,
	JOY_BTN4_BIT	= 0x10
};

void joymng_sync()
{
	s_cJoyFlag = 0;
}

BYTE joymng_getstat(void) {

	if (s_cJoyFlag == 0)
	{
		UINT8 cJoyFlag = 0xff;

	if (input_cb(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_UP))cJoyFlag &= ~JOY_UP_BIT;
	if (input_cb(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_DOWN))cJoyFlag &= ~JOY_DOWN_BIT;
	if (input_cb(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_LEFT))cJoyFlag &= ~JOY_LEFT_BIT;
	if (input_cb(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_RIGHT))cJoyFlag &= ~JOY_RIGHT_BIT;

	if (input_cb(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_A) )cJoyFlag &= ~JOY_BTN1_BIT;
	if (input_cb(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_B) )cJoyFlag &= ~JOY_BTN3_BIT;
	if (input_cb(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_X) )cJoyFlag &= ~JOY_BTN4_BIT;
	if (input_cb(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_Y) )cJoyFlag &= ~JOY_BTN2_BIT;

	s_cJoyFlag = cJoyFlag;

	}
	return s_cJoyFlag;

}

#elif defined(NP2_MACOS_NATIVE)

#include <np2.h>
#include <joymng.h>
#include <keystat.h>
#include "macjoy.h"

enum {
	STICK_THRESHOLD	= 16000,
	MOUSE_DEADZONE	= 6000
};

static UINT8	s_slotDown[JOYMNG_SLOTS];
static UINT8	s_slotAction[JOYMNG_SLOTS];
static UINT32	s_mouseTick = 0;
static float	s_mouseAccumX = 0.0f;
static float	s_mouseAccumY = 0.0f;
static void		(*s_pressHook)(int slot) = NULL;
static UINT8	s_activeCursorKeyBits = 0;
static BOOL		s_paused = FALSE;

static const UINT8 s_cursorKeyCodes[4] = { 0x3a, 0x3d, 0x3b, 0x3c };

/// 활성 패드가 사용 가능한 상태인지 반환한다.
static BOOL isPadActive(void) {

	return (macjoy_isconnected() && np2oscfg.PADENABLE && !s_paused) ? TRUE : FALSE;
}

/// 지정한 슬롯의 눌림/뗌 상태를 PC-98 키 또는 내부 상태에 반영한다.
///
/// - Parameters:
///   - slot: 버튼 슬롯 인덱스 (`0` ~ `JOYMNG_SLOTS - 1`).
///   - down: 눌렸으면 `TRUE`, 떼었으면 `FALSE`.
static void setButtonSlot(int slot, BOOL down) {

	UINT8	action;

	if ((slot < 0) || (slot >= JOYMNG_SLOTS) || (s_slotDown[slot] == (UINT8)down)) {
		return;
	}
	if (down) {
		if (s_paused) {
			if (s_pressHook != NULL) {
				s_pressHook(slot);
			}
			return;
		}
		if (!np2oscfg.PADENABLE) {
			return;
		}
		action = np2oscfg.PADMAP[slot];
		s_slotDown[slot] = 1;
		s_slotAction[slot] = action;
		if (action < 0x80) {
			keystat_keydown(action);
		}
	} else {
		action = s_slotAction[slot];
		s_slotDown[slot] = 0;
		s_slotAction[slot] = JOYACT_NONE;
		if (action < 0x80) {
			keystat_keyup(action);
		}
	}
}

/// 스틱 기울기를 상하좌우 4방향 비트 마스크(bit0=상, bit1=하, bit2=좌, bit3=우)로 변환한다.
///
/// - Parameters:
///   - stickIndex: `0` (왼쪽 스틱) 또는 `1` (오른쪽 스틱).
/// - Returns: 방향 비트 마스크.
static UINT8 readStickDirection(int stickIndex) {

	UINT8	direction = 0;
	int		axisX = macjoy_getaxis((stickIndex * 2) + 0);
	int		axisY = macjoy_getaxis((stickIndex * 2) + 1);

	if (axisY <= -STICK_THRESHOLD) {
		direction |= 0x01;
	}
	if (axisY >= STICK_THRESHOLD) {
		direction |= 0x02;
	}
	if (axisX <= -STICK_THRESHOLD) {
		direction |= 0x04;
	}
	if (axisX >= STICK_THRESHOLD) {
		direction |= 0x08;
	}
	return direction;
}

/// `JOYSTICK_CURSOR` 모드로 설정된 스틱 입력을 PC-98 방향키 누름/뗌으로 갱신한다.
///
/// - Parameters:
///   - forceOff: `TRUE` 이면 모든 방향키를 해제한다.
static void updateCursorKeys(BOOL forceOff) {

	UINT8	nextKeys = 0;
	UINT8	changedKeys;

	if ((!forceOff) && (isPadActive())) {
		for (int stickIndex = 0; stickIndex < 2; stickIndex++) {
			if (np2oscfg.PADSTICK[stickIndex] == JOYSTICK_CURSOR) {
				nextKeys |= readStickDirection(stickIndex);
			}
		}
	}
	changedKeys = nextKeys ^ s_activeCursorKeyBits;
	s_activeCursorKeyBits = nextKeys;
	for (int bitIndex = 0; bitIndex < 4; bitIndex++) {
		if (changedKeys & (1 << bitIndex)) {
			if (nextKeys & (1 << bitIndex)) {
				keystat_keydown(s_cursorKeyCodes[bitIndex]);
			} else {
				keystat_keyup(s_cursorKeyCodes[bitIndex]);
			}
		}
	}
}

/// 게임패드 매니저와 백엔드를 초기화한다.
void joymng_initialize(void) {

	for (int slot = 0; slot < JOYMNG_SLOTS; slot++) {
		s_slotDown[slot] = 0;
		s_slotAction[slot] = JOYACT_NONE;
	}
	s_activeCursorKeyBits = 0;
	s_paused = FALSE;
	macjoy_initialize();
}

/// 게임패드 입력을 해제하고 백엔드를 종료한다.
void joymng_deinitialize(void) {

	joymng_releaseall();
	macjoy_deinitialize();
}

/// 프레임 시작 시 조이스틱 상태 동기화 훅.
void joymng_sync(void) {
}

/// 게임패드 사용 가능 여부를 반환한다.
REG8 joymng_available(void) {

	return isPadActive() ? (REG8)1 : (REG8)0;
}

/// 백엔드(`macjoy.m`) 폴링을 수행해 버튼/축 변화를 반영한다.
void joymng_poll(void) {

	macjoy_poll();
}

/// 백엔드로부터 버튼 슬롯 상태 변화를 전달받는다.
void joymng_padbutton(int slot, BOOL down) {

	setButtonSlot(slot, down);
}

/// 백엔드로부터 스틱 축 변화를 전달받아 커서 키를 갱신한다.
void joymng_padaxis(void) {

	updateCursorKeys(FALSE);
}

/// 백엔드로부터 활성 패드 분리 알림을 받아 눌린 입력을 모두 해제한다.
void joymng_padremoved(void) {

	joymng_releaseall();
}

/// 현재 눌려 있는 모든 게임패드 버튼 및 스틱 커서 키를 해제한다.
void joymng_releaseall(void) {

	for (int slot = 0; slot < JOYMNG_SLOTS; slot++) {
		setButtonSlot(slot, FALSE);
	}
	updateCursorKeys(TRUE);
}

/// PC-98 조이스틱 포트 1의 상태를 반환한다 (0 비트가 눌림).
REG8 joymng_getstat(void) {

	UINT8	stat = 0xff;

	if (!isPadActive()) {
		return stat;
	}
	for (int slot = 0; slot < JOYMNG_SLOTS; slot++) {
		if ((s_slotDown[slot]) && (s_slotAction[slot] >= JOYACT_UP) && (s_slotAction[slot] <= JOYACT_TRG2)) {
			stat &= (UINT8)~(1 << (s_slotAction[slot] - JOYACT_UP));
		}
	}
	for (int stickIndex = 0; stickIndex < 2; stickIndex++) {
		if (np2oscfg.PADSTICK[stickIndex] == JOYSTICK_JOY) {
			stat &= (UINT8)~readStickDirection(stickIndex);
		}
	}
	return stat;
}

/// 스틱 축 값을 1ms당 마우스 이동 속도(카운트)로 변환한다.
static float calcStickMouseSpeed(int axisValue) {

	float	ratio;
	int		speedSetting;

	if ((axisValue > -MOUSE_DEADZONE) && (axisValue < MOUSE_DEADZONE)) {
		return 0.0f;
	}
	ratio = (float)((axisValue < 0) ? (-axisValue - MOUSE_DEADZONE) : (axisValue - MOUSE_DEADZONE))
			/ (float)(32768 - MOUSE_DEADZONE);
	speedSetting = np2oscfg.PADMSPD;
	if (speedSetting < 1) {
		speedSetting = 1;
	} else if (speedSetting > JOYMNG_MSPDMAX) {
		speedSetting = JOYMNG_MSPDMAX;
	}
	ratio = ratio * ratio * 0.05f * (float)speedSetting;
	return (axisValue < 0) ? -ratio : ratio;
}

/// 마우스 에뮬레이션용 아날로그 스틱 이동량 및 버튼 상태를 반환한다.
UINT8 joymng_getmouse(SINT16 *x, SINT16 *y) {

	UINT8	buttons = 0xff;
	UINT32	now;
	UINT32	elapsed;
	int		deltaX;
	int		deltaY;

	*x = 0;
	*y = 0;
	now = GETTICK();
	elapsed = now - s_mouseTick;
	s_mouseTick = now;
	if (!isPadActive()) {
		s_mouseAccumX = 0.0f;
		s_mouseAccumY = 0.0f;
		return buttons;
	}
	if (elapsed > 50) {
		elapsed = 50;
	}
	for (int stickIndex = 0; stickIndex < 2; stickIndex++) {
		if (np2oscfg.PADSTICK[stickIndex] == JOYSTICK_MOUSE) {
			s_mouseAccumX += calcStickMouseSpeed(macjoy_getaxis((stickIndex * 2) + 0)) * (float)elapsed;
			s_mouseAccumY += calcStickMouseSpeed(macjoy_getaxis((stickIndex * 2) + 1)) * (float)elapsed;
		}
	}
	deltaX = (int)s_mouseAccumX;
	deltaY = (int)s_mouseAccumY;
	s_mouseAccumX -= (float)deltaX;
	s_mouseAccumY -= (float)deltaY;
	*x = (SINT16)deltaX;
	*y = (SINT16)deltaY;

	for (int slot = 0; slot < JOYMNG_SLOTS; slot++) {
		if (s_slotDown[slot]) {
			if (s_slotAction[slot] == JOYACT_MOUSEL) {
				buttons &= (UINT8)~0x80;
			} else if (s_slotAction[slot] == JOYACT_MOUSER) {
				buttons &= (UINT8)~0x20;
			}
		}
	}
	return buttons;
}

/// 현재 활성 게임패드의 이름을 반환한다.
const char *joymng_padname(void) {

	return macjoy_name();
}

/// 설정 화면 등에서 버튼 입력 감지를 위한 콜백 훅을 등록한다.
void joymng_setpresshook(void (*hook)(int slot)) {

	s_pressHook = hook;
}

/// 모달 대화상자 표시 중 게임패드 입력을 일시 중지하거나 재개한다.
void joymng_setpaused(BOOL paused) {

	s_paused = paused ? TRUE : FALSE;
	if (s_paused) {
		joymng_releaseall();
	}
}

#else	/* !__LIBRETRO__ && !NP2_MACOS_NATIVE */

#if defined(SUPPORT_JOYSTICK)

#include <np2.h>

#include <joymng.h>

static struct {
	void *hdl;
	BOOL inited;

	joymng_devinfo_t **devlist;

	UINT8 pad1btn[NELEMENTS(np2oscfg.JOY1BTN)];
	REG8 flag;
} joyinfo = {
	NULL,
	FALSE,

	NULL,

	{ 0, },
	0xff,
};

typedef struct {
	SINT16	axis[JOY_NAXIS];
	UINT8	button[JOY_NBUTTON];
} JOYINFO_T;

static joymng_devinfo_t **joydrv_initialize(void);
static void joydrv_terminate(void);
static void *joydrv_open(const char *dev);
static void joydrv_close(void *hdl);
static BRESULT joydrv_getstat(void *hdl, JOYINFO_T *ji);

void
joymng_initialize(void)
{
	int i;

	if (!joyinfo.inited) {
		joyinfo.devlist = joydrv_initialize();
		if (joyinfo.devlist == NULL) {
			np2oscfg.JOYPAD1 |= 2;
		}
		joyinfo.inited = TRUE;
	}

	if (joyinfo.hdl) {
		joydrv_close(joyinfo.hdl);
		joyinfo.hdl = NULL;
	}
	if (np2oscfg.JOYPAD1 == 1) {
		joyinfo.hdl = joydrv_open(np2oscfg.JOYDEV[0]);
		if (joyinfo.hdl == NULL) {
			np2oscfg.JOYPAD1 |= 2;
		}
	}

	for (i = 0; i < JOY_NBUTTON; i++) {
		joyinfo.pad1btn[i] = 0xff ^ ((np2oscfg.JOY1BTN[i] & 3) << ((np2oscfg.JOY1BTN[i] & 4) ? 4 : 6));
	}
}

void
joymng_deinitialize(void)
{

	if (joyinfo.hdl) {
		joydrv_close(joyinfo.hdl);
		joyinfo.hdl = NULL;
	}
	if (joyinfo.devlist) {
		_MFREE(joyinfo.devlist);
		joyinfo.devlist = NULL;
	}
	joydrv_terminate();
	joyinfo.inited = FALSE;
	np2oscfg.JOYPAD1 &= 1;
}

joymng_devinfo_t **
joymng_get_devinfo_list(void)
{

	return joyinfo.devlist;
}

void
joymng_sync(void)
{

	np2oscfg.JOYPAD1 &= 0x7f;
	joyinfo.flag = 0xff;
}

REG8
joymng_getstat(void)
{
	JOYINFO_T ji;
	int i;

	joyavailable = 0;
	if ((np2oscfg.JOYPAD1 == 1) && joyinfo.hdl) {
		if (joydrv_getstat(joyinfo.hdl, &ji) == SUCCESS) {
			joyavailable = 1;
			np2oscfg.JOYPAD1 |= 0x80;
			joyinfo.flag = 0xff;

			/* X */
			if (ji.axis[0] > 0x4000) {
				joyinfo.flag &= ~JOY_RIGHT_BIT;
			} else if (ji.axis[0] < -0x4000) {
				joyinfo.flag &= ~JOY_LEFT_BIT;
			}

			/* Y */
			if (ji.axis[1] > 0x4000) {
				joyinfo.flag &= ~JOY_DOWN_BIT;
			} else if (ji.axis[1] < -0x4000) {
				joyinfo.flag &= ~JOY_UP_BIT;
			}

			/* button */
			for (i = 0; i < JOY_NBUTTON; ++i) {
				if (ji.button[i]) {
					joyinfo.flag &= joyinfo.pad1btn[i];
				}
			}
		}
	}

	return joyinfo.flag;
}

REG8 joymng_available(void) {
	return(joyavailable);
}

#if defined(USE_SDL_JOYSTICK)

#include <SDL.h>
#include <SDL_joystick.h>

typedef struct {
	joymng_devinfo_t	dev;
	SDL_Joystick		*joyhdl;
} joydrv_sdl_hdl_t;

static joymng_devinfo_t **
joydrv_initialize(void)
{
	char str[32];
	joydrv_sdl_hdl_t *shdl;
	joymng_devinfo_t **devlist = NULL;
	size_t allocsize;
	int ndrv = 0;
	int rv;
	int i, n;

	rv = SDL_InitSubSystem(SDL_INIT_JOYSTICK);
	if (rv < 0) {
		return NULL;
	}

	ndrv = SDL_NumJoysticks();
	if (ndrv <= 0) {
		goto sdl_err;
	}

	allocsize = sizeof(joymng_devinfo_t *) * (ndrv + 1);
	devlist = _MALLOC(allocsize, "joy device list");
	if (devlist == NULL) {
		goto sdl_err;
	}
	memset(devlist, 0, allocsize);

	for (n = 0, i = 0; i < ndrv; ++i) {
		snprintf(str, sizeof(str), "%d", i);
		devlist[n] = joydrv_open(str);
		if (devlist[n] == NULL) {
			continue;
		}
		shdl = (joydrv_sdl_hdl_t *)devlist[n];
		SDL_JoystickClose(shdl->joyhdl);
		shdl->joyhdl = NULL;
		n++;
	}
	devlist[n] = NULL;

	return devlist;

sdl_err:
	if (devlist) {
		for (i = 0; i < ndrv; ++i) {
			if (devlist[i]) {
				joydrv_close(devlist[i]);
			}
		}
		_MFREE(devlist);
	}

	SDL_QuitSubSystem(SDL_INIT_JOYSTICK);

	return NULL;
}

static void
joydrv_terminate(void)
{

	SDL_QuitSubSystem(SDL_INIT_JOYSTICK);
}

static void *
joydrv_open(const char *dvname)
{
	joydrv_sdl_hdl_t *shdl = NULL;
	joymng_devinfo_t *dev;
	SDL_Joystick *joy = NULL;
	char *endptr;
	size_t allocsize;
	long lval;
	int drv;
	int ndrv;
	int naxis;
	int nbutton;
	int i;

	if (dvname == NULL) {
		goto sdl_err;
	}

	errno = 0;
	lval = strtol(dvname, &endptr, 10);
	if (dvname[0] == '\0' || *endptr != '\0') {
		goto sdl_err;
	}
	if (errno == ERANGE && (lval == LONG_MAX || lval == LONG_MIN)) {
		goto sdl_err;
	}
	if (lval < 0 || lval > INT_MAX) {
		goto sdl_err;
	}
	drv = (int)lval;

	ndrv = SDL_NumJoysticks();
	if (ndrv <= 0 || drv >= ndrv) {
		goto sdl_err;
	}

	joy = SDL_JoystickOpen(drv);
	if (joy == NULL) {
		goto sdl_err;
	}

	naxis = SDL_JoystickNumAxes(joy);
	if (naxis < 2 || naxis >= 255) {
		goto sdl_err;
	}
	nbutton = SDL_JoystickNumButtons(joy);
	if (nbutton < 2 || nbutton >= 255) {
		goto sdl_err;
	}

	allocsize = sizeof(joydrv_sdl_hdl_t);
	shdl = _MALLOC(allocsize, "SDL joystick handle");
	if (shdl == NULL) {
		goto sdl_err;
	}
	memset(shdl, 0, allocsize);

	shdl->joyhdl = joy;

	dev = &shdl->dev;
	dev->devindex = drv;
#if USE_SDL >= 2
	dev->devname = strdup(SDL_JoystickName(joy));
#else
	dev->devname = strdup(SDL_JoystickName(drv));
#endif
	dev->naxis = naxis;
	for (i = 0; i < JOY_NAXIS; ++i) {
		if (np2oscfg.JOYAXISMAP[0][i] < naxis) {
			dev->axis[i] = np2oscfg.JOYAXISMAP[0][i];
		} else {
			dev->axis[i] = JOY_AXIS_INVALID;
		}
	}
	dev->nbutton = nbutton;
	for (i = 0; i < JOY_NBUTTON; ++i) {
		if (np2oscfg.JOYBTNMAP[0][i] < nbutton) {
			dev->button[i] = np2oscfg.JOYBTNMAP[0][i];
		} else {
			dev->button[i] = JOY_BUTTON_INVALID;
		}
	}

	return shdl;

sdl_err:
	if (shdl) {
		if (shdl->dev.devname) {
			free(shdl->dev.devname);
			shdl->dev.devname = NULL;
		}
		_MFREE(shdl);
	}
	if (joy) {
		SDL_JoystickClose(joy);
	}
	return NULL;
}

static void
joydrv_close(void *hdl)
{
	joydrv_sdl_hdl_t *shdl = (joydrv_sdl_hdl_t *)hdl;
	joymng_devinfo_t *dev = &shdl->dev;
	SDL_Joystick *joy = shdl->joyhdl;

	if (joy) {
		SDL_JoystickClose(joy);
	}
	if (dev->devname) {
		free(dev->devname);
		dev->devname = NULL;
	}
	_MFREE(shdl);
}

static BRESULT
joydrv_getstat(void *hdl, JOYINFO_T *ji)
{
	joydrv_sdl_hdl_t *shdl = (joydrv_sdl_hdl_t *)hdl;
	joymng_devinfo_t *dev = &shdl->dev;
	SDL_Joystick *joy = shdl->joyhdl;
	int i;

	SDL_JoystickUpdate();

	for (i = 0; i < JOY_NAXIS; ++i) {
		ji->axis[i] = (dev->axis[i] == JOY_AXIS_INVALID) ? 0 :
		    SDL_JoystickGetAxis(joy, dev->axis[i]);
	}
	for (i = 0; i < JOY_NBUTTON; ++i) {
		ji->button[i] = (dev->button[i] == JOY_BUTTON_INVALID) ? 0 :
		    SDL_JoystickGetButton(joy, dev->button[i]);
	}

	return SUCCESS;
}
#endif	/* USE_SDL_JOYSTICK */

#endif	/* SUPPORT_JOYSTICK */

#endif	/* __LIBRETRO__ */

