/**
 * @file	maccfgdlg.m
 * @brief	macOS Cocoa 네이티브 Preferences(Configure) 대화상자 구현
 */

#include "compiler.h"
#include "maccfgdlg.h"
#include "macmodal.h"
#include <common/strres.h>
#include "np2.h"
#include "sysmng.h"
#include <pccore.h>

enum {
	MACCFG_MULT_MIN	= 1,
	MACCFG_MULT_MAX	= 100,
	MACCFG_LATENCY_MIN	= 40		/* 출력 대기열이 낼 수 있는 가장 짧은 지연(ms) */
};

/// Preferences 대화상자의 컨트롤 상태 및 반영 로직을 관리하는 컨트롤러.
@interface NP2ConfigureDialogController : NSObject
@property (strong) NSPanel *panel;
@property (strong) NSArray<NSButton *> *baseClockRadios;
@property (strong) NSSlider *multipleSlider;
@property (strong) NSTextField *multipleLabel;
@property (strong) NSTextField *totalClockLabel;
@property (strong) NSArray<NSButton *> *architectureRadios;
@property (strong) NSArray<NSButton *> *soundRateRadios;
@property (strong) NSSlider *soundBufferSlider;
@property (strong) NSTextField *soundBufferLabel;
@property (strong) NSButton *resumeCheckbox;
@end

@implementation NP2ConfigureDialogController

/// 현재 설정값(`np2cfg`, `np2oscfg`)으로 Preferences 대화상자를 초기화한다.
///
/// - Returns: 초기화된 컨트롤러 인스턴스.
- (instancetype)init {

	self = [super init];
	if (self == nil) {
		return nil;
	}

	NSFont *numericFont = [NSFont monospacedDigitSystemFontOfSize:[NSFont systemFontSize] weight:NSFontWeightRegular];

	NSInteger initialClockIndex = (np2cfg.baseclock < ((PCBASECLOCK25 + PCBASECLOCK20) / 2)) ? 0 : 1;
	_baseClockRadios = macmodal_create_radios(@[@"1.9968MHz", @"2.4576MHz"],
											  initialClockIndex,
											  self,
											  @selector(baseClockChanged:));
	NSStackView *baseClockGroup = macmodal_create_hstack(_baseClockRadios, 14.0);

	UINT initialMultiple = np2cfg.multiple;
	if (initialMultiple < MACCFG_MULT_MIN) {
		initialMultiple = MACCFG_MULT_MIN;
	} else if (initialMultiple > MACCFG_MULT_MAX) {
		initialMultiple = MACCFG_MULT_MAX;
	}
	_multipleSlider = macmodal_create_slider(MACCFG_MULT_MIN,
											 MACCFG_MULT_MAX,
											 (double)initialMultiple,
											 self,
											 @selector(multipleChanged:));
	[_multipleSlider.widthAnchor constraintEqualToConstant:170.0].active = YES;
	_multipleLabel = macmodal_create_label(@"", NSTextAlignmentLeft, numericFont);
	[_multipleLabel.widthAnchor constraintEqualToConstant:44.0].active = YES;
	_totalClockLabel = macmodal_create_label(@"", NSTextAlignmentRight, numericFont);
	[_totalClockLabel.widthAnchor constraintEqualToConstant:96.0].active = YES;
	NSStackView *multipleRow = macmodal_create_hstack(@[_multipleSlider, _multipleLabel, _totalClockLabel], 8.0);

	NSInteger initialModelIndex = 1;
	if (!milstr_cmp(np2cfg.model, str_VM)) {
		initialModelIndex = 0;
	} else if (!milstr_cmp(np2cfg.model, str_EPSON)) {
		initialModelIndex = 2;
	}
	_architectureRadios = macmodal_create_radios(@[@"PC-9801VM", @"PC-9801VX", @"PC-286"],
												 initialModelIndex,
												 self,
												 @selector(architectureChanged:));
	NSStackView *architectureGroup = macmodal_create_hstack(_architectureRadios, 14.0);

	NSInteger initialRateIndex = 2;
	if (np2cfg.samplingrate < ((11025 + 22050) / 2)) {
		initialRateIndex = 0;
	} else if (np2cfg.samplingrate < ((22050 + 44100) / 2)) {
		initialRateIndex = 1;
	} else if (np2cfg.samplingrate >= ((44100 + 48000) / 2)) {
		initialRateIndex = 3;
	}
	_soundRateRadios = macmodal_create_radios(@[@"11KHz", @"22KHz", @"44KHz", @"48KHz"],
											  initialRateIndex,
											  self,
											  @selector(soundRateChanged:));
	NSStackView *soundRateGroup = macmodal_create_hstack(_soundRateRadios, 12.0);

	UINT initialDelay = np2cfg.delayms;
	if (initialDelay < MACCFG_LATENCY_MIN) {
		initialDelay = MACCFG_LATENCY_MIN;
	} else if (initialDelay > 1000) {
		initialDelay = 1000;
	}
	_soundBufferSlider = macmodal_create_slider(MACCFG_LATENCY_MIN, 1000, (double)initialDelay, self, @selector(soundBufferChanged:));
	[_soundBufferSlider.widthAnchor constraintEqualToConstant:210.0].active = YES;
	_soundBufferLabel = macmodal_create_label(@"", NSTextAlignmentRight, numericFont);
	[_soundBufferLabel.widthAnchor constraintEqualToConstant:56.0].active = YES;
	NSStackView *soundBufferRow = macmodal_create_hstack(@[_soundBufferSlider, _soundBufferLabel], 8.0);

	_resumeCheckbox = macmodal_create_checkbox(@"Resume", (np2oscfg.resume != 0), nil, nil);
	NSStackView *buttonRow = macmodal_create_ok_cancel_row(self, @selector(confirmDialog:), @selector(cancelDialog:));

	NSGridView *gridView = macmodal_create_form_grid();
	macmodal_grid_add_section_header(gridView, @"CPU");
	[gridView addRowWithViews:@[macmodal_create_label(@"Base:", NSTextAlignmentRight, nil), baseClockGroup]];
	[gridView addRowWithViews:@[macmodal_create_label(@"Multiple:", NSTextAlignmentRight, nil), multipleRow]];
	macmodal_grid_add_separator(gridView);

	macmodal_grid_add_section_header(gridView, @"Architecture");
	[gridView addRowWithViews:@[macmodal_create_label(@"Model:", NSTextAlignmentRight, nil), architectureGroup]];
	macmodal_grid_add_separator(gridView);

	macmodal_grid_add_section_header(gridView, @"Sound");
	[gridView addRowWithViews:@[macmodal_create_label(@"Rate:", NSTextAlignmentRight, nil), soundRateGroup]];
	[gridView addRowWithViews:@[macmodal_create_label(@"Buffer:", NSTextAlignmentRight, nil), soundBufferRow]];
	macmodal_grid_add_separator(gridView);

	[gridView addRowWithViews:@[NSGridCell.emptyContentView, _resumeCheckbox]];

	NSGridRow *footerRow = [gridView addRowWithViews:@[buttonRow, NSGridCell.emptyContentView]];
	[footerRow mergeCellsInRange:NSMakeRange(0, 2)];
	footerRow.topPadding = 8.0;
	[gridView cellForView:buttonRow].xPlacement = NSGridCellPlacementFill;

	[self refreshClockLabels];
	[self refreshBufferLabel];

	NSView *containerView = [[NSView alloc] initWithFrame:NSZeroRect];
	[containerView addSubview:gridView];
	[NSLayoutConstraint activateConstraints:@[
		[gridView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:18.0],
		[gridView.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-18.0],
		[gridView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:20.0],
		[gridView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-20.0]
	]];
	[containerView layoutSubtreeIfNeeded];

	NSSize fittingSize = containerView.fittingSize;
	NSSize panelSize = NSMakeSize(MAX(fittingSize.width, 460.0), fittingSize.height);
	containerView.frame = NSMakeRect(0.0, 0.0, panelSize.width, panelSize.height);

	_panel = macmodal_create_panel(@"Preferences", panelSize);
	_panel.contentView = containerView;
	return self;
}

