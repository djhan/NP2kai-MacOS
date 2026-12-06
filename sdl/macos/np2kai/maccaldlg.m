/**
 * @file	maccaldlg.m
 * @brief	Cocoa 캘린더(실시간 / 가상 시계) 설정 대화상자 구현
 */

#include <compiler.h>
#include <pccore.h>
#include <timemng.h>
#include <calendar.h>
#include <sysmng.h>

#import <Cocoa/Cocoa.h>

#import "maccaldlg.h"
#import "macmodal.h"

static int decodeBcdByte(UINT8 bcdValue) {
	return (((bcdValue >> 4) & 0x0f) * 10) + (bcdValue & 0x0f);
}

static UINT8 encodeBcdByte(int decimalValue) {
	int clamped = MAX(0, MIN(99, decimalValue));
	return (UINT8)(((clamped / 10) << 4) | (clamped % 10));
}

/// PC-98 6바이트 BCD 배열을 `NSDate` 로 변환한다.
static NSDate *dateFromCalendarBcd(const UINT8 bcd[6]) {
	int yy = decodeBcdByte(bcd[0]);
	int year = (yy < 80) ? (2000 + yy) : (1900 + yy);
	int month = (bcd[1] >> 4) & 0x0f;
	int day = decodeBcdByte(bcd[2]);
	int hour = decodeBcdByte(bcd[3]);
	int minute = decodeBcdByte(bcd[4]);
	int second = decodeBcdByte(bcd[5]);

	if ((month < 1) || (month > 12)) {
		return [NSDate date];
	}

	NSDateComponents *components = [[NSDateComponents alloc] init];
	components.year = year;
	components.month = month;
	components.day = MAX(1, MIN(31, day));
	components.hour = MAX(0, MIN(23, hour));
	components.minute = MAX(0, MIN(59, minute));
	components.second = MAX(0, MIN(59, second));

	NSCalendar *gregorian = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
	NSDate *result = [gregorian dateFromComponents:components];
	return (result != nil) ? result : [NSDate date];
}

/// PC-98 캘린더 설정 대화상자 컨트롤러.
@interface NP2CalendarDialogController : NSObject {
@private
	NSPanel			*_panel;
	NSArray<NSButton *> *_modeRadios;
	NSDatePicker	*_datePicker;
	NSButton		*_nowButton;
}

/// 대화상자를 구성해 모달로 실행한다.
- (void)runModal;

@end

@implementation NP2CalendarDialogController

- (instancetype)init {
	self = [super init];
	if (self) {
		[self buildPanel];
		[self loadConfiguration];
	}
	return self;
}

/// 캘린더 설정 모달 패널과 컨트롤을 생성한다.
- (void)buildPanel {
	_panel = macmodal_create_panel(@"Calendar", NSMakeSize(420, 220));

	NSGridView *grid = macmodal_create_form_grid();
	macmodal_grid_add_section_header(grid, @"Calendar Mode");

	/* index 0 = Real (np2cfg.calendar != 0), index 1 = Virtual (np2cfg.calendar == 0) */
	_modeRadios = macmodal_create_radios(@[ @"Real (System Time)", @"Virtual Calendar" ],
										 0,
										 self,
										 @selector(onModeChanged:));
	[grid addRowWithViews:@[
		macmodal_create_label(@"Clock:", NSTextAlignmentRight, nil),
		macmodal_create_hstack(_modeRadios, 16.0)
	]];

	macmodal_grid_add_separator(grid);
	macmodal_grid_add_section_header(grid, @"Virtual Date & Time");

	_datePicker = [[NSDatePicker alloc] initWithFrame:NSZeroRect];
	[_datePicker setDatePickerStyle:NSDatePickerStyleTextFieldAndStepper];
	[_datePicker setDatePickerElements:(NSDatePickerElementFlagYearMonthDay |
										NSDatePickerElementFlagHourMinuteSecond)];
	NSCalendar *gregorian = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
	[_datePicker setCalendar:gregorian];

	NSDateComponents *minComponents = [[NSDateComponents alloc] init];
	minComponents.year = 1980;
	minComponents.month = 1;
	minComponents.day = 1;
	[_datePicker setMinDate:[gregorian dateFromComponents:minComponents]];

	NSDateComponents *maxComponents = [[NSDateComponents alloc] init];
	maxComponents.year = 2079;
	maxComponents.month = 12;
	maxComponents.day = 31;
	maxComponents.hour = 23;
	maxComponents.minute = 59;
	maxComponents.second = 59;
	[_datePicker setMaxDate:[gregorian dateFromComponents:maxComponents]];

	_nowButton = [NSButton buttonWithTitle:@"Now"
									 target:self
									 action:@selector(onNow:)];
	[_nowButton setBezelStyle:NSBezelStyleRounded];

	NSStackView *pickerRow = macmodal_create_hstack(@[ _datePicker, _nowButton ], 10.0);
	[grid addRowWithViews:@[
		macmodal_create_label(@"Date/Time:", NSTextAlignmentRight, nil),
		pickerRow
	]];

	NSStackView *actionRow = macmodal_create_ok_cancel_row(self, @selector(onOK:), @selector(onCancel:));

	NSStackView *rootStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
	rootStack.orientation = NSUserInterfaceLayoutOrientationVertical;
	rootStack.alignment = NSLayoutAttributeLeading;
	rootStack.spacing = 14.0;
	rootStack.translatesAutoresizingMaskIntoConstraints = NO;
	[rootStack addArrangedSubview:grid];
	[rootStack addArrangedSubview:macmodal_create_separator()];
	[rootStack addArrangedSubview:actionRow];
	[actionRow.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor].active = YES;

	NSView *contentView = [_panel contentView];
	[contentView addSubview:rootStack];
	[NSLayoutConstraint activateConstraints:@[
		[rootStack.topAnchor constraintEqualToAnchor:contentView.topAnchor constant:18.0],
		[rootStack.leadingAnchor constraintEqualToAnchor:contentView.leadingAnchor constant:20.0],
		[rootStack.trailingAnchor constraintEqualToAnchor:contentView.trailingAnchor constant:-20.0],
		[rootStack.bottomAnchor constraintEqualToAnchor:contentView.bottomAnchor constant:-16.0],
	]];

	[_panel layoutIfNeeded];
	[_panel setContentSize:contentView.fittingSize];
}

