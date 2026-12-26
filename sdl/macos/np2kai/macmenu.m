/**
 * @file	macmenu.m
 * @brief	macOS 네이티브 상단 메뉴 바, 동적 서브메뉴(Disk/MIDI) 및 컨텍스트 메뉴 구현
 */

#include <compiler.h>
#include <pccore.h>
#include <io/iocore.h>
#include <io/serial.h>
#include <cbus/mpu98ii.h>
#if defined(SUPPORT_SMPU98)
#include <cbus/smpu98.h>
#endif
#if defined(SUPPORT_PC9861K)
#include <cbus/pc9861k.h>
#endif
#include <diskimage/fddfile.h>
#include <fdd/diskdrv.h>
#include <fdd/sxsi.h>
#include <font/font.h>
#include <keystat.h>
#include <nevent.h>
#include <sound/beep.h>
#include <sound/sound.h>
#include <sound/s98.h>
#include <vram/scrndraw.h>
#if defined(SUPPORT_VIDEOFILTER)
#include <vram/videofilter.h>
#endif
#include <np2.h>
#include <kbdmng.h>
#include <kbtrans.h>
#include <mousemng.h>
#include <scrnmng.h>
#include <soundmng.h>
#include <sysmng.h>
#include <taskmng.h>
#include <timing.h>

#define MICON_USER 0
#include "sysmenu.res"

#import <Cocoa/Cocoa.h>

#import "maccaldlg.h"
#import "maccfgdlg.h"
#import "macfilesel.h"
#import "macmenu.h"
#import "macmidi.h"
#import "macmodal.h"
#import "macsc55.h"
#import "macpaddlg.h"
#import "macscrdlg.h"
#import "macsnddlg.h"
#import "mactask.h"
#import "macwabdlg.h"
#import "newdiskdlg.h"

/// `sdl/sysmenu.res` 에 없는 macOS 전용 메뉴 명령 ID (`0x1000` 이후 대역).
enum {
	MID_MAC_QUIT			= 0x1000,
	MID_MAC_WINX1,
	MID_MAC_WINX2,
	MID_MAC_SCANLINE,
	MID_MAC_SCANLINE_25,
	MID_MAC_SCANLINE_50,
	MID_MAC_SCANLINE_75,
	MID_MAC_SMOOTH,
	MID_MAC_MOUSE_CAPTURE,
	MID_MAC_MOUSE_RAW,
	MID_MAC_MOUSE_SLOW,
	MID_MAC_MOUSE_SPD_300,
	MID_MAC_MOUSE_SPD_200,
	MID_MAC_MOUSE_SPD_150,
	MID_MAC_MOUSE_SPD_100,
	MID_MAC_MOUSE_SPD_75,
	MID_MAC_MOUSE_SPD_50,
	MID_MAC_MOUSE_SPD_33,
	MID_MAC_KBD_LAYOUT,
	MID_MAC_PAD_OPT,
	MID_MAC_F12_MOUSE,
	MID_MAC_F12_COPY,
	MID_MAC_F12_STOP,
	MID_MAC_F12_KPEQUALS,
	MID_MAC_F12_KPCOMMA,
	MID_MAC_MIDI_OFF,
	MID_MAC_MIDI_DLS,
	MID_MAC_MIDI_SC55,
	MID_MAC_MIDI_SC55_ROM,
	MID_MAC_MIDI_SC55_VOLUME,
	MID_MAC_MIDI_APPLY,
	MID_MAC_IDE4OPEN,
	MID_MAC_IDE4EJECT,
#if defined(SUPPORT_IDEIO)
	MID_MAC_IDE_BIOS,
	MID_MAC_AUTO_IDE_BIOS,
#endif
	MID_MAC_MIDI_CORE_BASE	= 0x1100
};

enum {
	MACMENU_QUEUE_CAPACITY = 64
};

static MACMENUID	s_commandQueue[MACMENU_QUEUE_CAPACITY];
static int			s_queueHead = 0;
static int			s_queueTail = 0;

/// 커맨드 ID를 에뮬레이션 루프에서 실행할 큐에 삽입한다.
static void enqueueCommand(MACMENUID menuIdentifier) {
	int nextTail;

	if (menuIdentifier == MACMENU_NONE) {
		return;
	}
	nextTail = (s_queueTail + 1) % MACMENU_QUEUE_CAPACITY;
	if (nextTail != s_queueHead) {
		s_commandQueue[s_queueTail] = menuIdentifier;
		s_queueTail = nextTail;
	}
}

/// 마우스 속도 메뉴 항목과 백분율 배율 매핑 엔트리.
typedef struct {
	MACMENUID	menuId;
	const char	*title;
	UINT16		speedPercent;
} NP2MouseSpeedMenuEntry;

static const NP2MouseSpeedMenuEntry s_mouseSpeedEntries[] = {
	{ MID_MAC_MOUSE_SPD_300,	"x3.0",		300 },
	{ MID_MAC_MOUSE_SPD_200,	"x2.0",		200 },
	{ MID_MAC_MOUSE_SPD_150,	"x1.5",		150 },
	{ MID_MAC_MOUSE_SPD_100,	"x1.0",		100 },
	{ MID_MAC_MOUSE_SPD_75,		"x0.75",	75 },
	{ MID_MAC_MOUSE_SPD_50,		"x0.5",		50 },
	{ MID_MAC_MOUSE_SPD_33,		"x0.33",	33 }
};

/// `np2oscfg.MOUSESPD` 가 지원 목록에 없으면 기본값 `100` 으로 정규화해 반환한다.
///
/// - Returns: 지원 목록에 포함된 마우스 속도 백분율.
static UINT16 normalizedMouseSpeed(void) {

	return mactask_normalize_mousespeed(np2oscfg.MOUSESPD);
}

/// 사운드 보드 메뉴 항목과 `SOUNDID` 매핑 엔트리.
typedef struct {
	MACMENUID	menuId;
	const char	*title;
	SOUNDID		soundId;
} NP2SoundBoardMenuEntry;

static const NP2SoundBoardMenuEntry s_soundBoardEntries[] = {
	{ MID_NOSOUND,			"Disable Boards",					SOUNDID_NONE },
	{ MID_PC9801_14,		"PC-9801-14",						SOUNDID_PC_9801_14 },
	{ MID_PC9801_26K,		"PC-9801-26K",						SOUNDID_PC_9801_26K },
	{ MID_PC9801_86,		"PC-9801-86",						SOUNDID_PC_9801_86 },
	{ MID_PC9801_26_86,		"PC-9801-26K + 86",					SOUNDID_PC_9801_86_26K },
	{ MID_PC9801_86_CB,		"PC-9801-86 + Chibi-oto",			SOUNDID_PC_9801_86_ADPCM },
	{ MID_PC9801_118,		"PC-9801-118",						SOUNDID_PC_9801_118 },
	{ MID_PC9801_86_MX,		"PC-9801-86 + Mate-X PCM",			SOUNDID_PC_9801_86_WSS },
	{ MID_PC9801_86_118,	"PC-9801-86 + 118",					SOUNDID_PC_9801_86_118 },
	{ MID_PC9801_MX,		"Mate-X PCM (B460)",				SOUNDID_MATE_X_PCM },
	{ MID_SPEAKBOARD,		"Speak Board",						SOUNDID_SPEAKBOARD },
	{ MID_SPEAKBOARD86,		"PC-9801-86 + Speak Board",			SOUNDID_86_SPEAKBOARD },
	{ MID_SPARKBOARD,		"Spark Board",						SOUNDID_SPARKBOARD },
	{ MID_SOUNDORCHESTRA,	"Sound Orchestra",					SOUNDID_SOUNDORCHESTRA },
	{ MID_SOUNDORCHESTRAV,	"Sound Orchestra-V",				SOUNDID_SOUNDORCHESTRAV },
	{ MID_LITTLEORCHESTRAL,	"Little Orchestra L",				SOUNDID_LITTLEORCHESTRAL },
	{ MID_MMORCHESTRA,		"Multimedia Orchestra",				SOUNDID_MULTIMEDIAORCHESTRA },
#if defined(SUPPORT_SOUND_SB16)
	{ MID_SB16,				"Sound Blaster 16",					SOUNDID_SB16 },
	{ MID_86_SB16,			"PC-9801-86 + SB16",				SOUNDID_PC_9801_86_SB16 },
	{ MID_MX_SB16,			"Mate-X PCM + SB16",				SOUNDID_WSS_SB16 },
	{ MID_118_SB16,			"PC-9801-118 + SB16",				SOUNDID_PC_9801_118_SB16 },
	{ MID_86MXSB16,			"PC-9801-86 + Mate-X PCM + SB16",	SOUNDID_PC_9801_86_WSS_SB16 },
	{ MID_86118SB16,		"PC-9801-86 + 118 + SB16",			SOUNDID_PC_9801_86_118_SB16 },
#endif
	{ MID_AMD98,			"AMD-98",							SOUNDID_AMD98 },
	{ MID_WAVESTAR,			"WaveStar",							SOUNDID_WAVESTAR },
#if defined(SUPPORT_PX)
	{ MID_PX1,				"Otomi-chan",						SOUNDID_PX1 },
	{ MID_PX2,				"Otomi-chan + 86",					SOUNDID_PX2 },
#endif
};

/// 확장 메모리 크기 메뉴 항목 매핑 엔트리.
typedef struct {
	MACMENUID	menuId;
	const char	*title;
	UINT16		extMemMB;
} NP2MemoryMenuEntry;

