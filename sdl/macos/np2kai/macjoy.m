/**
 * @file	macjoy.m
 * @brief	게임패드 백엔드 (`GameController` + `IOKit HID` 하이브리드)
 *
 * - 1차: `GCController` (Xbox, DualShock/DualSense, Switch Pro, MFi 등 표준 컨트롤러)
 * - 2차: `IOHIDManager` (비표준 USB 조이스틱, DirectInput 패드, 아케이드 스틱)
 * `+[GCController supportsHIDDevice:]` 로 표준 장치의 이중 인식을 차단하고,
 * 모달 표시 중에도 `kCFRunLoopCommonModes` 에서 입력/연결 변화를 수신한다.
 */

#include "compiler.h"
#import <GameController/GameController.h>
#include <IOKit/hid/IOHIDManager.h>
#include <IOKit/hid/IOHIDUsageTables.h>
#include "joymng.h"
#include "macjoy.h"

enum {
	SLOT_A = 0, SLOT_B, SLOT_X, SLOT_Y, SLOT_BACK, SLOT_GUIDE, SLOT_START,
	SLOT_L3, SLOT_R3, SLOT_LB, SLOT_RB, SLOT_UP, SLOT_DOWN, SLOT_LEFT, SLOT_RIGHT,
	SLOT_MISC, SLOT_PADDLE1, SLOT_PADDLE2, SLOT_PADDLE3, SLOT_PADDLE4, SLOT_TOUCHPAD
};

#define TRIGGER_THRESHOLD	16000

typedef struct {
	UINT8	buttons[JOYMNG_SLOTS];
	int		axes[MACJOY_AXES];
} PADSTATE;

static const int s_hidButtonSlots[16] = {
	SLOT_A, SLOT_B, SLOT_X, SLOT_Y, SLOT_LB, SLOT_RB, JOYMNG_LT, JOYMNG_RT,
	SLOT_BACK, SLOT_START, SLOT_L3, SLOT_R3, SLOT_GUIDE, SLOT_MISC, SLOT_TOUCHPAD, SLOT_PADDLE1
};

/// IOKit HID 로 연결된 단일 게임패드 상태를 보관하는 모델 객체.
@interface NP2HIDPad : NSObject
@property (nonatomic, assign) IOHIDDeviceRef device;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) PADSTATE state;
@property (nonatomic, assign) PADSTATE pressedSincePoll;
@end

@implementation NP2HIDPad
@end

static NSMutableArray<GCController *>	*s_controllers = nil;
static NSMutableArray<NP2HIDPad *>		*s_hidPads = nil;
static IOHIDManagerRef					s_hidManager = NULL;
static id								s_connectObserver = nil;
static id								s_disconnectObserver = nil;
static id								s_activePad = nil;
static NSString							*s_activePadName = nil;
static PADSTATE							s_currentState;
static PADSTATE							s_previousState;
static UINT8							s_pendingRelease[JOYMNG_SLOTS];


// ---- 축 값 정규화

/// `-1.0 ~ 1.0` 실수 축 값을 `-32768 ~ 32767` 정수로 변환한다.
///
/// - Parameters:
///   - value: 정규화된 부동소수점 축 값.
/// - Returns: `-32768` ~ `32767` 범위 정수.
static int scaleAxis(float value) {

	long	scaled;

	scaled = lroundf(value * 32767.0f);
	return (int)MIN(MAX(scaled, -32768L), 32767L);
}

/// IOKit HID 요소의 논리 범위 값을 `-32768 ~ 32767` 정수로 정규화한다.
///
/// - Parameters:
///   - element: HID 축 요소.
///   - value: 장치에서 읽은 원시 정수 값.
/// - Returns: `-32768` ~ `32767` 범위 정수.
static int normalizeHIDAxis(IOHIDElementRef element, CFIndex value) {

	CFIndex		minimum;
	CFIndex		maximum;
	CFIndex		mask;
	uint32_t	reportSize;
	double		ratio;

	minimum = IOHIDElementGetLogicalMin(element);
	maximum = IOHIDElementGetLogicalMax(element);
	reportSize = IOHIDElementGetReportSize(element);
	if ((maximum < minimum) && (reportSize > 0) && (reportSize < 32)) {
		mask = ((CFIndex)1 << reportSize) - 1;
		minimum &= mask;
		maximum &= mask;
		value &= mask;
	}
	if (maximum <= minimum) {
		return 0;
	}
	value = MIN(MAX(value, minimum), maximum);
	ratio = (double)(value - minimum) / (double)(maximum - minimum);
	return (int)MIN(MAX(lround((ratio * 65535.0) - 32768.0), -32768L), 32767L);
}


