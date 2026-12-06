/**
 * @file	macscrdlg.m
 * @brief	macOS Cocoa 네이티브 Screen Option 4탭 대화상자 구현
 */

#include "compiler.h"
#include "macscrdlg.h"
#include "macmodal.h"
#include <common/strres.h>
#include "np2.h"
#include "sysmng.h"
#include <pccore.h>
#include <io/iocore.h>
#include <vram/scrndraw.h>
#include <vram/palettes.h>

/// Screen Option 4탭 대화상자의 컨트롤과 설정 반영을 관리하는 컨트롤러.
@interface NP2ScreenDialogController : NSObject <NSTabViewDelegate>
@property (strong) NSPanel *panel;
@property (strong) NSTabView *tabView;
@property (strong) NSLayoutConstraint *tabViewHeightConstraint;
@property (assign) CGFloat tabChromeHeight;

@property (strong) NSButton *lcdCheckbox;
@property (strong) NSButton *lcdReverseCheckbox;
@property (strong) NSButton *skiplineCheckbox;
@property (strong) NSSlider *skiplightSlider;
@property (strong) NSTextField *skiplightLabel;

@property (strong) NSArray<NSButton *> *gdcRadios;
@property (strong) NSArray<NSButton *> *grcgRadios;
@property (strong) NSButton *color16Checkbox;

@property (strong) NSSlider *tramWaitSlider;
@property (strong) NSTextField *tramWaitLabel;
@property (strong) NSSlider *vramWaitSlider;
@property (strong) NSTextField *vramWaitLabel;
@property (strong) NSSlider *grcgWaitSlider;
@property (strong) NSTextField *grcgWaitLabel;
@property (strong) NSSlider *realPaletteSlider;
@property (strong) NSTextField *realPaletteLabel;

@property (strong) NSButton *scanlineCheckbox;
@property (strong) NSSlider *scanlineRatioSlider;
@property (strong) NSTextField *scanlineRatioLabel;
@property (strong) NSButton *smoothCheckbox;
@end

@implementation NP2ScreenDialogController

/// 현재 설정값으로 Screen Option 4탭 대화상자를 초기화한다.
///
/// - Returns: 초기화된 컨트롤러 인스턴스.
- (instancetype)init {

	self = [super init];
	if (self == nil) {
		return nil;
	}

	NSFont *numericFont = [NSFont monospacedDigitSystemFontOfSize:[NSFont systemFontSize] weight:NSFontWeightRegular];

	NSTabView *tabView = [[NSTabView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 440.0, 240.0)];
	tabView.translatesAutoresizingMaskIntoConstraints = NO;
	[tabView addTabViewItem:[self createVideoTabWithNumericFont:numericFont]];
	[tabView addTabViewItem:[self createChipTab]];
	[tabView addTabViewItem:[self createTimingTabWithNumericFont:numericFont]];
	[tabView addTabViewItem:[self createShadersTabWithNumericFont:numericFont]];

	NSStackView *buttonRow = macmodal_create_ok_cancel_row(self, @selector(confirmDialog:), @selector(cancelDialog:));
	buttonRow.translatesAutoresizingMaskIntoConstraints = NO;

	[self refreshValueLabels];

	CGFloat maxTabWidth = 0.0;
	for (NSTabViewItem *tabItem in tabView.tabViewItems) {
		[tabItem.view layoutSubtreeIfNeeded];
		NSSize tabSize = tabItem.view.fittingSize;
		maxTabWidth = MAX(maxTabWidth, tabSize.width);
	}

	CGFloat initialContentHeight = ceil(tabView.selectedTabViewItem.view.fittingSize.height);
	_tabViewHeightConstraint = [tabView.heightAnchor constraintEqualToConstant:initialContentHeight + 48.0];
	_tabViewHeightConstraint.priority = NSLayoutPriorityRequired - 1;

	NSView *containerView = [[NSView alloc] initWithFrame:NSZeroRect];
	[containerView addSubview:tabView];
	[containerView addSubview:buttonRow];
	[NSLayoutConstraint activateConstraints:@[
		[tabView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:16.0],
		[tabView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:20.0],
		[tabView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-20.0],
		[tabView.widthAnchor constraintGreaterThanOrEqualToConstant:MAX(maxTabWidth + 24.0, 440.0)],
		_tabViewHeightConstraint,
		[buttonRow.topAnchor constraintEqualToAnchor:tabView.bottomAnchor constant:14.0],
		[buttonRow.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:20.0],
		[buttonRow.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-20.0],
		[buttonRow.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-16.0]
	]];
	[containerView layoutSubtreeIfNeeded];

	NSSize fittingSize = containerView.fittingSize;
	NSSize panelSize = NSMakeSize(MAX(fittingSize.width, 460.0), fittingSize.height);
	containerView.frame = NSMakeRect(0.0, 0.0, panelSize.width, panelSize.height);

	_panel = macmodal_create_panel(@"Screen Option", panelSize);
	_panel.contentView = containerView;

	CGFloat chromeHeight = tabView.bounds.size.height - tabView.contentRect.size.height;
	_tabChromeHeight = (chromeHeight >= 24.0) ? ceil(chromeHeight) : 44.0;
	_tabView = tabView;
	macmodal_resize_panel_for_tab(_panel,
								  _tabView,
								  _tabViewHeightConstraint,
								  _tabView.selectedTabViewItem.view,
								  _tabChromeHeight,
								  NO);
	_tabView.delegate = self;
	return self;
}