static const NP2MemoryMenuEntry s_memoryEntries[] = {
	{ MID_MEM640,	"640 KB",	0 },
	{ MID_MEM16,	"1.6 MB",	1 },
	{ MID_MEM36,	"3.6 MB",	3 },
	{ MID_MEM76,	"7.6 MB",	7 },
	{ MID_MEM96,	"9.6 MB",	9 },
	{ MID_MEM136,	"13.6 MB",	13 },
	{ MID_MEM166,	"16.6 MB",	16 },
	{ MID_MEM326,	"32.6 MB",	32 },
	{ MID_MEM646,	"64.6 MB",	64 },
	{ MID_MEM1206,	"120.6 MB",	120 },
	{ MID_MEM2306,	"230.6 MB",	230 },
#if defined(SUPPORT_LARGE_MEMORY)
	{ MID_MEM5126,	"512.6 MB",	512 },
	{ MID_MEM10246,	"1024.6 MB", 1024 },
#endif
};

/// 키 전송 단축 항목 매핑 엔트리.
typedef struct {
	MACMENUID	menuId;
	const char	*title;
	UINT8		keyCode;
} NP2SendKeyMenuEntry;

static const NP2SendKeyMenuEntry s_sendKeyEntries[] = {
	{ MID_KEY_COPY,		"Send COPY",		0x61 },
	{ MID_KEY_KANA,		"Send KANA",		0x72 },
	{ MID_KEY_YEN,		"Send Yen (¥)",		0x0d },
	{ MID_KEY_SYEN,		"Send Pipe (|)",	0x0d },	/* 특수 키 전송 시프트는 아래 실행부에서 처리 */
	{ MID_KEY_AT,		"Send @",			0x1a },
	{ MID_KEY_SAT,		"Send Backquote",	0x1a },
	{ MID_KEY_UB,		"Send Underscore",	0x33 },
	{ MID_KEY_KPEQUALS,	"Send Keypad =",	0x4d },
	{ MID_KEY_KPCOMMA,	"Send Keypad ,",	0x4f },
};

/// FDD 슬롯별 Open/Eject 메뉴 ID 매핑.
typedef struct {
	REG8		driveNumber;
	MACMENUID	openId;
	MACMENUID	ejectId;
} NP2FddMenuEntry;

static const NP2FddMenuEntry s_fddMenuEntries[] = {
	{ 0, MID_FDD1OPEN, MID_FDD1EJECT },
	{ 1, MID_FDD2OPEN, MID_FDD2EJECT },
	{ 2, MID_FDD3OPEN, MID_FDD3EJECT },
	{ 3, MID_FDD4OPEN, MID_FDD4EJECT },
};

/// SXSI(IDE/SASI/SCSI) 슬롯별 Open/Eject 메뉴 ID 매핑.
typedef struct {
	REG8		driveNumber;
	MACMENUID	openId;
	MACMENUID	ejectId;
} NP2SxsiMenuEntry;

static const NP2SxsiMenuEntry s_sxsiMenuEntries[] = {
#if defined(SUPPORT_IDEIO)
	{ 0x00, MID_IDE1OPEN,		MID_IDE1EJECT },
	{ 0x01, MID_IDE2OPEN,		MID_IDE2EJECT },
	{ 0x02, MID_IDECDOPEN,		MID_IDECDEJECT },
	{ 0x03, MID_MAC_IDE4OPEN,	MID_MAC_IDE4EJECT },
#else
	{ 0x00, MID_SASI1OPEN,		MID_SASI1EJECT },
	{ 0x01, MID_SASI2OPEN,		MID_SASI2EJECT },
#endif
#if defined(SUPPORT_SCSI)
	{ 0x20, MID_SCSI0OPEN,		MID_SCSI0EJECT },
	{ 0x21, MID_SCSI1OPEN,		MID_SCSI1EJECT },
	{ 0x22, MID_SCSI2OPEN,		MID_SCSI2EJECT },
	{ 0x23, MID_SCSI3OPEN,		MID_SCSI3EJECT },
#endif
};

/// macOS `NSMenu` 타깃, 동적 서브메뉴 갱신 및 상태 표시를 담당하는 컨트롤러.
@interface NP2MenuController : NSObject <NSMenuItemValidation, NSMenuDelegate> {
@private
	NSMenu	*_diskMenu;
	NSMenu	*_midiMenu;
	NSMenu	*_fddMenus[MAX_FDDFILE];
	NSMenuItem *_fddTopItems[MAX_FDDFILE];
	NSMenu	*_ideMenus[4];
	NSMenuItem *_ideTopItems[4];
#if defined(SUPPORT_SCSI)
	NSMenu	*_scsiMenus[4];
	NSMenuItem *_scsiTopItems[4];
#endif
	NSMenuItem *_statTopItem;
	BOOL	_pausedForMenu;
}

@property (nonatomic, strong) NSMenu *diskMenu;
@property (nonatomic, strong) NSMenu *midiMenu;
@property (nonatomic, strong) NSMenuItem *statTopItem;

- (void)setFddTopItem:(NSMenuItem *)item submenu:(NSMenu *)submenu atIndex:(NSInteger)index;
- (void)setIdeTopItem:(NSMenuItem *)item submenu:(NSMenu *)submenu atIndex:(NSInteger)index;
#if defined(SUPPORT_SCSI)
- (void)setScsiTopItem:(NSMenuItem *)item submenu:(NSMenu *)submenu atIndex:(NSInteger)index;
#endif
- (void)onMenuItem:(NSMenuItem *)sender;

@end

static NP2MenuController *s_menuController = nil;

/// 체크박스/라디오 상태 표시가 메뉴 항목과 일치하는지 판정한다.
static BOOL isMenuItemChecked(MACMENUID menuIdentifier) {
	switch (menuIdentifier) {
		case MID_WINDOW:		return (scrnmng_isfullscreen() == 0);
		case MID_FULLSCREEN:	return (scrnmng_isfullscreen() != 0);
		case MID_MAC_WINX1:		return (scrnmng_getwinscale() == 1);
		case MID_MAC_WINX2:		return (scrnmng_getwinscale() == 2);
		case MID_DISPSYNC:		return (np2cfg.DISPSYNC != 0);
		case MID_RASTER:		return (np2cfg.RASTER != 0);
		case MID_NOWAIT:		return (np2oscfg.NOWAIT != 0);
		case MID_AUTOFPS:		return (np2oscfg.DRAW_SKIP == 0);
		case MID_60FPS:			return (np2oscfg.DRAW_SKIP == 1);
		case MID_30FPS:			return (np2oscfg.DRAW_SKIP == 2);
		case MID_20FPS:			return (np2oscfg.DRAW_SKIP == 3);
		case MID_15FPS:			return (np2oscfg.DRAW_SKIP == 4);
		case MID_MAC_SCANLINE:		return (np2oscfg.SCANLINE != 0);
		case MID_MAC_SCANLINE_25:	return (np2oscfg.SCANLINE != 0) && (np2oscfg.SCANPCT <= 35);
		case MID_MAC_SCANLINE_50:	return (np2oscfg.SCANLINE != 0) && (np2oscfg.SCANPCT > 35) && (np2oscfg.SCANPCT < 65);
		case MID_MAC_SCANLINE_75:	return (np2oscfg.SCANLINE != 0) && (np2oscfg.SCANPCT >= 65);
		case MID_MAC_SMOOTH:		return (np2oscfg.SMOOTH != 0);
#if defined(SUPPORT_VIDEOFILTER)
		case MID_VF1_ENABLE:	return (np2cfg.vf1_enable != 0);
		case MID_VF1_BMPONLY:	return (np2cfg.vf1_bmponly != 0);
		case MID_VF1_P0:		return (np2cfg.vf1_pno == 0);
		case MID_VF1_P1:		return (np2cfg.vf1_pno == 1);
		case MID_VF1_P2:		return (np2cfg.vf1_pno == 2);
#endif
		case MID_KEY:			return (np2cfg.KEY_MODE == 0);
		case MID_JOY1:			return (np2cfg.KEY_MODE == 1);
		case MID_JOY2:			return (np2cfg.KEY_MODE == 2);
		case MID_MOUSEKEY:		return (np2cfg.KEY_MODE == 3);
		case MID_XSHIFT:		return ((np2cfg.XSHIFT & 1) != 0);
		case MID_XCTRL:			return ((np2cfg.XSHIFT & 2) != 0);
		case MID_XGRPH:			return ((np2cfg.XSHIFT & 4) != 0);
		case MID_XROLL:			return (np2oscfg.xrollkey != 0);
		case MID_KEYREPEAT:		return (np2cfg.keyrepeat_enable != 0);
		case MID_KEYBOARD_106:	return (np2oscfg.KEYBOARD == KEY_KEY106);
		case MID_KEYBOARD_101:	return (np2oscfg.KEYBOARD == KEY_KEY101);
		case MID_MAC_F12_MOUSE:		return (np2oscfg.F12KEY == 0);
		case MID_MAC_F12_COPY:		return (np2oscfg.F12KEY == 1);
		case MID_MAC_F12_STOP:		return (np2oscfg.F12KEY == 2);
		case MID_MAC_F12_KPEQUALS:	return (np2oscfg.F12KEY == 3);
		case MID_MAC_F12_KPCOMMA:	return (np2oscfg.F12KEY == 4);
		case MID_BEEPOFF:		return (np2cfg.BEEP_VOL == 0);
		case MID_BEEPLOW:		return (np2cfg.BEEP_VOL == 1);
		case MID_BEEPMID:		return (np2cfg.BEEP_VOL == 2);
		case MID_BEEPHIGH:		return (np2cfg.BEEP_VOL == 3);
		case MID_PC9801_118_ROM: return (np2cfg.snd118rom != 0);
#if defined(SUPPORT_FMGEN)
		case MID_FMGEN:			return (np2cfg.usefmgen != 0);
#endif
		case MID_JASTSND:		return ((np2oscfg.jastsnd & 1) != 0);
		case MID_SEEKSND:		return (np2cfg.MOTOR != 0);
		case MID_MAC_MOUSE_CAPTURE:	return (mousemng_iscaptured() != 0);
		case MID_MAC_MOUSE_RAW:		return (np2oscfg.MOUSERAW != 0);
		case MID_MAC_MOUSE_SLOW:	return (np2cfg.slowmous != 0);
		case MID_MAC_KBD_LAYOUT:	return (np2oscfg.MACKBD != 0);
		case MID_S98LOGGING:	return (s98logging || S98_isopened()) ? YES : NO;
		case MID_HF_ENABLE:		return (hf_enable == 1);
		case MID_JOYX:			return ((np2cfg.BTN_MODE & 1) != 0);
		case MID_RAPID:			return ((np2cfg.BTN_RAPID & 1) != 0);
		case MID_MSRAPID:		return ((np2cfg.MOUSERAPID & 1) != 0);
		case MID_ITFWORK:		return (np2cfg.ITF_WORK != 0);
		case MID_FIXMMTIMER:	return (np2cfg.timerfix != 0);
		case MID_WINNTIDEFIX:	return (np2cfg.winntfix != 0);
		case MID_SKIP16MBMEMCHK:	return (np2cfg.memchkmx != 0);
#if defined(SUPPORT_FAST_MEMORYCHECK)
		case MID_FASTMEMCHK:	return (np2cfg.memcheckspeed > 1);
#endif
#if defined(SUPPORT_IDEIO)
		case MID_MAC_IDE_BIOS:		return (np2cfg.idebios != 0);
		case MID_MAC_AUTO_IDE_BIOS:	return (np2cfg.autoidebios != 0);
#endif
		default:
			break;
	}

	for (size_t index = 0; index < NELEMENTS(s_mouseSpeedEntries); index++) {
		if (s_mouseSpeedEntries[index].menuId == menuIdentifier) {
			return (normalizedMouseSpeed() == s_mouseSpeedEntries[index].speedPercent);
		}
	}

	for (size_t index = 0; index < NELEMENTS(s_soundBoardEntries); index++) {
		if (s_soundBoardEntries[index].menuId == menuIdentifier) {
			return (np2cfg.SOUND_SW == s_soundBoardEntries[index].soundId);
		}
	}
	for (size_t index = 0; index < NELEMENTS(s_memoryEntries); index++) {
		if (s_memoryEntries[index].menuId == menuIdentifier) {
			return (np2cfg.EXTMEM == s_memoryEntries[index].extMemMB);
		}
	}
	return NO;
}