// ---- GameController 입력 읽기

/// `GCController` 의 현재 버튼 및 아날로그 스틱 입력을 `PADSTATE` 로 읽어온다.
///
/// - Parameters:
///   - controller: 읽을 `GCController` 인스턴스.
///   - state: 결과를 저장할 `PADSTATE` 포인터.
static void readController(GCController *controller, PADSTATE *state) {

	GCExtendedGamepad	*gamepad;

	ZeroMemory(state, sizeof(*state));
	gamepad = controller.extendedGamepad;
	if (gamepad == nil) {
		return;
	}
	state->buttons[SLOT_A] = gamepad.buttonA.isPressed ? 1 : 0;
	state->buttons[SLOT_B] = gamepad.buttonB.isPressed ? 1 : 0;
	state->buttons[SLOT_X] = gamepad.buttonX.isPressed ? 1 : 0;
	state->buttons[SLOT_Y] = gamepad.buttonY.isPressed ? 1 : 0;
	state->buttons[SLOT_BACK] = gamepad.buttonOptions.isPressed ? 1 : 0;
	state->buttons[SLOT_START] = gamepad.buttonMenu.isPressed ? 1 : 0;
	state->buttons[SLOT_L3] = gamepad.leftThumbstickButton.isPressed ? 1 : 0;
	state->buttons[SLOT_R3] = gamepad.rightThumbstickButton.isPressed ? 1 : 0;
	state->buttons[SLOT_LB] = gamepad.leftShoulder.isPressed ? 1 : 0;
	state->buttons[SLOT_RB] = gamepad.rightShoulder.isPressed ? 1 : 0;
	state->buttons[SLOT_UP] = gamepad.dpad.up.isPressed ? 1 : 0;
	state->buttons[SLOT_DOWN] = gamepad.dpad.down.isPressed ? 1 : 0;
	state->buttons[SLOT_LEFT] = gamepad.dpad.left.isPressed ? 1 : 0;
	state->buttons[SLOT_RIGHT] = gamepad.dpad.right.isPressed ? 1 : 0;
	state->buttons[JOYMNG_LT] = (scaleAxis(gamepad.leftTrigger.value) >= TRIGGER_THRESHOLD) ? 1 : 0;
	state->buttons[JOYMNG_RT] = (scaleAxis(gamepad.rightTrigger.value) >= TRIGGER_THRESHOLD) ? 1 : 0;
	state->buttons[SLOT_GUIDE] = gamepad.buttonHome.isPressed ? 1 : 0;
	if ([gamepad isKindOfClass:[GCXboxGamepad class]]) {
		GCXboxGamepad *xboxGamepad = (GCXboxGamepad *)gamepad;
		state->buttons[SLOT_PADDLE1] = xboxGamepad.paddleButton1.isPressed ? 1 : 0;
		state->buttons[SLOT_PADDLE2] = xboxGamepad.paddleButton2.isPressed ? 1 : 0;
		state->buttons[SLOT_PADDLE3] = xboxGamepad.paddleButton3.isPressed ? 1 : 0;
		state->buttons[SLOT_PADDLE4] = xboxGamepad.paddleButton4.isPressed ? 1 : 0;
		state->buttons[SLOT_MISC] = xboxGamepad.buttonShare.isPressed ? 1 : 0;
	} else if ([gamepad isKindOfClass:[GCDualShockGamepad class]]) {
		state->buttons[SLOT_TOUCHPAD] = ((GCDualShockGamepad *)gamepad).touchpadButton.isPressed ? 1 : 0;
	} else if ([gamepad isKindOfClass:[GCDualSenseGamepad class]]) {
		state->buttons[SLOT_TOUCHPAD] = ((GCDualSenseGamepad *)gamepad).touchpadButton.isPressed ? 1 : 0;
	}
	state->axes[MACJOY_AXIS_LEFTX] = scaleAxis(gamepad.leftThumbstick.xAxis.value);
	state->axes[MACJOY_AXIS_RIGHTX] = scaleAxis(gamepad.rightThumbstick.xAxis.value);
	/* GCController 는 위쪽이 +1.0, joymng 규약은 위쪽이 음수이므로 Y축을 반전한다 */
	state->axes[MACJOY_AXIS_LEFTY] = scaleAxis(-gamepad.leftThumbstick.yAxis.value);
	state->axes[MACJOY_AXIS_RIGHTY] = scaleAxis(-gamepad.rightThumbstick.yAxis.value);
}