- (void)tabView:(NSTabView *)tabView didSelectTabViewItem:(NSTabViewItem *)tabViewItem {

	macmodal_resize_panel_for_tab(_panel,
								  tabView,
								  _tabViewHeightConstraint,
								  tabViewItem.view,
								  _tabChromeHeight,
								  YES);
}

- (NSStackView *)createSliderControlsWithMinValue:(double)minValue
										 maxValue:(double)maxValue
									 currentValue:(double)currentValue
									  numericFont:(NSFont *)numericFont
										 unitText:(NSString *)unitText
										outSlider:(NSSlider * __strong *)outSlider
										 outLabel:(NSTextField * __strong *)outLabel {

	NSSlider *slider = macmodal_create_slider(minValue, maxValue, currentValue, self, @selector(sliderValueChanged:));
	[slider.widthAnchor constraintEqualToConstant:210.0].active = YES;

	NSTextField *valueLabel = macmodal_create_label(@"", NSTextAlignmentRight, numericFont);
	[valueLabel.widthAnchor constraintEqualToConstant:36.0].active = YES;

	NSMutableArray<NSView *> *views = [NSMutableArray arrayWithObjects:slider, valueLabel, nil];
	if (unitText != nil) {
		[views addObject:macmodal_create_label(unitText, NSTextAlignmentLeft, nil)];
	}
	*outSlider = slider;
	*outLabel = valueLabel;
	return macmodal_create_hstack(views, 8.0);
}