/// 경로 문자열에서 파일명(basename)만 안전하게 추출한다.
static NSString *displayBasenameForPath(const OEMCHAR *path) {
	if ((path == NULL) || (path[0] == '\0')) {
		return nil;
	}
	NSString *fullPath = [NSString stringWithUTF8String:path];
	if (fullPath.length == 0) {
		return nil;
	}
	return [fullPath lastPathComponent];
}

@implementation NP2MenuController

@synthesize diskMenu = _diskMenu;
@synthesize midiMenu = _midiMenu;
@synthesize statTopItem = _statTopItem;

- (void)setFddTopItem:(NSMenuItem *)item submenu:(NSMenu *)submenu atIndex:(NSInteger)index {
	if ((index >= 0) && (index < MAX_FDDFILE)) {
		_fddTopItems[index] = item;
		_fddMenus[index] = submenu;
	}
}

- (void)setIdeTopItem:(NSMenuItem *)item submenu:(NSMenu *)submenu atIndex:(NSInteger)index {
	if ((index >= 0) && (index < 4)) {
		_ideTopItems[index] = item;
		_ideMenus[index] = submenu;
	}
}

#if defined(SUPPORT_SCSI)
- (void)setScsiTopItem:(NSMenuItem *)item submenu:(NSMenu *)submenu atIndex:(NSInteger)index {
	if ((index >= 0) && (index < 4)) {
		_scsiTopItems[index] = item;
		_scsiMenus[index] = submenu;
	}
}
#endif

/// 메뉴가 열리면 메인 루프와 함께 VM 이 멈추므로 소리도 멈춘다. 모달 창 안의 메뉴는 이미 멈춰 있어 무시한다.
- (void)menuTrackingDidBegin:(NSNotification *)notification {
	(void)notification;
	if (_pausedForMenu || macmodal_isactive()) {
		return;
	}
	_pausedForMenu = YES;
	soundmng_stop();
	macsc55_set_paused(TRUE);
}

- (void)menuTrackingDidEnd:(NSNotification *)notification {
	(void)notification;
	if (!_pausedForMenu) {
		return;
	}
	_pausedForMenu = NO;
	timing_reset();
	soundmng_play();
	macsc55_set_paused(FALSE);
}

- (void)onMenuItem:(NSMenuItem *)sender {
	NSInteger tag = [sender tag];
	if (tag == MID_MAC_MIDI_OFF) {
		macmidi_stage_selection(NP2_MIDI_OFF, NULL);
		enqueueCommand(MID_MAC_MIDI_APPLY);
		return;
	}
	if (tag == MID_MAC_MIDI_DLS) {
		macmidi_stage_selection(NP2_MIDI_APPLE_DLS, NULL);
		enqueueCommand(MID_MAC_MIDI_APPLY);
		return;
	}
	if (tag == MID_MAC_MIDI_SC55) {
		macmidi_stage_selection(NP2_MIDI_SC55, NULL);
		enqueueCommand(MID_MAC_MIDI_SC55);
		return;
	}
	if ((tag == MID_MAC_MIDI_SC55_ROM) || (tag == MID_MAC_MIDI_SC55_VOLUME)) {
		enqueueCommand((MACMENUID)tag);
		return;
	}
	if (tag >= MID_MAC_MIDI_CORE_BASE) {
		NSString *deviceName = [sender representedObject];
		const char *utf8Name = (deviceName != nil) ? [deviceName UTF8String] : NULL;
		macmidi_stage_selection(NP2_MIDI_COREMIDI, utf8Name);
		enqueueCommand(MID_MAC_MIDI_APPLY);
		return;
	}
	if ((tag > 0) && (tag <= 0xffff)) {
		enqueueCommand((MACMENUID)tag);
	}
}

/// FDD 또는 SXSI 서브메뉴의 제목과 Eject 활성 상태를 현재 마운트 상태에 맞춰 갱신한다.
- (void)refreshDiskSubmenu {
	for (REG8 drive = 0; drive < MAX_FDDFILE; drive++) {
		NSMenuItem *topItem = _fddTopItems[drive];
		NSMenu *submenu = _fddMenus[drive];
		if ((topItem == nil) || (submenu == nil)) {
			continue;
		}
		if ((drive == 2) && (!np2cfg.fddrive3)) {
			[topItem setHidden:YES];
			continue;
		}
		if ((drive == 3) && (!np2cfg.fddrive4)) {
			[topItem setHidden:YES];
			continue;
		}
		[topItem setHidden:NO];

		NSString *mountedName = fdd_diskready(drive) ? displayBasenameForPath(fdd_diskname(drive)) : nil;
		if (mountedName != nil) {
			[topItem setTitle:[NSString stringWithFormat:@"FDD%u: %@", (unsigned int)(drive + 1), mountedName]];
		} else {
			[topItem setTitle:[NSString stringWithFormat:@"FDD%u", (unsigned int)(drive + 1)]];
		}
	}

	for (UINT slot = 0; slot < 4; slot++) {
		NSMenuItem *topItem = _ideTopItems[slot];
		if (topItem == nil) {
			continue;
		}
#if defined(SUPPORT_IDEIO)
		UINT8 ideType = np2cfg.idetype[slot];
		if (ideType == SXSIDEV_NC) {
			[topItem setHidden:YES];
			continue;
		}
		[topItem setHidden:NO];
		NSString *roleLabel = (ideType == SXSIDEV_CDROM) ? @"CD-ROM" : @"HDD";
		const OEMCHAR *mountedPath = sxsi_getfilename((REG8)slot);
		NSString *mountedName = displayBasenameForPath(mountedPath);
		if (mountedName != nil) {
			[topItem setTitle:[NSString stringWithFormat:@"IDE #%u (%@): %@",
							   (unsigned int)(slot + 1), roleLabel, mountedName]];
		} else {
			[topItem setTitle:[NSString stringWithFormat:@"IDE #%u (%@)",
							   (unsigned int)(slot + 1), roleLabel]];
		}
#else
		if (slot >= 2) {
			[topItem setHidden:YES];
			continue;
		}
		[topItem setHidden:NO];
		const OEMCHAR *mountedPath = sxsi_getfilename((REG8)slot);
		NSString *mountedName = displayBasenameForPath(mountedPath);
		if (mountedName != nil) {
			[topItem setTitle:[NSString stringWithFormat:@"SASI%u: %@",
							   (unsigned int)(slot + 1), mountedName]];
		} else {
			[topItem setTitle:[NSString stringWithFormat:@"SASI%u",
							   (unsigned int)(slot + 1)]];
		}
#endif
	}

#if defined(SUPPORT_SCSI)
	for (UINT slot = 0; slot < 4; slot++) {
		NSMenuItem *topItem = _scsiTopItems[slot];
		if (topItem == nil) {
			continue;
		}
		const OEMCHAR *mountedPath = sxsi_getfilename((REG8)(0x20 + slot));
		NSString *mountedName = displayBasenameForPath(mountedPath);
		if (mountedName != nil) {
			[topItem setTitle:[NSString stringWithFormat:@"SCSI #%u: %@",
							   (unsigned int)slot, mountedName]];
		} else {
			[topItem setTitle:[NSString stringWithFormat:@"SCSI #%u",
							   (unsigned int)slot]];
		}
	}
#endif
}