// ---- IOKit HID 콜백 및 보조 함수

/// 등록된 `NP2HIDPad` 배열에서 지정된 `IOHIDDeviceRef` 와 일치하는 객체를 찾는다.
///
/// - Parameters:
///   - device: 찾을 HID 장치 참조.
/// - Returns: 일치하는 `NP2HIDPad`, 없으면 `nil`.
static NP2HIDPad *findHIDPad(IOHIDDeviceRef device) {

	for (NP2HIDPad *pad in s_hidPads) {
		if (pad.device == device) {
			return pad;
		}
	}
	return nil;
}

/// HID 해트 스위치 값을 상하좌우 4방향 버튼 슬롯으로 변환한다.
///
/// - Parameters:
///   - element: HID 해트 스위치 요소.
///   - value: 원시 해트 값.
///   - state: 방향 비트를 반영할 `PADSTATE`.
static void applyHatSwitch(IOHIDElementRef element, CFIndex value, PADSTATE *state) {

	static const UINT8 s_hatDirections[8] = { 0x01, 0x09, 0x08, 0x0a, 0x02, 0x06, 0x04, 0x05 };
	CFIndex	minimum;
	CFIndex	count;
	CFIndex	position;
	UINT8	direction;

	minimum = IOHIDElementGetLogicalMin(element);
	count = IOHIDElementGetLogicalMax(element) - minimum + 1;
	position = value - minimum;
	direction = 0;
	if ((position >= 0) && (position < count)) {
		if (count == 8) {
			direction = s_hatDirections[position];
		} else if (count == 4) {
			direction = s_hatDirections[position * 2];
		}
	}
	state->buttons[SLOT_UP] = (direction & 0x01) ? 1 : 0;
	state->buttons[SLOT_DOWN] = (direction & 0x02) ? 1 : 0;
	state->buttons[SLOT_LEFT] = (direction & 0x04) ? 1 : 0;
	state->buttons[SLOT_RIGHT] = (direction & 0x08) ? 1 : 0;
}

/// HID 입력 값 변경 콜백.
static void hidInputValueCallback(void *context, IOReturn result, void *sender, IOHIDValueRef value) {

	IOHIDElementRef	element;
	NP2HIDPad		*pad;
	PADSTATE		state;
	PADSTATE		pressed;
	uint32_t		usagePage;
	uint32_t		usage;
	CFIndex			integerValue;
	int				axisIndex;

	(void)context;
	(void)result;
	(void)sender;
	element = IOHIDValueGetElement(value);
	pad = findHIDPad(IOHIDElementGetDevice(element));
	if (pad == nil) {
		return;
	}
	state = pad.state;
	usagePage = IOHIDElementGetUsagePage(element);
	usage = IOHIDElementGetUsage(element);
	integerValue = IOHIDValueGetIntegerValue(value);

	if (usagePage == kHIDPage_Button) {
		if ((usage >= 1) && (usage <= NELEMENTS(s_hidButtonSlots))) {
			state.buttons[s_hidButtonSlots[usage - 1]] = (integerValue != 0) ? 1 : 0;
		}
	} else if (usagePage == kHIDPage_GenericDesktop) {
		axisIndex = -1;
		switch (usage) {
			case kHIDUsage_GD_X:	axisIndex = MACJOY_AXIS_LEFTX;	break;
			case kHIDUsage_GD_Y:	axisIndex = MACJOY_AXIS_LEFTY;	break;
			case kHIDUsage_GD_Z:
			case kHIDUsage_GD_Rx:	axisIndex = MACJOY_AXIS_RIGHTX;	break;
			case kHIDUsage_GD_Rz:
			case kHIDUsage_GD_Ry:	axisIndex = MACJOY_AXIS_RIGHTY;	break;
			case kHIDUsage_GD_Hatswitch:
				applyHatSwitch(element, integerValue, &state);
				break;
			default:
				break;
		}
		if (axisIndex >= 0) {
			state.axes[axisIndex] = normalizeHIDAxis(element, integerValue);
		}
	}
	pad.state = state;

	pressed = pad.pressedSincePoll;
	for (int slot = 0; slot < JOYMNG_SLOTS; slot++) {
		pressed.buttons[slot] |= state.buttons[slot];
	}
	pad.pressedSincePoll = pressed;
}