- (NSTabViewItem *)createVideoTabWithNumericFont:(NSFont *)numericFont {

	_lcdCheckbox = macmodal_create_checkbox(@"Liquid Crystal Display",
											(np2cfg.LCD_MODE & 1) != 0,
											self,
											@selector(lcdModeChanged:));
	_lcdReverseCheckbox = macmodal_create_checkbox(@"Reverse",
												   (np2cfg.LCD_MODE & 2) != 0,
												   nil,
												   nil);
	_lcdReverseCheckbox.enabled = (_lcdCheckbox.state == NSControlStateValueOn);

	NSStackView *reverseRow = [NSStackView stackViewWithViews:@[_lcdReverseCheckbox]];
	reverseRow.edgeInsets = NSEdgeInsetsMake(0.0, 20.0, 0.0, 0.0);

	_skiplineCheckbox = macmodal_create_checkbox(@"Use skipline revisions", (np2cfg.skipline != 0), nil, nil);

	NSSlider *ratioSlider = nil;
	NSTextField *ratioLabel = nil;
	NSStackView *ratioControls = [self createSliderControlsWithMinValue:0
															   maxValue:255
														   currentValue:(double)np2cfg.skiplight
															numericFont:numericFont
															   unitText:nil
															  outSlider:&ratioSlider
															   outLabel:&ratioLabel];
	_skiplightSlider = ratioSlider;
	_skiplightLabel = ratioLabel;

	NSGridView *gridView = macmodal_create_form_grid();
	macmodal_grid_add_section_header(gridView, @"Display");
	[gridView addRowWithViews:@[NSGridCell.emptyContentView, _lcdCheckbox]];
	[gridView addRowWithViews:@[NSGridCell.emptyContentView, reverseRow]];
	macmodal_grid_add_separator(gridView);
	macmodal_grid_add_section_header(gridView, @"Skipline");
	[gridView addRowWithViews:@[NSGridCell.emptyContentView, _skiplineCheckbox]];
	[gridView addRowWithViews:@[macmodal_create_label(@"Ratio:", NSTextAlignmentRight, nil), ratioControls]];

	NSTabViewItem *tabItem = [[NSTabViewItem alloc] initWithIdentifier:@"video"];
	tabItem.label = @"Video";
	tabItem.view = macmodal_wrap_tab_content(gridView, NSEdgeInsetsMake(16.0, 18.0, 16.0, 18.0));
	return tabItem;
}

- (NSTabViewItem *)createChipTab {

	_gdcRadios = macmodal_create_radios(@[@"uPD7220", @"uPD72020"],
										np2cfg.uPD72020 ? 1 : 0,
										self,
										@selector(gdcChanged:));
	_grcgRadios = macmodal_create_radios(@[@"None", @"GRCG", @"GRCG+", @"EGC"],
										 (NSInteger)(np2cfg.grcg & 3),
										 self,
										 @selector(grcgChanged:));
	_color16Checkbox = macmodal_create_checkbox(@"Enable 16color (PC-9801-24)", (np2cfg.color16 != 0), nil, nil);

	NSGridView *gridView = macmodal_create_form_grid();
	macmodal_grid_add_section_header(gridView, @"GDC");
	[gridView addRowWithViews:@[
		macmodal_create_label(@"Chip:", NSTextAlignmentRight, nil),
		macmodal_create_hstack(_gdcRadios, 18.0)
	]];
	macmodal_grid_add_separator(gridView);

	macmodal_grid_add_section_header(gridView, @"Graphic Charger");
	[gridView addRowWithViews:@[
		macmodal_create_label(@"Mode:", NSTextAlignmentRight, nil),
		macmodal_create_hstack(_grcgRadios, 14.0)
	]];
	macmodal_grid_add_separator(gridView);

	[gridView addRowWithViews:@[NSGridCell.emptyContentView, _color16Checkbox]];

	NSTabViewItem *tabItem = [[NSTabViewItem alloc] initWithIdentifier:@"chip"];
	tabItem.label = @"Chip";
	tabItem.view = macmodal_wrap_tab_content(gridView, NSEdgeInsetsMake(16.0, 18.0, 16.0, 18.0));
	return tabItem;
}

