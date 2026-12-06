/**
 * @file	macwabdlg.m
 * @brief	Cocoa Window Accelerator Board(CL-GD5430) 설정 대화상자 구현
 */

#include <compiler.h>
#include <pccore.h>
#include <sysmng.h>
#include <wab/cirrus_vga_extern.h>

#import <Cocoa/Cocoa.h>

#import "macmodal.h"
#import "macwabdlg.h"

typedef struct {
	UINT16		chipsetType;
	const char	*title;
} NP2WabChipsetEntry;

static const NP2WabChipsetEntry s_wabChipsetEntries[] = {
	{ CIRRUS_98ID_AUTO_XE10_WSN2,	"Auto Select (PC-9821Xe10 / WSN-A2F)" },
	{ CIRRUS_98ID_AUTO_XE10_WSN4,	"Auto Select (PC-9821Xe10 / WSN-A4F)" },
	{ CIRRUS_98ID_AUTO_XE10_WABS,	"Auto Select (PC-9821Xe10 / WAB-S)" },
	{ CIRRUS_98ID_AUTO_XE_G1_PCI,	"Auto Select (PC-9821Xe / GA-98NBI)" },
	{ CIRRUS_98ID_AUTO_XE_G2_PCI,	"Auto Select (PC-9821Xe / GA-98NBII)" },
	{ CIRRUS_98ID_AUTO_XE_G4_PCI,	"Auto Select (PC-9821Xe / GA-98NBIV)" },
	{ CIRRUS_98ID_AUTO_XE_WA_PCI,	"Auto Select (PC-9821Xe / WAB-S)" },
	{ CIRRUS_98ID_AUTO_XE_W4_PCI,	"Auto Select (PC-9821Xe / WSN-A4F)" },
	{ CIRRUS_98ID_AUTO_XE_WS_PCI,	"Auto Select (PC-9821Xe / WSN-A2F)" },
	{ CIRRUS_98ID_96,				"PC-9821 (CL-GD5428 / 96)" },
	{ CIRRUS_98ID_Be,				"PC-9821Be (CL-GD5430)" },
	{ CIRRUS_98ID_Xe,				"PC-9821Xe (CL-GD5430)" },
	{ CIRRUS_98ID_Cb,				"PC-9821Cb (CL-GD5430)" },
	{ CIRRUS_98ID_Cf,				"PC-9821Cf (CL-GD5430)" },
	{ CIRRUS_98ID_Xe10,				"PC-9821Xe10 (CL-GD5430)" },
	{ CIRRUS_98ID_Cb2,				"PC-9821Cb2 (CL-GD5430)" },
	{ CIRRUS_98ID_Cx2,				"PC-9821Cx2 (CL-GD5430)" },
	{ CIRRUS_98ID_PCI,				"PC-9821 PCI (CL-GD5430)" },
	{ CIRRUS_98ID_WAB,				"MELCO WAB-S" },
	{ CIRRUS_98ID_WSN_A2F,			"MELCO WSN-A2F" },
	{ CIRRUS_98ID_WSN,				"MELCO WSN-A4F" },
	{ CIRRUS_98ID_GA98NBIC,			"I-O DATA GA-98NBI / GA-98NBC" },
	{ CIRRUS_98ID_GA98NBII,			"I-O DATA GA-98NBII" },
	{ CIRRUS_98ID_GA98NBIV,			"I-O DATA GA-98NBIV" },
};

/// Window Accelerator Board 설정 대화상자 컨트롤러.
@interface NP2WabDialogController : NSObject {
@private
	NSPanel			*_panel;
	NSButton		*_analogSwitchCheck;
	NSButton		*_gd5430EnableCheck;
	NSPopUpButton	*_gd5430TypePopup;
	NSButton		*_gd5430FakeCursorCheck;
}

/// 대화상자를 구성해 모달로 실행한다.
- (void)runModal;

@end

@implementation NP2WabDialogController

- (instancetype)init {
	self = [super init];
	if (self) {
		[self buildPanel];
		[self loadConfiguration];
	}
	return self;
}