/// CoreMIDI 출력 엔드포인트 목록과 현재 선택 상태를 MIDI Output 서브메뉴에 동적 반영한다.
- (void)refreshMidiSubmenu {
	if (_midiMenu == nil) {
		return;
	}
	[_midiMenu removeAllItems];

	NSMenuItem *offItem = [[NSMenuItem alloc] initWithTitle:@"Off"
													 action:@selector(onMenuItem:)
											  keyEquivalent:@""];
	[offItem setTarget:self];
	[offItem setTag:MID_MAC_MIDI_OFF];
	[offItem setState:(np2oscfg.MIDIMODE == NP2_MIDI_OFF) ? NSControlStateValueOn : NSControlStateValueOff];
	[_midiMenu addItem:offItem];

	NSMenuItem *dlsItem = [[NSMenuItem alloc] initWithTitle:@"Apple DLS Synth"
													 action:@selector(onMenuItem:)
											  keyEquivalent:@""];
	[dlsItem setTarget:self];
	[dlsItem setTag:MID_MAC_MIDI_DLS];
	[dlsItem setState:(np2oscfg.MIDIMODE == NP2_MIDI_APPLE_DLS) ? NSControlStateValueOn : NSControlStateValueOff];
	[_midiMenu addItem:dlsItem];

	[_midiMenu addItem:[NSMenuItem separatorItem]];

	NSMenuItem *sc55Item = [[NSMenuItem alloc] initWithTitle:@"SC-55"
													  action:@selector(onMenuItem:)
											   keyEquivalent:@""];
	[sc55Item setTarget:self];
	[sc55Item setTag:MID_MAC_MIDI_SC55];
	[sc55Item setState:(np2oscfg.MIDIMODE == NP2_MIDI_SC55) ? NSControlStateValueOn : NSControlStateValueOff];
	[_midiMenu addItem:sc55Item];

	NSMenuItem *sc55RomItem = [[NSMenuItem alloc] initWithTitle:@"Choose SC-55 ROM Folder…"
														 action:@selector(onMenuItem:)
												  keyEquivalent:@""];
	[sc55RomItem setTarget:self];
	[sc55RomItem setTag:MID_MAC_MIDI_SC55_ROM];
	[_midiMenu addItem:sc55RomItem];

	NSMenuItem *sc55VolumeItem = [[NSMenuItem alloc] initWithTitle:@"SC-55 Volume…"
															action:@selector(onMenuItem:)
													 keyEquivalent:@""];
	[sc55VolumeItem setTarget:self];
	[sc55VolumeItem setTag:MID_MAC_MIDI_SC55_VOLUME];
	[_midiMenu addItem:sc55VolumeItem];

	NSArray<NSString *> *destinations = macmidi_copy_destination_names();
	if (destinations.count > 0) {
		[_midiMenu addItem:[NSMenuItem separatorItem]];
		NSString *currentDevice = (np2oscfg.MIDIOUT[0] != '\0')
			? [NSString stringWithUTF8String:np2oscfg.MIDIOUT]
			: nil;

		for (NSUInteger index = 0; index < destinations.count; index++) {
			NSString *deviceName = destinations[index];
			NSMenuItem *deviceItem = [[NSMenuItem alloc] initWithTitle:deviceName
																action:@selector(onMenuItem:)
														 keyEquivalent:@""];
			[deviceItem setTarget:self];
			[deviceItem setTag:(NSInteger)(MID_MAC_MIDI_CORE_BASE + index)];
			[deviceItem setRepresentedObject:deviceName];
			BOOL isSelected = ((np2oscfg.MIDIMODE == NP2_MIDI_COREMIDI) &&
							   (currentDevice != nil) &&
							   [currentDevice isEqualToString:deviceName]);
			[deviceItem setState:(isSelected ? NSControlStateValueOn : NSControlStateValueOff)];
			[_midiMenu addItem:deviceItem];
		}
	}
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
	if (menu == _diskMenu) {
		[self refreshDiskSubmenu];
	} else if (menu == _midiMenu) {
		[self refreshMidiSubmenu];
	} else if (menu == [NSApp mainMenu]) {
		[_statTopItem setHidden:(np2cfg.statsave == 0)];
	}
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
	NSInteger tag = [menuItem tag];
	if (tag <= 0) {
		return YES;
	}

	if (tag == MID_MAC_MIDI_OFF) {
		[menuItem setState:(np2oscfg.MIDIMODE == NP2_MIDI_OFF) ? NSControlStateValueOn : NSControlStateValueOff];
		return YES;
	}
	if (tag == MID_MAC_MIDI_DLS) {
		[menuItem setState:(np2oscfg.MIDIMODE == NP2_MIDI_APPLE_DLS) ? NSControlStateValueOn : NSControlStateValueOff];
		return YES;
	}
	if (tag == MID_MAC_MIDI_SC55) {
		[menuItem setState:(np2oscfg.MIDIMODE == NP2_MIDI_SC55) ? NSControlStateValueOn : NSControlStateValueOff];
		return YES;
	}
	if (tag == MID_MAC_MIDI_SC55_ROM) {
		[menuItem setState:NSControlStateValueOff];
		return YES;
	}
	if (tag == MID_MAC_MIDI_SC55_VOLUME) {
		[menuItem setState:NSControlStateValueOff];
		return (np2oscfg.MIDIMODE == NP2_MIDI_SC55);
	}
	if (tag >= MID_MAC_MIDI_CORE_BASE) {
		NSString *deviceName = [menuItem representedObject];
		NSString *currentDevice = (np2oscfg.MIDIOUT[0] != '\0')
			? [NSString stringWithUTF8String:np2oscfg.MIDIOUT]
			: nil;
		BOOL isSelected = ((np2oscfg.MIDIMODE == NP2_MIDI_COREMIDI) &&
						   (deviceName != nil) &&
						   (currentDevice != nil) &&
						   [currentDevice isEqualToString:deviceName]);
		[menuItem setState:(isSelected ? NSControlStateValueOn : NSControlStateValueOff)];
		return YES;
	}

	MACMENUID menuIdentifier = (MACMENUID)tag;
	[menuItem setState:(isMenuItemChecked(menuIdentifier) ? NSControlStateValueOn : NSControlStateValueOff)];

	if ((menuIdentifier == MID_MAC_WINX1) || (menuIdentifier == MID_MAC_WINX2)) {
		return (scrnmng_isfullscreen() == 0);
	}
	if ((menuIdentifier == MID_MAC_SCANLINE) ||
		(menuIdentifier == MID_MAC_SCANLINE_25) ||
		(menuIdentifier == MID_MAC_SCANLINE_50) ||
		(menuIdentifier == MID_MAC_SCANLINE_75) ||
		(menuIdentifier == MID_MAC_SMOOTH)) {
		if (np2oscfg.SLANGON != 0) {
			return NO;
		}
	}
	if ((menuIdentifier == MID_MAC_SCANLINE_25) ||
		(menuIdentifier == MID_MAC_SCANLINE_50) ||
		(menuIdentifier == MID_MAC_SCANLINE_75)) {
		return (np2oscfg.SCANLINE != 0);
	}
#if defined(SUPPORT_IDEIO)
	if (menuIdentifier == MID_MAC_AUTO_IDE_BIOS) {
		return (np2cfg.idebios != 0);
	}
#endif

	for (size_t index = 0; index < NELEMENTS(s_fddMenuEntries); index++) {
		if (s_fddMenuEntries[index].ejectId == menuIdentifier) {
			return fdd_diskready(s_fddMenuEntries[index].driveNumber) ? YES : NO;
		}
	}
	for (size_t index = 0; index < NELEMENTS(s_sxsiMenuEntries); index++) {
		if (s_sxsiMenuEntries[index].ejectId == menuIdentifier) {
			const OEMCHAR *path = sxsi_getfilename(s_sxsiMenuEntries[index].driveNumber);
			return ((path != NULL) && (path[0] != '\0')) ? YES : NO;
		}
	}

	return YES;
}

@end

/// 커맨드 ID를 실행하는 `NSMenuItem`을 생성해 메뉴에 추가한다.
static NSMenuItem *addCommandItem(NSMenu *menu,
								  NSString *title,
								  MACMENUID menuIdentifier,
								  NSString *keyEquivalent,
								  NSEventModifierFlags modifierMask) {
	NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title
												  action:@selector(onMenuItem:)
										   keyEquivalent:(keyEquivalent != nil) ? keyEquivalent : @""];
	[item setTarget:s_menuController];
	[item setTag:(NSInteger)menuIdentifier];
	if ((keyEquivalent != nil) && (keyEquivalent.length > 0)) {
		[item setKeyEquivalentModifierMask:modifierMask];
	}
	[menu addItem:item];
	return item;
}

/// 제목과 하위 `NSMenu`를 연결해 부모 메뉴에 추가한다.
static NSMenuItem *addSubmenuItem(NSMenu *parentMenu, NSString *title, NSMenu *submenu) {
	NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
	[item setSubmenu:submenu];
	[parentMenu addItem:item];
	return item;
}

/// 1. 애플리케이션 메뉴(`Neko Project II kai`)를 생성한다.
static NSMenuItem *buildApplicationMenu(void) {
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Neko Project II kai" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Neko Project II kai"];

	addCommandItem(menu, @"About Neko Project II kai", MID_ABOUT, @"", 0);
	[menu addItem:[NSMenuItem separatorItem]];
	addCommandItem(menu, @"Settings…", MID_CONFIG, @",", NSEventModifierFlagCommand);
	[menu addItem:[NSMenuItem separatorItem]];

	NSMenu *servicesMenu = [[NSMenu alloc] initWithTitle:@"Services"];
	NSMenuItem *servicesItem = addSubmenuItem(menu, @"Services", servicesMenu);
	[NSApp setServicesMenu:servicesMenu];
	(void)servicesItem;

	[menu addItem:[NSMenuItem separatorItem]];
	NSMenuItem *hideItem = [[NSMenuItem alloc] initWithTitle:@"Hide Neko Project II kai"
													  action:@selector(hide:)
											   keyEquivalent:@"h"];
	[menu addItem:hideItem];
	NSMenuItem *hideOthersItem = [[NSMenuItem alloc] initWithTitle:@"Hide Others"
															action:@selector(hideOtherApplications:)
													 keyEquivalent:@"h"];
	[hideOthersItem setKeyEquivalentModifierMask:(NSEventModifierFlagCommand | NSEventModifierFlagOption)];
	[menu addItem:hideOthersItem];
	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""]];
	[menu addItem:[NSMenuItem separatorItem]];
	addCommandItem(menu, @"Quit Neko Project II kai", MID_MAC_QUIT, @"q", NSEventModifierFlagCommand);

	[rootItem setSubmenu:menu];
	return rootItem;
}