- (NSTabViewItem *)createTimingTabWithNumericFont:(NSFont *)numericFont {

	NSSlider *tramSlider = nil;
	NSTextField *tramLabel = nil;
	NSStackView *tramControls = [self createSliderControlsWithMinValue:0
															  maxValue:48
														  currentValue:(double)np2cfg.wait[0]
														   numericFont:numericFont
															  unitText:@"clock"
															 outSlider:&tramSlider
															  outLabel:&tramLabel];
	_tramWaitSlider = tramSlider;
	_tramWaitLabel = tramLabel;

	NSSlider *vramSlider = nil;
	NSTextField *vramLabel = nil;
	NSStackView *vramControls = [self createSliderControlsWithMinValue:0
															  maxValue:48
														  currentValue:(double)np2cfg.wait[2]
														   numericFont:numericFont
															  unitText:@"clock"
															 outSlider:&vramSlider
															  outLabel:&vramLabel];
	_vramWaitSlider = vramSlider;
	_vramWaitLabel = vramLabel;

	NSSlider *grcgSlider = nil;
	NSTextField *grcgLabel = nil;
	NSStackView *grcgControls = [self createSliderControlsWithMinValue:0
															  maxValue:48
														  currentValue:(double)np2cfg.wait[4]
														   numericFont:numericFont
															  unitText:@"clock"
															 outSlider:&grcgSlider
															  outLabel:&grcgLabel];
	_grcgWaitSlider = grcgSlider;
	_grcgWaitLabel = grcgLabel;

	NSSlider *realPalSlider = nil;
	NSTextField *realPalLabel = nil;
	NSStackView *realPalControls = [self createSliderControlsWithMinValue:0
																 maxValue:64
															 currentValue:(double)np2cfg.realpal
															  numericFont:numericFont
																 unitText:nil
																outSlider:&realPalSlider
																 outLabel:&realPalLabel];
	_realPaletteSlider = realPalSlider;
	_realPaletteLabel = realPalLabel;

	NSGridView *gridView = macmodal_create_form_grid();
	macmodal_grid_add_section_header(gridView, @"Wait");
	[gridView addRowWithViews:@[macmodal_create_label(@"T-RAM:", NSTextAlignmentRight, nil), tramControls]];
	[gridView addRowWithViews:@[macmodal_create_label(@"V-RAM:", NSTextAlignmentRight, nil), vramControls]];
	[gridView addRowWithViews:@[macmodal_create_label(@"GRCG:", NSTextAlignmentRight, nil), grcgControls]];
	macmodal_grid_add_separator(gridView);
	macmodal_grid_add_section_header(gridView, @"RealPalettes");
	[gridView addRowWithViews:@[macmodal_create_label(@"Adjust:", NSTextAlignmentRight, nil), realPalControls]];

	NSTabViewItem *tabItem = [[NSTabViewItem alloc] initWithIdentifier:@"timing"];
	tabItem.label = @"Timing";
	tabItem.view = macmodal_wrap_tab_content(gridView, NSEdgeInsetsMake(16.0, 18.0, 16.0, 18.0));
	return tabItem;
}

- (NSTabViewItem *)createShadersTabWithNumericFont:(NSFont *)numericFont {

	_scanlineCheckbox = macmodal_create_checkbox(@"Scanlines", (np2oscfg.SCANLINE & 1) != 0, nil, nil);

	NSSlider *scanSlider = nil;
	NSTextField *scanLabel = nil;
	NSStackView *scanControls = [self createSliderControlsWithMinValue:0
															  maxValue:100
														  currentValue:(double)np2oscfg.SCANPCT
														   numericFont:numericFont
															  unitText:@"%"
															 outSlider:&scanSlider
															  outLabel:&scanLabel];
	_scanlineRatioSlider = scanSlider;
	_scanlineRatioLabel = scanLabel;

	_smoothCheckbox = macmodal_create_checkbox(@"Smooth (Sharp Bilinear)", (np2oscfg.SMOOTH & 1) != 0, nil, nil);

	NSGridView *gridView = macmodal_create_form_grid();
	macmodal_grid_add_section_header(gridView, @"Scanlines");
	[gridView addRowWithViews:@[NSGridCell.emptyContentView, _scanlineCheckbox]];
	[gridView addRowWithViews:@[macmodal_create_label(@"Ratio:", NSTextAlignmentRight, nil), scanControls]];
	macmodal_grid_add_separator(gridView);
	macmodal_grid_add_section_header(gridView, @"Filtering");
	[gridView addRowWithViews:@[NSGridCell.emptyContentView, _smoothCheckbox]];

	NSTabViewItem *tabItem = [[NSTabViewItem alloc] initWithIdentifier:@"shaders"];
	tabItem.label = @"Shaders";
	tabItem.view = macmodal_wrap_tab_content(gridView, NSEdgeInsetsMake(16.0, 18.0, 16.0, 18.0));
	return tabItem;
}