/// WAB 설정 모달 패널과 컨트롤을 생성한다.
- (void)buildPanel {
	_panel = macmodal_create_panel(@"Window Accelerator Board", NSMakeSize(480, 260));

	NSGridView *grid = macmodal_create_form_grid();

	macmodal_grid_add_section_header(grid, @"Analog Switch");
	_analogSwitchCheck = macmodal_create_checkbox(@"Use Analog Switch IC (Mute relay click)", NO, nil, nil);
	[grid addRowWithViews:@[ [NSView new], _analogSwitchCheck ]];

	macmodal_grid_add_separator(grid);
	macmodal_grid_add_section_header(grid, @"CL-GD5430 (Cirrus Logic)");

	_gd5430EnableCheck = macmodal_create_checkbox(@"Enable CL-GD5430", NO, self, @selector(onEnableChanged:));
	[grid addRowWithViews:@[ [NSView new], _gd5430EnableCheck ]];

	_gd5430TypePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	[_gd5430TypePopup setControlSize:NSControlSizeRegular];
	for (size_t index = 0; index < NELEMENTS(s_wabChipsetEntries); index++) {
		NSString *title = [NSString stringWithUTF8String:s_wabChipsetEntries[index].title];
		[_gd5430TypePopup addItemWithTitle:title];
		NSMenuItem *addedItem = [_gd5430TypePopup lastItem];
		[addedItem setTag:(NSInteger)s_wabChipsetEntries[index].chipsetType];
	}
	[_gd5430TypePopup.widthAnchor constraintGreaterThanOrEqualToConstant:280.0].active = YES;
	[grid addRowWithViews:@[
		macmodal_create_label(@"Type:", NSTextAlignmentRight, nil),
		_gd5430TypePopup
	]];

	_gd5430FakeCursorCheck = macmodal_create_checkbox(@"Use Fake Hardware Cursor", NO, nil, nil);
	[grid addRowWithViews:@[ [NSView new], _gd5430FakeCursorCheck ]];

	NSTextField *restartNoteLabel = macmodal_create_label(
		@"Changes to CL-GD5430 take effect after reset.",
		NSTextAlignmentLeft,
		[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]);
	[restartNoteLabel setTextColor:[NSColor secondaryLabelColor]];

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
	[rootStack addArrangedSubview:restartNoteLabel];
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

/// 현재 `np2cfg`의 WAB 설정 값을 컨트롤에 반영한다.
- (void)loadConfiguration {
	[_analogSwitchCheck setState:(np2cfg.wabasw ? NSControlStateValueOn : NSControlStateValueOff)];
#if defined(SUPPORT_CL_GD5430)
	[_gd5430EnableCheck setState:(np2cfg.usegd5430 ? NSControlStateValueOn : NSControlStateValueOff)];
	if (![_gd5430TypePopup selectItemWithTag:(NSInteger)np2cfg.gd5430type]) {
		[_gd5430TypePopup selectItemWithTag:(NSInteger)CIRRUS_98ID_Xe10];
	}
	[_gd5430FakeCursorCheck setState:(np2cfg.gd5430fakecur ? NSControlStateValueOn : NSControlStateValueOff)];
#else
	[_gd5430EnableCheck setState:NSControlStateValueOff];
	[_gd5430EnableCheck setEnabled:NO];
	[_gd5430FakeCursorCheck setEnabled:NO];
#endif
	[self syncControlAvailability];
}

/// CL-GD5430 활성 상태에 따라 하위 컨트롤 활성 여부를 갱신한다.
- (void)syncControlAvailability {
	BOOL enabled = ([_gd5430EnableCheck state] == NSControlStateValueOn);
	[_gd5430TypePopup setEnabled:enabled];
	[_gd5430FakeCursorCheck setEnabled:enabled];
}

- (void)onEnableChanged:(id)sender {
	(void)sender;
	[self syncControlAvailability];
}

- (void)onDefault:(id)sender {
	(void)sender;
	[_analogSwitchCheck setState:NSControlStateValueOn];
	[_gd5430EnableCheck setState:NSControlStateValueOn];
	[_gd5430TypePopup selectItemWithTag:(NSInteger)CIRRUS_98ID_Xe10];
	[_gd5430FakeCursorCheck setState:NSControlStateValueOff];
	[self syncControlAvailability];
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

/// 대화상자 선택 값을 `np2cfg`에 저장하고 시스템 변경 플래그를 알린다.
- (void)applyConfiguration {
	UINT updateFlags = 0;
	UINT8 analogSwitch = ([_analogSwitchCheck state] == NSControlStateValueOn) ? 1 : 0;
	if (np2cfg.wabasw != analogSwitch) {
		np2cfg.wabasw = analogSwitch;
		updateFlags |= SYS_UPDATECFG;
	}

#if defined(SUPPORT_CL_GD5430)
	UINT8 gd5430Enable = ([_gd5430EnableCheck state] == NSControlStateValueOn) ? 1 : 0;
	UINT16 gd5430Type = (UINT16)[[_gd5430TypePopup selectedItem] tag];
	UINT8 gd5430FakeCursor = ([_gd5430FakeCursorCheck state] == NSControlStateValueOn) ? 1 : 0;
	if ((np2cfg.usegd5430 != gd5430Enable) ||
		(np2cfg.gd5430type != gd5430Type) ||
		(np2cfg.gd5430fakecur != gd5430FakeCursor)) {
		np2cfg.usegd5430 = gd5430Enable;
		np2cfg.gd5430type = gd5430Type;
		np2cfg.gd5430fakecur = gd5430FakeCursor;
		updateFlags |= SYS_UPDATECFG;
	}
#endif

	if (updateFlags != 0) {
		sysmng_update(updateFlags);
	}
}

- (void)runModal {
	macmodal_run_panel(_panel);
	[_panel close];
}

@end

void macdlg_wab(void) {
	if (!macmodal_enter()) {
		return;
	}
	@autoreleasepool {
		NP2WabDialogController *controller = [[NP2WabDialogController alloc] init];
		[controller runModal];
	}
	macmodal_leave(FALSE);
}