/// 2. Edit 메뉴 (모달 입력 필드의 표준 Cmd+Z/X/C/V/A 지원용).
static NSMenuItem *buildEditMenu(void) {
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Edit"];

	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Undo" action:NSSelectorFromString(@"undo:") keyEquivalent:@"z"]];
	NSMenuItem *redoItem = [[NSMenuItem alloc] initWithTitle:@"Redo"
													  action:NSSelectorFromString(@"redo:")
											   keyEquivalent:@"Z"];
	[redoItem setKeyEquivalentModifierMask:(NSEventModifierFlagCommand | NSEventModifierFlagShift)];
	[menu addItem:redoItem];
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"]];
	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"]];
	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"]];
	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Delete" action:@selector(delete:) keyEquivalent:@""]];
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"]];

	[rootItem setSubmenu:menu];
	return rootItem;
}

/// 3. Emulate 메뉴를 생성한다.
static NSMenuItem *buildEmulateMenu(void) {
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Emulate" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Emulate"];

	addCommandItem(menu, @"Reset", MID_RESET, @"", 0);
	[menu addItem:[NSMenuItem separatorItem]];
	addCommandItem(menu, @"Configure…", MID_CONFIG, @"", 0);
	addCommandItem(menu, @"New Disk…", MID_NEWDISK, @"n", NSEventModifierFlagCommand);
	addCommandItem(menu, @"Font…", MID_CHANGEFONT, @"", 0);
	[menu addItem:[NSMenuItem separatorItem]];
	addCommandItem(menu, @"Exit", MID_EXIT, @"", 0);

	[rootItem setSubmenu:menu];
	return rootItem;
}

/// 4. Stat 메뉴 (상태 저장/불러오기 10슬롯)를 생성한다.
static NSMenuItem *buildStatMenu(void) {
#if defined(SUPPORT_STATSAVE)
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Stat" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Stat"];

	for (int slot = 0; slot < 10; slot++) {
		addCommandItem(menu,
					   [NSString stringWithFormat:@"Save %d", slot],
					   (MACMENUID)(MID_SAVESTAT0 + slot),
					   @"",
					   0);
	}
	[menu addItem:[NSMenuItem separatorItem]];
	for (int slot = 0; slot < 10; slot++) {
		addCommandItem(menu,
					   [NSString stringWithFormat:@"Load %d", slot],
					   (MACMENUID)(MID_LOADSTAT0 + slot),
					   @"",
					   0);
	}

	[rootItem setSubmenu:menu];
	[s_menuController setStatTopItem:rootItem];
	return rootItem;
#else
	return nil;
#endif
}

/// 5. Disk 메뉴 (FDD1~4, SASI/IDE HDD & CD-ROM, SCSI)를 생성한다.
static NSMenuItem *buildDiskMenu(void) {
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Disk" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Disk"];
	[menu setDelegate:s_menuController];
	[s_menuController setDiskMenu:menu];

	for (size_t index = 0; index < NELEMENTS(s_fddMenuEntries); index++) {
		const NP2FddMenuEntry *entry = &s_fddMenuEntries[index];
		NSString *title = [NSString stringWithFormat:@"FDD%u", (unsigned int)(entry->driveNumber + 1)];
		NSMenu *sub = [[NSMenu alloc] initWithTitle:title];
		addCommandItem(sub, @"Open…", entry->openId, @"", 0);
		[sub addItem:[NSMenuItem separatorItem]];
		addCommandItem(sub, @"Eject", entry->ejectId, @"", 0);
		NSMenuItem *item = addSubmenuItem(menu, title, sub);
		[s_menuController setFddTopItem:item submenu:sub atIndex:(NSInteger)entry->driveNumber];
	}

	[menu addItem:[NSMenuItem separatorItem]];

	NSMenu *hddMenu = [[NSMenu alloc] initWithTitle:@"HardDisk"];
	addSubmenuItem(menu, @"HardDisk", hddMenu);

	for (size_t index = 0; index < NELEMENTS(s_sxsiMenuEntries); index++) {
		const NP2SxsiMenuEntry *entry = &s_sxsiMenuEntries[index];
		if (!(entry->driveNumber & 0x20)) {
			UINT slot = (UINT)(entry->driveNumber & 0x0f);
			NSString *title = [NSString stringWithFormat:@"IDE #%u", (unsigned int)(slot + 1)];
			NSMenu *sub = [[NSMenu alloc] initWithTitle:title];
			addCommandItem(sub, @"Open…", entry->openId, @"", 0);
			[sub addItem:[NSMenuItem separatorItem]];
			addCommandItem(sub, @"Remove", entry->ejectId, @"", 0);
			NSMenuItem *item = addSubmenuItem(hddMenu, title, sub);
			[s_menuController setIdeTopItem:item submenu:sub atIndex:(NSInteger)slot];
		}
#if defined(SUPPORT_SCSI)
		else {
			UINT slot = (UINT)(entry->driveNumber & 0x0f);
			if (slot == 0) {
				[hddMenu addItem:[NSMenuItem separatorItem]];
			}
			NSString *title = [NSString stringWithFormat:@"SCSI #%u", (unsigned int)slot];
			NSMenu *sub = [[NSMenu alloc] initWithTitle:title];
			addCommandItem(sub, @"Open…", entry->openId, @"", 0);
			[sub addItem:[NSMenuItem separatorItem]];
			addCommandItem(sub, @"Remove", entry->ejectId, @"", 0);
			NSMenuItem *item = addSubmenuItem(hddMenu, title, sub);
			[s_menuController setScsiTopItem:item submenu:sub atIndex:(NSInteger)slot];
		}
#endif
	}

#if defined(SUPPORT_IDEIO)
	[menu addItem:[NSMenuItem separatorItem]];
	addCommandItem(menu, @"Use IDE BIOS", MID_MAC_IDE_BIOS, @"", 0);
	addCommandItem(menu, @"Auto-disable IDE BIOS", MID_MAC_AUTO_IDE_BIOS, @"", 0);
#endif

	[rootItem setSubmenu:menu];
	return rootItem;
}

/// 6. Screen 메뉴를 생성한다.
static NSMenuItem *buildScreenMenu(void) {
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Screen" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Screen"];

	addCommandItem(menu, @"Window", MID_WINDOW, @"", 0);
	addCommandItem(menu, @"Full Screen", MID_FULLSCREEN, @"f", NSEventModifierFlagCommand);
	addCommandItem(menu, @"Size x1", MID_MAC_WINX1, @"1", NSEventModifierFlagCommand);
	addCommandItem(menu, @"Size x2", MID_MAC_WINX2, @"2", NSEventModifierFlagCommand);
	[menu addItem:[NSMenuItem separatorItem]];

	addCommandItem(menu, @"Disp Vsync", MID_DISPSYNC, @"", 0);
	addCommandItem(menu, @"Real Palettes", MID_RASTER, @"", 0);
	addCommandItem(menu, @"No Wait", MID_NOWAIT, @"", 0);
	addCommandItem(menu, @"Auto Frame", MID_AUTOFPS, @"", 0);
	addCommandItem(menu, @"Full Frame", MID_60FPS, @"", 0);
	addCommandItem(menu, @"1/2 Frame", MID_30FPS, @"", 0);
	addCommandItem(menu, @"1/3 Frame", MID_20FPS, @"", 0);
	addCommandItem(menu, @"1/4 Frame", MID_15FPS, @"", 0);
	[menu addItem:[NSMenuItem separatorItem]];

	addCommandItem(menu, @"Scanline", MID_MAC_SCANLINE, @"", 0);
	NSMenu *scanPctMenu = [[NSMenu alloc] initWithTitle:@"Scanline Intensity"];
	addCommandItem(scanPctMenu, @"25%", MID_MAC_SCANLINE_25, @"", 0);
	addCommandItem(scanPctMenu, @"50%", MID_MAC_SCANLINE_50, @"", 0);
	addCommandItem(scanPctMenu, @"75%", MID_MAC_SCANLINE_75, @"", 0);
	addSubmenuItem(menu, @"Scanline Intensity", scanPctMenu);
	addCommandItem(menu, @"Smooth Scaling", MID_MAC_SMOOTH, @"", 0);

#if defined(SUPPORT_VIDEOFILTER)
	[menu addItem:[NSMenuItem separatorItem]];
	NSMenu *vfMenu = [[NSMenu alloc] initWithTitle:@"Video Filter"];
	addCommandItem(vfMenu, @"Enable", MID_VF1_ENABLE, @"", 0);
	addCommandItem(vfMenu, @"BMP Save Only", MID_VF1_BMPONLY, @"", 0);
	[vfMenu addItem:[NSMenuItem separatorItem]];
	addCommandItem(vfMenu, @"Profile 0", MID_VF1_P0, @"", 0);
	addCommandItem(vfMenu, @"Profile 1", MID_VF1_P1, @"", 0);
	addCommandItem(vfMenu, @"Profile 2", MID_VF1_P2, @"", 0);
	addSubmenuItem(menu, @"Video Filter", vfMenu);
#endif

	[menu addItem:[NSMenuItem separatorItem]];
	addCommandItem(menu, @"Screen Option…", MID_SCREENOPT, @"", 0);