- (void)refreshValueLabels {

	_skiplightLabel.stringValue = [NSString stringWithFormat:@"%ld", (long)llround(_skiplightSlider.doubleValue)];
	_tramWaitLabel.stringValue = [NSString stringWithFormat:@"%ld", (long)llround(_tramWaitSlider.doubleValue)];
	_vramWaitLabel.stringValue = [NSString stringWithFormat:@"%ld", (long)llround(_vramWaitSlider.doubleValue)];
	_grcgWaitLabel.stringValue = [NSString stringWithFormat:@"%ld", (long)llround(_grcgWaitSlider.doubleValue)];
	_realPaletteLabel.stringValue = [NSString stringWithFormat:@"%ld", (long)(llround(_realPaletteSlider.doubleValue) - 32)];
	_scanlineRatioLabel.stringValue = [NSString stringWithFormat:@"%ld", (long)llround(_scanlineRatioSlider.doubleValue)];
}

- (void)lcdModeChanged:(NSButton *)sender {

	_lcdReverseCheckbox.enabled = (sender.state == NSControlStateValueOn);
}

- (void)gdcChanged:(NSButton *)sender {

	for (NSButton *button in _gdcRadios) {
		button.state = (button == sender) ? NSControlStateValueOn : NSControlStateValueOff;
	}
}

- (void)grcgChanged:(NSButton *)sender {

	for (NSButton *button in _grcgRadios) {
		button.state = (button == sender) ? NSControlStateValueOn : NSControlStateValueOff;
	}
}

- (void)sliderValueChanged:(NSSlider *)sender {

	sender.doubleValue = (double)llround(sender.doubleValue);
	[self refreshValueLabels];
}

- (void)confirmDialog:(id)sender {

	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseOK];
}

- (void)cancelDialog:(id)sender {

	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseCancel];
}

