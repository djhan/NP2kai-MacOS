/**
 * @file	macsnddlg.m
 * @brief	Cocoa 사운드 볼륨 및 Seek 사운드 설정 대화상자 구현
 */

#include <compiler.h>
#include <pccore.h>
#include <sound/fmboard.h>
#include <sysmng.h>

#import <Cocoa/Cocoa.h>

#import "macmodal.h"
#import "macsnddlg.h"

/// 사운드 볼륨 및 Seek 사운드 설정 대화상자 컨트롤러.
@interface NP2SoundDialogController : NSObject {
@private
	NSPanel		*_panel;
	NSSlider	*_masterSlider;
	NSTextField	*_masterValueLabel;
	NSSlider	*_fmSlider;
	NSTextField	*_fmValueLabel;
	NSSlider	*_ssgSlider;
	NSTextField	*_ssgValueLabel;
	NSSlider	*_adpcmSlider;
	NSTextField	*_adpcmValueLabel;
	NSSlider	*_pcmSlider;
	NSTextField	*_pcmValueLabel;
	NSSlider	*_rhythmSlider;
	NSTextField	*_rhythmValueLabel;
	NSButton	*_seekEnableCheck;
	NSSlider	*_seekSlider;
	NSTextField	*_seekValueLabel;

	UINT8		_savedMaster;
	UINT8		_savedFm;
	UINT8		_savedSsg;
	UINT8		_savedAdpcm;
	UINT8		_savedPcm;
	UINT8		_savedRhythm;
	UINT8		_savedSeekEnable;
	UINT8		_savedSeekVolume;
}

/// 대화상자를 구성해 모달로 실행한다.
- (void)runModal;

@end

@implementation NP2SoundDialogController

- (instancetype)init {
	self = [super init];
	if (self) {
		[self snapshotConfiguration];
		[self buildPanel];
		[self refreshControlsFromConfig];
	}
	return self;
}

/// 취소 시 복원할 수 있도록 초기 사운드 설정 값을 백업한다.
- (void)snapshotConfiguration {
	_savedMaster = np2cfg.vol_master;
	_savedFm = np2cfg.vol_fm;
	_savedSsg = np2cfg.vol_ssg;
	_savedAdpcm = np2cfg.vol_adpcm;
	_savedPcm = np2cfg.vol_pcm;
	_savedRhythm = np2cfg.vol_rhythm;
	_savedSeekEnable = np2cfg.MOTOR;
	_savedSeekVolume = np2cfg.MOTORVOL;
}

/// 슬라이더와 수치 라벨 행을 `NSGridView`에 추가한다.
- (void)addVolumeRowToGrid:(NSGridView *)grid
					 title:(NSString *)title
				  minValue:(double)minValue
				  maxValue:(double)maxValue
				 outSlider:(NSSlider * __strong *)outSlider
			 outValueLabel:(NSTextField * __strong *)outValueLabel
					action:(SEL)action {
	NSSlider *slider = macmodal_create_slider(minValue, maxValue, minValue, self, action);
	[slider setContinuous:YES];
	[slider.widthAnchor constraintEqualToConstant:210.0].active = YES;

	NSTextField *valueLabel = macmodal_create_label(@"0", NSTextAlignmentRight,
													[NSFont monospacedDigitSystemFontOfSize:[NSFont systemFontSize]
																					 weight:NSFontWeightRegular]);
	[valueLabel.widthAnchor constraintEqualToConstant:44.0].active = YES;

	NSStackView *rowStack = macmodal_create_hstack(@[ slider, valueLabel ], 10.0);
	[grid addRowWithViews:@[
		macmodal_create_label(title, NSTextAlignmentRight, nil),
		rowStack
	]];

	*outSlider = slider;
	*outValueLabel = valueLabel;
}