#if defined(SUPPORT_WAB) && defined(SUPPORT_CL_GD5430)
	addCommandItem(menu, @"Window Accelerator…", MID_WABOPT, @"", 0);
#endif

	[rootItem setSubmenu:menu];
	return rootItem;
}

/// 7. Device 메뉴 (Keyboard / Sound / Memory / Mouse / Gamepad / MIDI)를 생성한다.
static NSMenuItem *buildDeviceMenu(void) {
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Device" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Device"];

	/* Keyboard */
	NSMenu *kbdMenu = [[NSMenu alloc] initWithTitle:@"Keyboard"];
	addCommandItem(kbdMenu, @"Keyboard", MID_KEY, @"", 0);
	addCommandItem(kbdMenu, @"JoyKey-1", MID_JOY1, @"", 0);
	addCommandItem(kbdMenu, @"JoyKey-2", MID_JOY2, @"", 0);
	addCommandItem(kbdMenu, @"Mouse-Key", MID_MOUSEKEY, @"", 0);
	[kbdMenu addItem:[NSMenuItem separatorItem]];
	addCommandItem(kbdMenu, @"Mechanical SHIFT", MID_XSHIFT, @"", 0);
	addCommandItem(kbdMenu, @"Mechanical CTRL", MID_XCTRL, @"", 0);
	addCommandItem(kbdMenu, @"Mechanical GRPH", MID_XGRPH, @"", 0);
	addCommandItem(kbdMenu, @"Swap Roll Up/Down", MID_XROLL, @"", 0);
	addCommandItem(kbdMenu, @"Key Repeat", MID_KEYREPEAT, @"", 0);
	[kbdMenu addItem:[NSMenuItem separatorItem]];
	addCommandItem(kbdMenu, @"106 Japanese Keyboard", MID_KEYBOARD_106, @"", 0);
	addCommandItem(kbdMenu, @"101 English Keyboard", MID_KEYBOARD_101, @"", 0);
	[kbdMenu addItem:[NSMenuItem separatorItem]];

	NSMenu *f12Menu = [[NSMenu alloc] initWithTitle:@"F12 Key"];
	addCommandItem(f12Menu, @"Mouse", MID_MAC_F12_MOUSE, @"", 0);
	addCommandItem(f12Menu, @"Copy", MID_MAC_F12_COPY, @"", 0);
	addCommandItem(f12Menu, @"Stop", MID_MAC_F12_STOP, @"", 0);
	addCommandItem(f12Menu, @"Keypad =", MID_MAC_F12_KPEQUALS, @"", 0);
	addCommandItem(f12Menu, @"Keypad ,", MID_MAC_F12_KPCOMMA, @"", 0);
	addSubmenuItem(kbdMenu, @"F12 Key", f12Menu);

	NSMenu *sendKeyMenu = [[NSMenu alloc] initWithTitle:@"Send Key"];
	addCommandItem(sendKeyMenu, @"Ctrl+Alt+Del", MID_SNDCAD, @"", 0);
	[sendKeyMenu addItem:[NSMenuItem separatorItem]];
	for (size_t index = 0; index < NELEMENTS(s_sendKeyEntries); index++) {
		addCommandItem(sendKeyMenu,
					   [NSString stringWithUTF8String:s_sendKeyEntries[index].title],
					   s_sendKeyEntries[index].menuId,
					   @"",
					   0);
	}
	addSubmenuItem(kbdMenu, @"Send Key", sendKeyMenu);
	addSubmenuItem(menu, @"Keyboard", kbdMenu);

	/* Sound */
	NSMenu *soundMenu = [[NSMenu alloc] initWithTitle:@"Sound"];
	addCommandItem(soundMenu, @"Beep Off", MID_BEEPOFF, @"", 0);
	addCommandItem(soundMenu, @"Beep Low", MID_BEEPLOW, @"", 0);
	addCommandItem(soundMenu, @"Beep Mid", MID_BEEPMID, @"", 0);
	addCommandItem(soundMenu, @"Beep High", MID_BEEPHIGH, @"", 0);
	[soundMenu addItem:[NSMenuItem separatorItem]];

	NSMenu *boardsMenu = [[NSMenu alloc] initWithTitle:@"Sound Board"];
	for (size_t index = 0; index < NELEMENTS(s_soundBoardEntries); index++) {
		addCommandItem(boardsMenu,
					   [NSString stringWithUTF8String:s_soundBoardEntries[index].title],
					   s_soundBoardEntries[index].menuId,
					   @"",
					   0);
		if ((s_soundBoardEntries[index].menuId == MID_NOSOUND) ||
			(s_soundBoardEntries[index].menuId == MID_MMORCHESTRA) ||
			(s_soundBoardEntries[index].menuId == MID_WAVESTAR)) {
			[boardsMenu addItem:[NSMenuItem separatorItem]];
		}
	}
	addSubmenuItem(soundMenu, @"Sound Board", boardsMenu);
	[soundMenu addItem:[NSMenuItem separatorItem]];
	addCommandItem(soundMenu, @"Use PC-9801-118 ROM", MID_PC9801_118_ROM, @"", 0);
#if defined(SUPPORT_FMGEN)
	addCommandItem(soundMenu, @"Use FMGen", MID_FMGEN, @"", 0);
#endif
	addCommandItem(soundMenu, @"JastSound", MID_JASTSND, @"", 0);
	addCommandItem(soundMenu, @"Seek Sound", MID_SEEKSND, @"", 0);
	[soundMenu addItem:[NSMenuItem separatorItem]];
	addCommandItem(soundMenu, @"Sound Options…", MID_SNDOPT, @"", 0);
	addSubmenuItem(menu, @"Sound", soundMenu);

	/* Memory */
	NSMenu *memoryMenu = [[NSMenu alloc] initWithTitle:@"Memory"];
	for (size_t index = 0; index < NELEMENTS(s_memoryEntries); index++) {
		addCommandItem(memoryMenu,
					   [NSString stringWithUTF8String:s_memoryEntries[index].title],
					   s_memoryEntries[index].menuId,
					   @"",
					   0);
	}
	addSubmenuItem(menu, @"Memory", memoryMenu);

	/* Mouse */
	NSMenu *mouseMenu = [[NSMenu alloc] initWithTitle:@"Mouse"];
	addCommandItem(mouseMenu,
				   @"Mouse Capture",
				   MID_MAC_MOUSE_CAPTURE,
				   @"m",
				   (NSEventModifierFlagCommand | NSEventModifierFlagOption));
	[mouseMenu addItem:[NSMenuItem separatorItem]];
	addCommandItem(mouseMenu, @"Raw Input Mode", MID_MAC_MOUSE_RAW, @"", 0);
	addCommandItem(mouseMenu, @"Limit Max Mouse Speed", MID_MAC_MOUSE_SLOW, @"", 0);
	[mouseMenu addItem:[NSMenuItem separatorItem]];
	for (size_t index = 0; index < NELEMENTS(s_mouseSpeedEntries); index++) {
		addCommandItem(mouseMenu,
					   [NSString stringWithUTF8String:s_mouseSpeedEntries[index].title],
					   s_mouseSpeedEntries[index].menuId,
					   @"",
					   0);
	}
	addSubmenuItem(menu, @"Mouse", mouseMenu);

	[menu addItem:[NSMenuItem separatorItem]];
	addCommandItem(menu, @"Use Mac Keyboard Layout", MID_MAC_KBD_LAYOUT, @"", 0);
	addCommandItem(menu, @"Gamepad Option…", MID_MAC_PAD_OPT, @"", 0);

	/* MIDI */
	[menu addItem:[NSMenuItem separatorItem]];
	NSMenu *midiMenu = [[NSMenu alloc] initWithTitle:@"MIDI Output"];
	[midiMenu setDelegate:s_menuController];
	[s_menuController setMidiMenu:midiMenu];
	addSubmenuItem(menu, @"MIDI Output", midiMenu);
	addCommandItem(menu, @"MIDI Panic", MID_MIDIPANIC, @"", 0);

	[rootItem setSubmenu:menu];
	return rootItem;
}

/// 8. Other 메뉴를 생성한다.
static NSMenuItem *buildOtherMenu(void) {
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Other" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Other"];

	addCommandItem(menu, @"BMP Save…", MID_BMPSAVE, @"", 0);
#if defined(SUPPORT_S98)
	addCommandItem(menu, @"S98 Logging…", MID_S98LOGGING, @"", 0);
#endif
	addCommandItem(menu, @"Calendar…", MID_CALENDAR, @"", 0);
	[menu addItem:[NSMenuItem separatorItem]];

	addCommandItem(menu, @"Joy Reverse", MID_JOYX, @"", 0);
	addCommandItem(menu, @"Joy Rapid", MID_RAPID, @"", 0);
	addCommandItem(menu, @"Mouse Rapid", MID_MSRAPID, @"", 0);
	[menu addItem:[NSMenuItem separatorItem]];

	addCommandItem(menu, @"ITF Work", MID_ITFWORK, @"", 0);
	addCommandItem(menu, @"Fix MM Timer", MID_FIXMMTIMER, @"", 0);
	addCommandItem(menu, @"WinNT IDE Fix", MID_WINNTIDEFIX, @"", 0);
	addCommandItem(menu, @"Skip >16MB Memory Check", MID_SKIP16MBMEMCHK, @"", 0);
#if defined(SUPPORT_FAST_MEMORYCHECK)
	addCommandItem(menu, @"Fast Memory Check", MID_FASTMEMCHK, @"", 0);
#endif
	addCommandItem(menu, @"Hook Font ROM", MID_HF_ENABLE, @"", 0);
	[menu addItem:[NSMenuItem separatorItem]];
	addCommandItem(menu, @"About Neko Project II kai…", MID_ABOUT, @"", 0);

	[rootItem setSubmenu:menu];
	return rootItem;
}