/// 편집된 화면 옵션을 `np2cfg` 및 `np2oscfg` 에 반영한다.
///
/// - Returns: 모달 종료 직후 화면을 다시 그릴 필요가 있으면 `TRUE`.
- (BOOL)applyConfiguration {

	UINT	updateFlags = 0;
	BOOL	shouldRedraw = FALSE;
	BOOL	needSkipTable = FALSE;

	UINT8 targetSkipline = (_skiplineCheckbox.state == NSControlStateValueOn) ? 1 : 0;
	if (np2cfg.skipline != targetSkipline) {
		np2cfg.skipline = targetSkipline;
		needSkipTable = TRUE;
		shouldRedraw = TRUE;
	}

	UINT targetSkiplight = (UINT)llround(_skiplightSlider.doubleValue);
	if (targetSkiplight > 255) {
		targetSkiplight = 255;
	}
	if (np2cfg.skiplight != (UINT16)targetSkiplight) {
		np2cfg.skiplight = (UINT16)targetSkiplight;
		needSkipTable = TRUE;
		shouldRedraw = TRUE;
	}
	if (needSkipTable) {
		pal_makeskiptable();
	}

	UINT8 targetLcdMode = ((_lcdCheckbox.state == NSControlStateValueOn) ? 1 : 0)
						| ((_lcdReverseCheckbox.state == NSControlStateValueOn) ? 2 : 0);
	if (np2cfg.LCD_MODE != targetLcdMode) {
		np2cfg.LCD_MODE = targetLcdMode;
		pal_makelcdpal();
		shouldRedraw = TRUE;
	}

	UINT8 targetScanline = (_scanlineCheckbox.state == NSControlStateValueOn) ? 1 : 0;
	if (np2oscfg.SCANLINE != targetScanline) {
		np2oscfg.SCANLINE = targetScanline;
		updateFlags |= SYS_UPDATEOSCFG;
		shouldRedraw = TRUE;
	}

	UINT8 targetScanRatio = (UINT8)MIN(MAX(llround(_scanlineRatioSlider.doubleValue), 0), 100);
	if (np2oscfg.SCANPCT != targetScanRatio) {
		np2oscfg.SCANPCT = targetScanRatio;
		updateFlags |= SYS_UPDATEOSCFG;
		shouldRedraw = TRUE;
	}

	UINT8 targetSmooth = (_smoothCheckbox.state == NSControlStateValueOn) ? 1 : 0;
	if (np2oscfg.SMOOTH != targetSmooth) {
		np2oscfg.SMOOTH = targetSmooth;
		updateFlags |= SYS_UPDATEOSCFG;
		shouldRedraw = TRUE;
	}

	if (shouldRedraw) {
		updateFlags |= SYS_UPDATECFG;
	}

	UINT8 targetGdc = (_gdcRadios[1].state == NSControlStateValueOn) ? 1 : 0;
	if (np2cfg.uPD72020 != targetGdc) {
		np2cfg.uPD72020 = targetGdc;
		updateFlags |= SYS_UPDATECFG;
		gdc_restorekacmode();
		gdcs.grphdisp |= GDCSCRN_ALLDRAW2;
	}

	UINT8 targetGrcg = 0;
	for (UINT8 index = 0; index < (UINT8)_grcgRadios.count; index++) {
		if (_grcgRadios[index].state == NSControlStateValueOn) {
			targetGrcg = index;
			break;
		}
	}
	if (np2cfg.grcg != targetGrcg) {
		np2cfg.grcg = targetGrcg;
		updateFlags |= SYS_UPDATECFG;
		gdcs.grphdisp |= GDCSCRN_ALLDRAW2;
	}

	UINT8 targetColor16 = (_color16Checkbox.state == NSControlStateValueOn) ? 1 : 0;
	if (np2cfg.color16 != targetColor16) {
		np2cfg.color16 = targetColor16;
		updateFlags |= SYS_UPDATECFG;
	}

	UINT8 waitValues[6];
	ZeroMemory(waitValues, sizeof(waitValues));
	waitValues[0] = (UINT8)MIN(MAX(llround(_tramWaitSlider.doubleValue), 0), 48);
	if (waitValues[0]) {
		waitValues[1] = 1;
	}
	waitValues[2] = (UINT8)MIN(MAX(llround(_vramWaitSlider.doubleValue), 0), 48);
	if (waitValues[2]) {
		waitValues[3] = 1;
	}
	waitValues[4] = (UINT8)MIN(MAX(llround(_grcgWaitSlider.doubleValue), 0), 48);
	if (waitValues[4]) {
		waitValues[5] = 1;
	}
	for (UINT index = 0; index < 6; index++) {
		if (np2cfg.wait[index] != waitValues[index]) {
			np2cfg.wait[index] = waitValues[index];
			updateFlags |= SYS_UPDATECFG;
		}
	}

	UINT8 targetRealPalette = (UINT8)MIN(MAX(llround(_realPaletteSlider.doubleValue), 0), 64);
	if (np2cfg.realpal != targetRealPalette) {
		np2cfg.realpal = targetRealPalette;
		updateFlags |= SYS_UPDATECFG;
	}

	sysmng_update(updateFlags);
	return shouldRedraw;
}

@end

void macdlg_screen(void) {

	if (!macmodal_enter()) {
		return;
	}

	BOOL shouldRedrawScreen = FALSE;
	NP2ScreenDialogController *controller = [[NP2ScreenDialogController alloc] init];
	if (macmodal_run_panel(controller.panel) == NSModalResponseOK) {
		shouldRedrawScreen = [controller applyConfiguration];
	}
	macmodal_leave(shouldRedrawScreen);
}