/// CPU 기본 클럭 및 배율 슬라이더 값을 바탕으로 총 클럭 표시 라벨을 갱신한다.
- (void)refreshClockLabels {

	UINT multiple = (UINT)llround(_multipleSlider.doubleValue);
	if (multiple < MACCFG_MULT_MIN) {
		multiple = MACCFG_MULT_MIN;
	} else if (multiple > MACCFG_MULT_MAX) {
		multiple = MACCFG_MULT_MAX;
	}
	_multipleLabel.stringValue = [NSString stringWithFormat:@"x%u", multiple];

	UINT32 baseClock = (_baseClockRadios[0].state == NSControlStateValueOn)
		? (PCBASECLOCK20 / 100)
		: (PCBASECLOCK25 / 100);
	UINT32 totalClock = baseClock * multiple;
	_totalClockLabel.stringValue = [NSString stringWithFormat:@"%u.%04uMHz",
									(unsigned int)(totalClock / 10000),
									(unsigned int)(totalClock % 10000)];
}

/// 사운드 버퍼 슬라이더 값을 밀리초 라벨에 반영한다.
- (void)refreshBufferLabel {

	UINT bufferMilliseconds = (UINT)llround(_soundBufferSlider.doubleValue);
	if (bufferMilliseconds < MACCFG_LATENCY_MIN) {
		bufferMilliseconds = MACCFG_LATENCY_MIN;
	} else if (bufferMilliseconds > 1000) {
		bufferMilliseconds = 1000;
	}
	_soundBufferLabel.stringValue = [NSString stringWithFormat:@"%ums", bufferMilliseconds];
}