/// 현재 `np2cfg.calendar` 및 가상/실제 시계 값을 UI에 반영한다.
- (void)loadConfiguration {
	BOOL isVirtual = (np2cfg.calendar == 0);
	[_modeRadios[0] setState:(isVirtual ? NSControlStateValueOff : NSControlStateValueOn)];
	[_modeRadios[1] setState:(isVirtual ? NSControlStateValueOn : NSControlStateValueOff)];

	UINT8 bcd[6];
	if (isVirtual) {
		calendar_getvir(bcd);
	} else {
		calendar_getreal(bcd);
	}
	[_datePicker setDateValue:dateFromCalendarBcd(bcd)];
	[self syncControlAvailability];
}

/// 가상 시계 선택 여부에 따라 날짜 선택기와 `Now` 버튼 활성 상태를 갱신한다.
- (void)syncControlAvailability {
	BOOL isVirtual = ([_modeRadios[1] state] == NSControlStateValueOn);
	[_datePicker setEnabled:isVirtual];
	[_nowButton setEnabled:isVirtual];
}

- (void)onModeChanged:(id)sender {
	(void)sender;
	[self syncControlAvailability];
}

- (void)onNow:(id)sender {
	(void)sender;
	UINT8 bcd[6];
	calendar_getreal(bcd);
	[_datePicker setDateValue:dateFromCalendarBcd(bcd)];
}

- (void)onOK:(id)sender {
	(void)sender;
	[self applyConfiguration];
	[NSApp stopModalWithCode:NSModalResponseOK];
}

- (void)onCancel:(id)sender {
	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseCancel];
}

/// 선택된 캘린더 모드와 가상 시계 시각을 에뮬레이터에 반영한다.
- (void)applyConfiguration {
	BOOL isVirtual = ([_modeRadios[1] state] == NSControlStateValueOn);
	UINT8 newCalendarMode = isVirtual ? 0 : 1;
	BOOL changed = (np2cfg.calendar != newCalendarMode);
	np2cfg.calendar = newCalendarMode;

	if (isVirtual) {
		NSCalendar *gregorian = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
		NSCalendarUnit units = (NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
								NSCalendarUnitWeekday | NSCalendarUnitHour |
								NSCalendarUnitMinute | NSCalendarUnitSecond);
		NSDateComponents *components = [gregorian components:units fromDate:[_datePicker dateValue]];

		UINT8 bcd[6];
		bcd[0] = encodeBcdByte((int)(components.year % 100));
		int pcWeekday = (int)((components.weekday - 1) % 7);
		bcd[1] = (UINT8)((((int)components.month & 0x0f) << 4) | (pcWeekday & 0x07));
		bcd[2] = encodeBcdByte((int)components.day);
		bcd[3] = encodeBcdByte((int)components.hour);
		bcd[4] = encodeBcdByte((int)components.minute);
		bcd[5] = encodeBcdByte((int)components.second);
		calendar_set(bcd);
		changed = YES;
	}

	if (changed) {
		sysmng_update(SYS_UPDATECFG);
	}
}

- (void)runModal {
	macmodal_run_panel(_panel);
	[_panel close];
}

@end

void macdlg_calendar(void) {
	if (!macmodal_enter()) {
		return;
	}
	@autoreleasepool {
		NP2CalendarDialogController *controller = [[NP2CalendarDialogController alloc] init];
		[controller runModal];
	}
	macmodal_leave(FALSE);
}