/// HID 장치 연결 콜백 (`GCController` 지원 장치는 중복 방지를 위해 건너뛴다).
static void hidDeviceMatchedCallback(void *context, IOReturn result, void *sender, IOHIDDeviceRef device) {

	NP2HIDPad	*pad;
	NSString	*productName;

	(void)context;
	(void)result;
	(void)sender;
	if ([GCController supportsHIDDevice:device]) {
		return;
	}
	if (findHIDPad(device) != nil) {
		return;
	}
	productName = (__bridge NSString *)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDProductKey));
	pad = [[NP2HIDPad alloc] init];
	pad.device = device;
	pad.name = ([productName isKindOfClass:[NSString class]] && (productName.length > 0)) ? productName : @"USB Gamepad";
	[s_hidPads addObject:pad];
}

/// HID 장치 분리 콜백.
static void hidDeviceRemovedCallback(void *context, IOReturn result, void *sender, IOHIDDeviceRef device) {

	NP2HIDPad	*pad;

	(void)context;
	(void)result;
	(void)sender;
	pad = findHIDPad(device);
	if (pad != nil) {
		[s_hidPads removeObject:pad];
	}
}

/// IOKit HID 매니저를 초기화하고 `kCFRunLoopCommonModes` 에 스케줄한다.
static void openHIDManager(void) {

	NSArray		*matchingCriteria;
	IOReturn	openResult;

	s_hidManager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
	if (s_hidManager == NULL) {
		return;
	}
	matchingCriteria = @[
		@{@kIOHIDDeviceUsagePageKey: @(kHIDPage_GenericDesktop), @kIOHIDDeviceUsageKey: @(kHIDUsage_GD_Joystick)},
		@{@kIOHIDDeviceUsagePageKey: @(kHIDPage_GenericDesktop), @kIOHIDDeviceUsageKey: @(kHIDUsage_GD_GamePad)},
		@{@kIOHIDDeviceUsagePageKey: @(kHIDPage_GenericDesktop), @kIOHIDDeviceUsageKey: @(kHIDUsage_GD_MultiAxisController)}
	];
	IOHIDManagerSetDeviceMatchingMultiple(s_hidManager, (__bridge CFArrayRef)matchingCriteria);
	IOHIDManagerRegisterDeviceMatchingCallback(s_hidManager, hidDeviceMatchedCallback, NULL);
	IOHIDManagerRegisterDeviceRemovalCallback(s_hidManager, hidDeviceRemovedCallback, NULL);
	IOHIDManagerRegisterInputValueCallback(s_hidManager, hidInputValueCallback, NULL);
	IOHIDManagerScheduleWithRunLoop(s_hidManager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
	openResult = IOHIDManagerOpen(s_hidManager, kIOHIDOptionsTypeNone);
	if (openResult != kIOReturnSuccess) {
		fprintf(stderr, "Warning: IOHIDManagerOpen failed (0x%08x). Only GCController devices will be used.\n", openResult);
	}
}

/// 현재 연결된 장치 목록에서 활성 패드(`GCController` 우선)를 선택한다.
static void selectActivePad(void) {

	id		nextPad;
	BOOL	hadActivePad;

	if ((s_activePad != nil) && ([s_controllers containsObject:s_activePad] || [s_hidPads containsObject:s_activePad])) {
		return;
	}
	nextPad = nil;
	for (GCController *controller in s_controllers) {
		if (controller.extendedGamepad != nil) {
			nextPad = controller;
			break;
		}
	}
	if (nextPad == nil) {
		nextPad = s_hidPads.firstObject;
	}
	if ((nextPad == nil) && (s_activePad == nil)) {
		return;
	}
	hadActivePad = (s_activePad != nil);
	s_activePad = nextPad;
	ZeroMemory(&s_currentState, sizeof(s_currentState));
	ZeroMemory(&s_previousState, sizeof(s_previousState));
	ZeroMemory(s_pendingRelease, sizeof(s_pendingRelease));
	if (hadActivePad) {
		joymng_padremoved();
	}
	if ([nextPad isKindOfClass:[GCController class]]) {
		NSString *vendorName = ((GCController *)nextPad).vendorName;
		s_activePadName = (vendorName.length > 0) ? vendorName : @"Gamepad";
	} else if ([nextPad isKindOfClass:[NP2HIDPad class]]) {
		NP2HIDPad *hidPad = (NP2HIDPad *)nextPad;
		s_activePadName = hidPad.name;
		hidPad.pressedSincePoll = (PADSTATE){0};
	} else {
		s_activePadName = nil;
	}
}


// ---- macjoy 공개 API

void macjoy_initialize(void) {

	s_controllers = [NSMutableArray arrayWithArray:[GCController controllers]];
	s_hidPads = [NSMutableArray array];
	s_connectObserver = [[NSNotificationCenter defaultCenter]
		addObserverForName:GCControllerDidConnectNotification
					object:nil
					 queue:[NSOperationQueue mainQueue]
				usingBlock:^(NSNotification *notification) {
		GCController *controller = notification.object;
		if ((controller != nil) && (![s_controllers containsObject:controller])) {
			[s_controllers addObject:controller];
		}
	}];
	s_disconnectObserver = [[NSNotificationCenter defaultCenter]
		addObserverForName:GCControllerDidDisconnectNotification
					object:nil
					 queue:[NSOperationQueue mainQueue]
				usingBlock:^(NSNotification *notification) {
		if (notification.object != nil) {
			[s_controllers removeObject:notification.object];
		}
	}];
	openHIDManager();
}

void macjoy_deinitialize(void) {

	if (s_connectObserver != nil) {
		[[NSNotificationCenter defaultCenter] removeObserver:s_connectObserver];
		s_connectObserver = nil;
	}
	if (s_disconnectObserver != nil) {
		[[NSNotificationCenter defaultCenter] removeObserver:s_disconnectObserver];
		s_disconnectObserver = nil;
	}
	if (s_hidManager != NULL) {
		IOHIDManagerUnscheduleFromRunLoop(s_hidManager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
		IOHIDManagerClose(s_hidManager, kIOHIDOptionsTypeNone);
		CFRelease(s_hidManager);
		s_hidManager = NULL;
	}
	[s_hidPads removeAllObjects];
	[s_controllers removeAllObjects];
	s_activePad = nil;
	s_activePadName = nil;
}

void macjoy_poll(void) {

	PADSTATE	pressedSincePoll;
	int			slot;
	int			axisIndex;

	selectActivePad();
	if (s_activePad == nil) {
		return;
	}
	ZeroMemory(&pressedSincePoll, sizeof(pressedSincePoll));
	if ([s_activePad isKindOfClass:[GCController class]]) {
		readController((GCController *)s_activePad, &s_currentState);
	} else {
		NP2HIDPad *pad = (NP2HIDPad *)s_activePad;
		s_currentState = pad.state;
		pressedSincePoll = pad.pressedSincePoll;
		pad.pressedSincePoll = (PADSTATE){0};
	}

	for (slot = 0; slot < JOYMNG_SLOTS; slot++) {
		if (s_pendingRelease[slot]) {
			s_pendingRelease[slot] = 0;
			if (!s_currentState.buttons[slot]) {
				joymng_padbutton(slot, FALSE);
				if (pressedSincePoll.buttons[slot]) {
					joymng_padbutton(slot, TRUE);
					s_pendingRelease[slot] = 1;
				}
				continue;
			}
		}
		if (s_currentState.buttons[slot] != s_previousState.buttons[slot]) {
			joymng_padbutton(slot, s_currentState.buttons[slot] ? TRUE : FALSE);
		} else if ((!s_currentState.buttons[slot]) && (pressedSincePoll.buttons[slot])) {
			/* poll 간격보다 짧은 탭 입력이 유실되지 않도록 뗌을 다음 poll 로 미룬다 */
			joymng_padbutton(slot, TRUE);
			s_pendingRelease[slot] = 1;
		}
	}

	for (axisIndex = 0; axisIndex < MACJOY_AXES; axisIndex++) {
		if (s_currentState.axes[axisIndex] != s_previousState.axes[axisIndex]) {
			joymng_padaxis();
			break;
		}
	}
	s_previousState = s_currentState;
}

BOOL macjoy_isconnected(void) {

	return (s_activePad != nil) ? TRUE : FALSE;
}

int macjoy_getaxis(int axisIndex) {

	if ((s_activePad == nil) || (axisIndex < 0) || (axisIndex >= MACJOY_AXES)) {
		return 0;
	}
	return s_currentState.axes[axisIndex];
}

const char *macjoy_name(void) {

	return (s_activePad != nil) ? s_activePadName.UTF8String : NULL;
}