/// 9. Window 표준 macOS 메뉴를 생성한다.
static NSMenuItem *buildWindowMenu(void) {
	NSMenuItem *rootItem = [[NSMenuItem alloc] initWithTitle:@"Window" action:nil keyEquivalent:@""];
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Window"];

	NSMenuItem *minimizeItem = [[NSMenuItem alloc] initWithTitle:@"Minimize"
														  action:@selector(performMiniaturize:)
												   keyEquivalent:@"m"];
	[minimizeItem setKeyEquivalentModifierMask:NSEventModifierFlagCommand];
	[menu addItem:minimizeItem];
	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""]];
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItem:[[NSMenuItem alloc] initWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""]];

	[rootItem setSubmenu:menu];
	[NSApp setWindowsMenu:menu];
	return rootItem;
}

void macmenu_create(void) {
	if (s_menuController != nil) {
		return;
	}
	@autoreleasepool {
		s_menuController = [[NP2MenuController alloc] init];
		[[NSNotificationCenter defaultCenter] addObserver:s_menuController
												 selector:@selector(menuTrackingDidBegin:)
													 name:NSMenuDidBeginTrackingNotification
												   object:nil];
		[[NSNotificationCenter defaultCenter] addObserver:s_menuController
												 selector:@selector(menuTrackingDidEnd:)
													 name:NSMenuDidEndTrackingNotification
												   object:nil];

		NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];
		[mainMenu setDelegate:s_menuController];
		[mainMenu addItem:buildApplicationMenu()];
		[mainMenu addItem:buildEditMenu()];
		[mainMenu addItem:buildEmulateMenu()];

		NSMenuItem *statItem = buildStatMenu();
		if (statItem != nil) {
			[mainMenu addItem:statItem];
		}
		[mainMenu addItem:buildDiskMenu()];
		[mainMenu addItem:buildScreenMenu()];
		[mainMenu addItem:buildDeviceMenu()];
		[mainMenu addItem:buildOtherMenu()];
		[mainMenu addItem:buildWindowMenu()];

		[NSApp setMainMenu:mainMenu];
	}
}

void macmenu_destroy(void) {
	s_queueHead = 0;
	s_queueTail = 0;
	s_menuController = nil;
}

BOOL macmenu_dequeue(MACMENUID *outMenuIdentifier) {
	if ((outMenuIdentifier == NULL) || (s_queueHead == s_queueTail)) {
		return FALSE;
	}
	*outMenuIdentifier = s_commandQueue[s_queueHead];
	s_queueHead = (s_queueHead + 1) % MACMENU_QUEUE_CAPACITY;
	return TRUE;
}

/// FDD / SXSI Open·Eject 메뉴 명령을 처리한다.
static BOOL handleDiskMenuCommand(MACMENUID menuIdentifier) {
	for (size_t index = 0; index < NELEMENTS(s_fddMenuEntries); index++) {
		if (s_fddMenuEntries[index].openId == menuIdentifier) {
			macdlg_fdd(s_fddMenuEntries[index].driveNumber);
			return TRUE;
		}
		if (s_fddMenuEntries[index].ejectId == menuIdentifier) {
			diskdrv_setfdd(s_fddMenuEntries[index].driveNumber, NULL, 0);
			return TRUE;
		}
	}
	for (size_t index = 0; index < NELEMENTS(s_sxsiMenuEntries); index++) {
		if (s_sxsiMenuEntries[index].openId == menuIdentifier) {
			macdlg_hdd(s_sxsiMenuEntries[index].driveNumber);
			return TRUE;
		}
		if (s_sxsiMenuEntries[index].ejectId == menuIdentifier) {
			diskdrv_setsxsi(s_sxsiMenuEntries[index].driveNumber, NULL);
			return TRUE;
		}
	}
	return FALSE;
}

/// SC-55 ROM 폴더 선택 패널을 열어 검증·저장하고 성공 시 SC-55 모드를 활성화한다.
static void chooseSc55RomFolderAndActivate(void) {
	NSURL *folderURL = macsc55_run_rom_folder_panel();
	if (folderURL == nil) {
		return;
	}
	macsc55_configure_folder(folderURL, ^(NSError *error) {
		if (error != nil) {
			macsc55_show_error_alert(error.localizedDescription);
			return;
		}
		if (np2oscfg.MIDIMODE != NP2_MIDI_SC55) {
			macmidi_stage_selection(NP2_MIDI_SC55, NULL);
			macmidi_apply_pending();
			sysmng_update(SYS_UPDATEOSCFG);
		}
	});
}