- (void)selectRadioInGroup:(NSArray<NSButton *> *)radios button:(NSButton *)selectedButton {

	for (NSButton *button in radios) {
		button.state = (button == selectedButton) ? NSControlStateValueOn : NSControlStateValueOff;
	}
}

- (void)baseClockChanged:(NSButton *)sender {

	[self selectRadioInGroup:_baseClockRadios button:sender];
	[self refreshClockLabels];
}

- (void)multipleChanged:(NSSlider *)sender {

	sender.doubleValue = (double)llround(sender.doubleValue);
	[self refreshClockLabels];
}

- (void)architectureChanged:(NSButton *)sender {

	[self selectRadioInGroup:_architectureRadios button:sender];
}

- (void)soundRateChanged:(NSButton *)sender {

	[self selectRadioInGroup:_soundRateRadios button:sender];
}

- (void)soundBufferChanged:(NSSlider *)sender {

	sender.doubleValue = (double)llround(sender.doubleValue);
	[self refreshBufferLabel];
}

- (void)confirmDialog:(id)sender {

	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseOK];
}

- (void)cancelDialog:(id)sender {

	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseCancel];
}

/// UI에서 편집한 설정을 `np2cfg` / `np2oscfg` 에 반영한다.
- (void)applyConfiguration {

	UINT updateFlags = 0;

	UINT targetBaseClock = (_baseClockRadios[0].state == NSControlStateValueOn)
		? PCBASECLOCK20
		: PCBASECLOCK25;
	if (np2cfg.baseclock != targetBaseClock) {
		np2cfg.baseclock = targetBaseClock;
		updateFlags |= SYS_UPDATECFG | SYS_UPDATECLOCK;
	}

	UINT targetMultiple = (UINT)llround(_multipleSlider.doubleValue);
	if (targetMultiple < MACCFG_MULT_MIN) {
		targetMultiple = MACCFG_MULT_MIN;
	} else if (targetMultiple > MACCFG_MULT_MAX) {
		targetMultiple = MACCFG_MULT_MAX;
	}
	if (np2cfg.multiple != targetMultiple) {
		np2cfg.multiple = targetMultiple;
		updateFlags |= SYS_UPDATECFG | SYS_UPDATECLOCK;
	}

	const OEMCHAR *targetModel = str_VX;
	if (_architectureRadios[0].state == NSControlStateValueOn) {
		targetModel = str_VM;
	} else if (_architectureRadios[2].state == NSControlStateValueOn) {
		targetModel = str_EPSON;
	}
	if (milstr_cmp(np2cfg.model, targetModel)) {
		milstr_ncpy(np2cfg.model, targetModel, NELEMENTS(np2cfg.model));
		updateFlags |= SYS_UPDATECFG;
	}

	UINT targetRate = 44100;
	if (_soundRateRadios[0].state == NSControlStateValueOn) {
		targetRate = 11025;
	} else if (_soundRateRadios[1].state == NSControlStateValueOn) {
		targetRate = 22050;
	} else if (_soundRateRadios[3].state == NSControlStateValueOn) {
		targetRate = 48000;
	}
	if (np2cfg.samplingrate != targetRate) {
		np2cfg.samplingrate = targetRate;
		updateFlags |= SYS_UPDATECFG | SYS_UPDATERATE;
		soundrenewal = 1;
	}

	UINT targetDelay = (UINT)llround(_soundBufferSlider.doubleValue);
	if (targetDelay < MACCFG_LATENCY_MIN) {
		targetDelay = MACCFG_LATENCY_MIN;
	} else if (targetDelay > 1000) {
		targetDelay = 1000;
	}
	if (np2cfg.delayms != (UINT16)targetDelay) {
		np2cfg.delayms = (UINT16)targetDelay;
		updateFlags |= SYS_UPDATECFG | SYS_UPDATESBUF;
		soundrenewal = 1;
	}

	UINT8 targetResume = (_resumeCheckbox.state == NSControlStateValueOn) ? 1 : 0;
	if (np2oscfg.resume != targetResume) {
		np2oscfg.resume = targetResume;
		updateFlags |= SYS_UPDATEOSCFG;
	}

	sysmng_update(updateFlags);
}

@end

void macdlg_cfg(void) {

	if (!macmodal_enter()) {
		return;
	}
	NP2ConfigureDialogController *controller = [[NP2ConfigureDialogController alloc] init];
	if (macmodal_run_panel(controller.panel) == NSModalResponseOK) {
		[controller applyConfiguration];
	}
	macmodal_leave(FALSE);
}