/// 사운드 설정 모달 패널과 모든 슬라이더 컨트롤을 생성한다.
- (void)buildPanel {
	_panel = macmodal_create_panel(@"Sound Options", NSMakeSize(440, 360));

	NSGridView *grid = macmodal_create_form_grid();
	macmodal_grid_add_section_header(grid, @"Mixer Volume");

	[self addVolumeRowToGrid:grid title:@"Master (%):" minValue:0.0 maxValue:100.0
				   outSlider:&_masterSlider outValueLabel:&_masterValueLabel action:@selector(onVolumeChanged:)];
	[self addVolumeRowToGrid:grid title:@"FM:" minValue:0.0 maxValue:128.0
				   outSlider:&_fmSlider outValueLabel:&_fmValueLabel action:@selector(onVolumeChanged:)];
	[self addVolumeRowToGrid:grid title:@"PSG:" minValue:0.0 maxValue:128.0
				   outSlider:&_ssgSlider outValueLabel:&_ssgValueLabel action:@selector(onVolumeChanged:)];
	[self addVolumeRowToGrid:grid title:@"ADPCM:" minValue:0.0 maxValue:128.0
				   outSlider:&_adpcmSlider outValueLabel:&_adpcmValueLabel action:@selector(onVolumeChanged:)];
	[self addVolumeRowToGrid:grid title:@"PCM:" minValue:0.0 maxValue:128.0
				   outSlider:&_pcmSlider outValueLabel:&_pcmValueLabel action:@selector(onVolumeChanged:)];
	[self addVolumeRowToGrid:grid title:@"Rhythm:" minValue:0.0 maxValue:128.0
				   outSlider:&_rhythmSlider outValueLabel:&_rhythmValueLabel action:@selector(onVolumeChanged:)];

	macmodal_grid_add_separator(grid);
	macmodal_grid_add_section_header(grid, @"FDD Seek Sound");

	_seekEnableCheck = macmodal_create_checkbox(@"Enable FDD Seek Sound", NO, self, @selector(onVolumeChanged:));
	[grid addRowWithViews:@[ [NSView new], _seekEnableCheck ]];

	[self addVolumeRowToGrid:grid title:@"Seek (%):" minValue:0.0 maxValue:100.0
				   outSlider:&_seekSlider outValueLabel:&_seekValueLabel action:@selector(onVolumeChanged:)];

	NSButton *defaultButton = [NSButton buttonWithTitle:@"Default"
												 target:self
												 action:@selector(onDefault:)];
	[defaultButton setBezelStyle:NSBezelStyleRounded];

	NSStackView *actionRow = macmodal_create_ok_cancel_row(self, @selector(onOK:), @selector(onCancel:));
	NSStackView *bottomRow = [[NSStackView alloc] initWithFrame:NSZeroRect];
	bottomRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
	bottomRow.alignment = NSLayoutAttributeCenterY;
	bottomRow.spacing = 12.0;
	[bottomRow addArrangedSubview:defaultButton];
	NSView *spacer = [NSView new];
	[spacer setContentHuggingPriority:1.0 forOrientation:NSLayoutConstraintOrientationHorizontal];
	[bottomRow addArrangedSubview:spacer];
	[bottomRow addArrangedSubview:actionRow];

	NSStackView *rootStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
	rootStack.orientation = NSUserInterfaceLayoutOrientationVertical;
	rootStack.alignment = NSLayoutAttributeLeading;
	rootStack.spacing = 14.0;
	rootStack.translatesAutoresizingMaskIntoConstraints = NO;
	[rootStack addArrangedSubview:grid];
	[rootStack addArrangedSubview:macmodal_create_separator()];
	[rootStack addArrangedSubview:bottomRow];
	[bottomRow.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor].active = YES;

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

/// 현재 `np2cfg` 사운드 값을 슬라이더·라벨 UI에 동기화한다.
- (void)refreshControlsFromConfig {
	[_masterSlider setDoubleValue:MIN(np2cfg.vol_master, 100)];
	[_fmSlider setDoubleValue:MIN(np2cfg.vol_fm, 128)];
	[_ssgSlider setDoubleValue:MIN(np2cfg.vol_ssg, 128)];
	[_adpcmSlider setDoubleValue:MIN(np2cfg.vol_adpcm, 128)];
	[_pcmSlider setDoubleValue:MIN(np2cfg.vol_pcm, 128)];
	[_rhythmSlider setDoubleValue:MIN(np2cfg.vol_rhythm, 128)];
	[_seekEnableCheck setState:(np2cfg.MOTOR ? NSControlStateValueOn : NSControlStateValueOff)];
	[_seekSlider setDoubleValue:MIN(np2cfg.MOTORVOL, 100)];
	[_seekSlider setEnabled:([_seekEnableCheck state] == NSControlStateValueOn)];
	[self updateValueLabels];
}

/// 각 슬라이더의 현재 값을 숫자 라벨에 표시한다.
- (void)updateValueLabels {
	[_masterValueLabel setStringValue:[NSString stringWithFormat:@"%ld%%", (long)[_masterSlider integerValue]]];
	[_fmValueLabel setStringValue:[NSString stringWithFormat:@"%ld", (long)[_fmSlider integerValue]]];
	[_ssgValueLabel setStringValue:[NSString stringWithFormat:@"%ld", (long)[_ssgSlider integerValue]]];
	[_adpcmValueLabel setStringValue:[NSString stringWithFormat:@"%ld", (long)[_adpcmSlider integerValue]]];
	[_pcmValueLabel setStringValue:[NSString stringWithFormat:@"%ld", (long)[_pcmSlider integerValue]]];
	[_rhythmValueLabel setStringValue:[NSString stringWithFormat:@"%ld", (long)[_rhythmSlider integerValue]]];
	[_seekValueLabel setStringValue:[NSString stringWithFormat:@"%ld%%", (long)[_seekSlider integerValue]]];
}

/// 현재 UI 컨트롤 값을 `np2cfg`와 사운드 엔진에 즉시 반영한다.
- (void)applyControlsToEngine {
	np2cfg.vol_master = (UINT8)[_masterSlider integerValue];
	np2cfg.vol_fm = (UINT8)[_fmSlider integerValue];
	np2cfg.vol_ssg = (UINT8)[_ssgSlider integerValue];
	np2cfg.vol_adpcm = (UINT8)[_adpcmSlider integerValue];
	np2cfg.vol_pcm = (UINT8)[_pcmSlider integerValue];
	np2cfg.vol_rhythm = (UINT8)[_rhythmSlider integerValue];
	np2cfg.MOTOR = ([_seekEnableCheck state] == NSControlStateValueOn) ? 1 : 0;
	np2cfg.MOTORVOL = (UINT8)[_seekSlider integerValue];
	fmboard_updatevolume();
}

- (void)onVolumeChanged:(id)sender {
	(void)sender;
	[_seekSlider setEnabled:([_seekEnableCheck state] == NSControlStateValueOn)];
	[self updateValueLabels];
	[self applyControlsToEngine];
}

- (void)onDefault:(id)sender {
	(void)sender;
	np2cfg.vol_master = 100;
	np2cfg.vol_fm = 64;
	np2cfg.vol_ssg = 64;
	np2cfg.vol_adpcm = 64;
	np2cfg.vol_pcm = 64;
	np2cfg.vol_rhythm = 64;
	np2cfg.MOTOR = 0;
	np2cfg.MOTORVOL = 50;
	[self refreshControlsFromConfig];
	fmboard_updatevolume();
}

- (void)onOK:(id)sender {
	(void)sender;
	[self applyControlsToEngine];
	sysmng_update(SYS_UPDATECFG);
	[NSApp stopModalWithCode:NSModalResponseOK];
}

- (void)onCancel:(id)sender {
	(void)sender;
	np2cfg.vol_master = _savedMaster;
	np2cfg.vol_fm = _savedFm;
	np2cfg.vol_ssg = _savedSsg;
	np2cfg.vol_adpcm = _savedAdpcm;
	np2cfg.vol_pcm = _savedPcm;
	np2cfg.vol_rhythm = _savedRhythm;
	np2cfg.MOTOR = _savedSeekEnable;
	np2cfg.MOTORVOL = _savedSeekVolume;
	fmboard_updatevolume();
	[NSApp stopModalWithCode:NSModalResponseCancel];
}

- (void)runModal {
	NSInteger response = macmodal_run_panel(_panel);
	if (response != NSModalResponseOK) {
		np2cfg.vol_master = _savedMaster;
		np2cfg.vol_fm = _savedFm;
		np2cfg.vol_ssg = _savedSsg;
		np2cfg.vol_adpcm = _savedAdpcm;
		np2cfg.vol_pcm = _savedPcm;
		np2cfg.vol_rhythm = _savedRhythm;
		np2cfg.MOTOR = _savedSeekEnable;
		np2cfg.MOTORVOL = _savedSeekVolume;
		fmboard_updatevolume();
	}
	[_panel close];
}

@end

void macdlg_sound(void) {
	if (!macmodal_enter()) {
		return;
	}
	@autoreleasepool {
		NP2SoundDialogController *controller = [[NP2SoundDialogController alloc] init];
		[controller runModal];
	}
	macmodal_leave(FALSE);
}