void macmenu_exec(MACMENUID menuIdentifier) {
	UINT updateFlags = 0;

	if (handleDiskMenuCommand(menuIdentifier)) {
		return;
	}

	switch (menuIdentifier) {
		case MID_MAC_QUIT:
		case MID_EXIT:
			scrnmng_setwidth(0, 640);
			scrnmng_setheight(0, 400);
			taskmng_exit();
			return;

		case MID_RESET:
			sdlkbd_reset();
			pccore_cfgupdate();
			if (nevent_iswork(NEVENT_CDWAIT)) {
				nevent_forceexecute(NEVENT_CDWAIT);
			}
			pccore_reset();
			return;

		case MID_CONFIG:
			macdlg_cfg();
			return;

		case MID_NEWDISK:
			macdlg_newdisk();
			return;

		case MID_CHANGEFONT:
			macdlg_font();
			return;

#if defined(SUPPORT_STATSAVE)
		case MID_SAVESTAT0: case MID_SAVESTAT1: case MID_SAVESTAT2: case MID_SAVESTAT3: case MID_SAVESTAT4:
		case MID_SAVESTAT5: case MID_SAVESTAT6: case MID_SAVESTAT7: case MID_SAVESTAT8: case MID_SAVESTAT9:
			np2_statsave((int)(menuIdentifier - MID_SAVESTAT0));
			return;

		case MID_LOADSTAT0: case MID_LOADSTAT1: case MID_LOADSTAT2: case MID_LOADSTAT3: case MID_LOADSTAT4:
		case MID_LOADSTAT5: case MID_LOADSTAT6: case MID_LOADSTAT7: case MID_LOADSTAT8: case MID_LOADSTAT9:
			np2_statload((int)(menuIdentifier - MID_LOADSTAT0));
			return;
#endif

		case MID_WINDOW:
			changescreen(scrnmode & ~SCRNMODE_FULLSCREEN);
			return;

		case MID_FULLSCREEN:
			changescreen(scrnmode | SCRNMODE_FULLSCREEN);
			return;

		case MID_MAC_WINX1:
			np2oscfg.WINSCALE = 1;
			scrnmng_setwinscale();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_WINX2:
			np2oscfg.WINSCALE = 2;
			scrnmng_setwinscale();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_DISPSYNC:
			np2cfg.DISPSYNC ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_RASTER:
			np2cfg.RASTER ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_NOWAIT:
			np2oscfg.NOWAIT ^= 1;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_AUTOFPS:
			np2oscfg.DRAW_SKIP = 0;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_60FPS:
			np2oscfg.DRAW_SKIP = 1;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_30FPS:
			np2oscfg.DRAW_SKIP = 2;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_20FPS:
			np2oscfg.DRAW_SKIP = 3;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_15FPS:
			np2oscfg.DRAW_SKIP = 4;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_SCANLINE:
			np2oscfg.SCANLINE ^= 1;
			scrnmng_update();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_SCANLINE_25:
			np2oscfg.SCANLINE = 1;
			np2oscfg.SCANPCT = 25;
			scrnmng_update();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_SCANLINE_50:
			np2oscfg.SCANLINE = 1;
			np2oscfg.SCANPCT = 50;
			scrnmng_update();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_SCANLINE_75:
			np2oscfg.SCANLINE = 1;
			np2oscfg.SCANPCT = 75;
			scrnmng_update();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_SMOOTH:
			np2oscfg.SMOOTH ^= 1;
			scrnmng_update();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

#if defined(SUPPORT_VIDEOFILTER)
		case MID_VF1_ENABLE:
			np2cfg.vf1_enable ^= 1;
			VideoFilter_SetEnable(hVFMng1, np2cfg.vf1_enable);
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_VF1_BMPONLY:
			np2cfg.vf1_bmponly ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_VF1_P0:
			VideoFilter_SetProfileNo(hVFMng1, 0);
			np2cfg.vf1_pno = 0;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_VF1_P1:
			VideoFilter_SetProfileNo(hVFMng1, 1);
			np2cfg.vf1_pno = 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_VF1_P2:
			VideoFilter_SetProfileNo(hVFMng1, 2);
			np2cfg.vf1_pno = 2;
			updateFlags |= SYS_UPDATECFG;
			break;
#endif

		case MID_SCREENOPT:
			macdlg_screen();
			return;

#if defined(SUPPORT_WAB) && defined(SUPPORT_CL_GD5430)
		case MID_WABOPT:
			macdlg_wab();
			return;
#endif

		case MID_KEY:
			np2cfg.KEY_MODE = 0;
			keystat_resetjoykey();
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_JOY1:
			np2cfg.KEY_MODE = 1;
			keystat_resetjoykey();
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_JOY2:
			np2cfg.KEY_MODE = 2;
			keystat_resetjoykey();
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_MOUSEKEY:
			np2cfg.KEY_MODE = 3;
			keystat_resetjoykey();
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_XSHIFT:
			np2cfg.XSHIFT ^= 1;
			keystat_forcerelease(0x70);
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_XCTRL:
			np2cfg.XSHIFT ^= 2;
			keystat_forcerelease(0x74);
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_XGRPH:
			np2cfg.XSHIFT ^= 4;
			keystat_forcerelease(0x73);
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_XROLL:
			np2oscfg.xrollkey ^= 1;
			keystat_forcerelease(0x36);
			keystat_forcerelease(0x37);
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_KEYREPEAT:
			np2cfg.keyrepeat_enable ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_KEYBOARD_106:
			np2oscfg.KEYBOARD = KEY_KEY106;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_KEYBOARD_101:
			np2oscfg.KEYBOARD = KEY_KEY101;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_F12_MOUSE:
		case MID_MAC_F12_COPY:
		case MID_MAC_F12_STOP:
		case MID_MAC_F12_KPEQUALS:
		case MID_MAC_F12_KPCOMMA:
			np2oscfg.F12KEY = (UINT8)(menuIdentifier - MID_MAC_F12_MOUSE);
			sdlkbd_resetf12();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_SNDCAD:
			keystat_senddata(0x73);
			keystat_senddata(0x74);
			keystat_senddata(0x39);
			keystat_senddata(0x73 | 0x80);
			keystat_senddata(0x74 | 0x80);
			keystat_senddata(0x39 | 0x80);
			return;

		case MID_KEY_SYEN:
		case MID_KEY_SAT:
			keystat_senddata(0x70);
			keystat_senddata((menuIdentifier == MID_KEY_SYEN) ? 0x0d : 0x1a);
			keystat_senddata(((menuIdentifier == MID_KEY_SYEN) ? 0x0d : 0x1a) | 0x80);
			keystat_senddata(0x70 | 0x80);
			return;

		case MID_BEEPOFF:
		case MID_BEEPLOW:
		case MID_BEEPMID:
		case MID_BEEPHIGH:
			np2cfg.BEEP_VOL = (UINT8)(menuIdentifier - MID_BEEPOFF);
			beep_setvol(np2cfg.BEEP_VOL);
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_PC9801_118_ROM:
			np2cfg.snd118rom ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

#if defined(SUPPORT_FMGEN)
		case MID_FMGEN:
			np2cfg.usefmgen ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;
#endif

		case MID_JASTSND:
			np2oscfg.jastsnd ^= 1;
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_SEEKSND:
			np2cfg.MOTOR ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_SNDOPT:
			macdlg_sound();
			return;

		case MID_MAC_MOUSE_CAPTURE:
			mousemng_toggle(MOUSEPROC_SYSTEM);
			return;

		case MID_MAC_MOUSE_RAW:
			np2oscfg.MOUSERAW ^= 1;
			mactask_refreshmousemode();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_MOUSE_SLOW:
			np2cfg.slowmous ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_MAC_KBD_LAYOUT:
			np2oscfg.MACKBD ^= 1;
			keystat_allrelease();
			sdlkbd_reset();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_PAD_OPT:
			macdlg_pad();
			return;

		case MID_MAC_MIDI_APPLY:
			macmidi_apply_pending();
			updateFlags |= SYS_UPDATEOSCFG;
			break;

		case MID_MAC_MIDI_SC55:
			macmidi_apply_pending();
			sysmng_update(SYS_UPDATEOSCFG);
			if (!macsc55_has_saved_rom_folder()) {
				chooseSc55RomFolderAndActivate();
			}
			return;

		case MID_MAC_MIDI_SC55_ROM:
			chooseSc55RomFolderAndActivate();
			return;

		case MID_MAC_MIDI_SC55_VOLUME:
			macsc55_show_volume_panel();
			return;

		case MID_MIDIPANIC:
			rs232c_midipanic();
			mpu98ii_midipanic();
#if defined(SUPPORT_SMPU98)
			smpu98_midipanic();
#endif
#if defined(SUPPORT_PC9861K)
			pc9861k_midipanic();
#endif
			return;

		case MID_BMPSAVE:
			macdlg_bmpsave();
			return;

		case MID_S98LOGGING:
			macdlg_s98logging();
			return;

		case MID_CALENDAR:
			macdlg_calendar();
			return;

		case MID_JOYX:
			np2cfg.BTN_MODE ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_RAPID:
			np2cfg.BTN_RAPID ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_MSRAPID:
			np2cfg.MOUSERAPID ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_ITFWORK:
			np2cfg.ITF_WORK ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_FIXMMTIMER:
			np2cfg.timerfix ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_WINNTIDEFIX:
			np2cfg.winntfix ^= 1;
			updateFlags |= SYS_UPDATECFG;
			break;

		case MID_SKIP16MBMEMCHK:
			np2cfg.memchkmx = (np2cfg.memchkmx == 0) ? 15 : 0;
			updateFlags |= SYS_UPDATECFG;
			break;

#if defined(SUPPORT_FAST_MEMORYCHECK)
		case MID_FASTMEMCHK:
			np2cfg.memcheckspeed = (np2cfg.memcheckspeed == 1) ? 8 : 1;
			updateFlags |= SYS_UPDATECFG;
			break;
#endif

		case MID_HF_ENABLE:
			hf_enable ^= 1;
			if (hf_enable) {
				hook_fontrom_defenable();
			} else {
				hook_fontrom_defdisable();
			}
			return;

		case MID_ABOUT:
			macdlg_about();
			return;

#if defined(SUPPORT_IDEIO)
		case MID_MAC_IDE_BIOS:
			np2cfg.idebios ^= 1;
			sysmng_update(SYS_UPDATECFG);
			macmodal_show_timed_alert(
				NSLocalizedString(@"alert.reset_required.message",
								  @"The changed setting will take effect after a reset."),
				@"",
				5.0);
			return;

		case MID_MAC_AUTO_IDE_BIOS:
			np2cfg.autoidebios ^= 1;
			sysmng_update(SYS_UPDATECFG);
			macmodal_show_timed_alert(
				NSLocalizedString(@"alert.reset_required.message",
								  @"The changed setting will take effect after a reset."),
				@"",
				5.0);
			return;
#endif

		default:
			break;
	}

	for (size_t index = 0; index < NELEMENTS(s_sendKeyEntries); index++) {
		if (s_sendKeyEntries[index].menuId == menuIdentifier) {
			keystat_senddata(s_sendKeyEntries[index].keyCode);
			keystat_senddata(s_sendKeyEntries[index].keyCode | 0x80);
			return;
		}
	}

	for (size_t index = 0; index < NELEMENTS(s_mouseSpeedEntries); index++) {
		if (s_mouseSpeedEntries[index].menuId == menuIdentifier) {
			np2oscfg.MOUSESPD = s_mouseSpeedEntries[index].speedPercent;
			mactask_refreshmousemode();
			updateFlags |= SYS_UPDATEOSCFG;
			break;
		}
	}

	for (size_t index = 0; index < NELEMENTS(s_soundBoardEntries); index++) {
		if (s_soundBoardEntries[index].menuId == menuIdentifier) {
			np2cfg.SOUND_SW = s_soundBoardEntries[index].soundId;
			updateFlags |= SYS_UPDATECFG;
			break;
		}
	}

	for (size_t index = 0; index < NELEMENTS(s_memoryEntries); index++) {
		if (s_memoryEntries[index].menuId == menuIdentifier) {
			np2cfg.EXTMEM = s_memoryEntries[index].extMemMB;
			updateFlags |= SYS_UPDATECFG;
			break;
		}
	}

	if (updateFlags != 0) {
		sysmng_update(updateFlags);
	}
}

void macmenu_open_context_menu(NSEvent *event) {
	NSWindow *window = macmodal_main_window();
	if ((window == nil) || (window.contentView == nil) || (s_menuController == nil)) {
		return;
	}

	@autoreleasepool {
		NSMenu *contextMenu = [[NSMenu alloc] initWithTitle:@"Context"];

		addCommandItem(contextMenu, @"Mouse Capture", MID_MAC_MOUSE_CAPTURE, @"", 0);
		addCommandItem(contextMenu,
					   scrnmng_isfullscreen() ? @"Window" : @"Full Screen",
					   scrnmng_isfullscreen() ? MID_WINDOW : MID_FULLSCREEN,
					   @"",
					   0);
		addCommandItem(contextMenu, @"Size x1", MID_MAC_WINX1, @"", 0);
		addCommandItem(contextMenu, @"Size x2", MID_MAC_WINX2, @"", 0);
		[contextMenu addItem:[NSMenuItem separatorItem]];

		for (REG8 drive = 0; drive < 2; drive++) {
			NSString *mountedName = fdd_diskready(drive) ? displayBasenameForPath(fdd_diskname(drive)) : nil;
			NSString *title = (mountedName != nil)
				? [NSString stringWithFormat:@"FDD%u (%@)…", (unsigned int)(drive + 1), mountedName]
				: [NSString stringWithFormat:@"FDD%u Open…", (unsigned int)(drive + 1)];
			addCommandItem(contextMenu, title, s_fddMenuEntries[drive].openId, @"", 0);
			if (fdd_diskready(drive)) {
				addCommandItem(contextMenu,
							   [NSString stringWithFormat:@"FDD%u Eject", (unsigned int)(drive + 1)],
							   s_fddMenuEntries[drive].ejectId,
							   @"",
							   0);
			}
		}

		[contextMenu addItem:[NSMenuItem separatorItem]];
		addCommandItem(contextMenu, @"Configure…", MID_CONFIG, @"", 0);
		addCommandItem(contextMenu, @"Screen Option…", MID_SCREENOPT, @"", 0);
		addCommandItem(contextMenu, @"Reset", MID_RESET, @"", 0);
		[contextMenu addItem:[NSMenuItem separatorItem]];
		addCommandItem(contextMenu, @"Quit", MID_MAC_QUIT, @"", 0);

		if (event != nil) {
			[NSMenu popUpContextMenu:contextMenu withEvent:event forView:window.contentView];
		} else {
			NSRect contentBounds = window.contentView.bounds;
			[contextMenu popUpMenuPositioningItem:nil
									   atLocation:NSMakePoint(24.0, contentBounds.size.height - 24.0)
										   inView:window.contentView];
		}
	}
}
