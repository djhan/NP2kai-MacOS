/**
 * @file	macpaddlg.m
 * @brief	macOS Cocoa 네이티브 Gamepad Option 2탭 대화상자 구현
 */

#include "compiler.h"
#include "macpaddlg.h"
#include "macmodal.h"
#include "np2.h"
#include "sysmng.h"
#include "joymng.h"

enum {
	PAD_CANVAS_WIDTH	= 140,
	PAD_CANVAS_HEIGHT	= 76
};

typedef struct {
	UINT8			actionCode;
	const char		*displayName;
} PAD_ACTION_ENTRY;

typedef struct {
	UINT8	shapeType;
	UINT8	x0;
	UINT8	y0;
	UINT8	x1;
	UINT8	y1;
	UINT8	radius;
	UINT8	hideWhenUnselected;
	UINT32	rgbColor;
} PAD_SHAPE_ENTRY;

static const char *const s_slotDisplayNames[JOYMNG_SLOTS] = {
	"A", "B", "X", "Y",
	"Back", "Guide", "Start",
	"L3", "R3", "LB", "RB",
	"Up", "Down", "Left", "Right",
	"Misc", "Paddle 1", "Paddle 2",
	"Paddle 3", "Paddle 4", "Touchpad",
	"LT", "RT"
};

static const UINT8 s_slotDisplayOrder[JOYMNG_SLOTS] = {
	11, 12, 13, 14, 0, 1, 2, 3, 9, 10, JOYMNG_LT, JOYMNG_RT, 7, 8,
	4, 6, 5, 15, 16, 17, 18, 19, 20
};

static const PAD_ACTION_ENTRY s_actionEntries[] = {
	{JOYACT_NONE,	"(none)"},
	{JOYACT_UP,		"Joy Up"},
	{JOYACT_DOWN,	"Joy Down"},
	{JOYACT_LEFT,	"Joy Left"},
	{JOYACT_RIGHT,	"Joy Right"},
	{JOYACT_TRG1,	"Joy Trigger 1"},
	{JOYACT_TRG2,	"Joy Trigger 2"},
	{JOYACT_MOUSEL,	"Mouse Left"},
	{JOYACT_MOUSER,	"Mouse Right"},
	{0x00, "Key ESC"},		{0x1c, "Key RETURN"},
	{0x34, "Key SPACE"},	{0x0f, "Key TAB"},
	{0x0e, "Key BS"},		{0x35, "Key XFER"},
	{0x51, "Key NFER"},		{0x70, "Key SHIFT"},
	{0x74, "Key CTRL"},		{0x73, "Key GRPH"},
	{0x71, "Key CAPS"},		{0x72, "Key KANA"},
	{0x60, "Key STOP"},		{0x61, "Key COPY"},
	{0x3a, "Key Up"},		{0x3d, "Key Down"},
	{0x3b, "Key Left"},		{0x3c, "Key Right"},
	{0x36, "Key ROLL UP"},	{0x37, "Key ROLL DOWN"},
	{0x38, "Key INS"},		{0x39, "Key DEL"},
	{0x3e, "Key HOME"},		{0x3f, "Key HELP"},
	{0x62, "Key F1"},		{0x63, "Key F2"},
	{0x64, "Key F3"},		{0x65, "Key F4"},
	{0x66, "Key F5"},		{0x67, "Key F6"},
	{0x68, "Key F7"},		{0x69, "Key F8"},
	{0x6a, "Key F9"},		{0x6b, "Key F10"},
	{0x52, "Key VF1"},		{0x53, "Key VF2"},
	{0x54, "Key VF3"},		{0x55, "Key VF4"},
	{0x56, "Key VF5"},
	{0x1d, "Key A"},	{0x2d, "Key B"},	{0x2b, "Key C"},
	{0x1f, "Key D"},	{0x12, "Key E"},	{0x20, "Key F"},
	{0x21, "Key G"},	{0x22, "Key H"},	{0x17, "Key I"},
	{0x23, "Key J"},	{0x24, "Key K"},	{0x25, "Key L"},
	{0x2f, "Key M"},	{0x2e, "Key N"},	{0x18, "Key O"},
	{0x19, "Key P"},	{0x10, "Key Q"},	{0x13, "Key R"},
	{0x1e, "Key S"},	{0x14, "Key T"},	{0x16, "Key U"},
	{0x2c, "Key V"},	{0x11, "Key W"},	{0x2a, "Key X"},
	{0x15, "Key Y"},	{0x29, "Key Z"},
	{0x01, "Key 1"},	{0x02, "Key 2"},	{0x03, "Key 3"},
	{0x04, "Key 4"},	{0x05, "Key 5"},	{0x06, "Key 6"},
	{0x07, "Key 7"},	{0x08, "Key 8"},	{0x09, "Key 9"},
	{0x0a, "Key 0"},
	{0x0b, "Key -"},	{0x0c, "Key ^"},	{0x0d, "Key \\"},
	{0x1a, "Key @"},	{0x1b, "Key ["},	{0x28, "Key ]"},
	{0x26, "Key ;"},	{0x27, "Key :"},	{0x30, "Key ,"},
	{0x31, "Key ."},	{0x32, "Key /"},	{0x33, "Key _"},
	{0x4e, "Ten 0"},	{0x4a, "Ten 1"},	{0x4b, "Ten 2"},
	{0x4c, "Ten 3"},	{0x46, "Ten 4"},	{0x47, "Ten 5"},
	{0x48, "Ten 6"},	{0x42, "Ten 7"},	{0x43, "Ten 8"},
	{0x44, "Ten 9"},	{0x40, "Ten -"},	{0x41, "Ten /"},
	{0x45, "Ten *"},	{0x49, "Ten +"},	{0x4d, "Ten ="},
	{0x4f, "Ten ,"},	{0x50, "Ten ."}
};

enum {
	PAD_COL_LINE	= 0x202428,
	PAD_COL_BODY	= 0xe4e6ea,
	PAD_COL_SHADE	= 0xc8cbd0,
	PAD_COL_DARK	= 0x3a3e44,
	PAD_COL_MID		= 0x5a5f66,
	PAD_COL_SELECT	= 0xff3d7f
};

static const PAD_SHAPE_ENTRY s_padShapes[JOYMNG_SLOTS] = {
	{1, 102, 39,   0,  0, 4, 0, 0x3cb043},
	{1, 111, 30,   0,  0, 4, 0, 0xe0403a},
	{1,  93, 30,   0,  0, 4, 0, 0x3a7be0},
	{1, 102, 21,   0,  0, 4, 0, 0xf0c030},
	{0,  57, 24,  64, 28, 2, 0, PAD_COL_MID},
	{1,  70, 17,   0,  0, 4, 0, 0x9aa0a8},
	{0,  76, 24,  83, 28, 2, 0, PAD_COL_MID},
	{1,  54, 45,   0,  0, 7, 0, PAD_COL_MID},
	{1,  86, 45,   0,  0, 7, 0, PAD_COL_MID},
	{0,  27,  9,  47, 17, 3, 0, PAD_COL_MID},
	{0,  93,  9, 113, 17, 3, 0, PAD_COL_MID},
	{0,  35, 20,  42, 27, 0, 0, PAD_COL_DARK},
	{0,  35, 34,  42, 41, 0, 0, PAD_COL_DARK},
	{0,  28, 27,  35, 34, 0, 0, PAD_COL_DARK},
	{0,  42, 27,  49, 34, 0, 0, PAD_COL_DARK},
	{0,  67, 31,  73, 34, 1, 0, PAD_COL_MID},
	{0, 100, 57, 108, 62, 1, 1, PAD_COL_DARK},
	{0,  32, 57,  40, 62, 1, 1, PAD_COL_DARK},
	{0, 104, 64, 112, 69, 1, 1, PAD_COL_DARK},
	{0,  28, 64,  36, 69, 1, 1, PAD_COL_DARK},
	{0,  63, 37,  77, 42, 1, 1, PAD_COL_DARK},
	{0,  29,  5,  43, 12, 3, 0, 0x9aa0a8},
	{0,  97,  5, 111, 12, 3, 0, 0x9aa0a8}
};

static const UINT8 s_gripCircles[][3] = {
	{34, 40, 13}, {33, 45, 12}, {31, 50, 12}, {30, 55, 11}, {29, 59, 10}
};

/// 24비트 RGB 정수를 `NSColor`로 변환한다.
///
/// - Parameters:
///   - rgbValue: `0xRRGGBB` 형식의 색상 값.
/// - Returns: 변환된 `NSColor` 인스턴스.
static NSColor *colorFromRGB(UINT32 rgbValue) {
	CGFloat red = (CGFloat)((rgbValue >> 16) & 0xff) / 255.0;
	CGFloat green = (CGFloat)((rgbValue >> 8) & 0xff) / 255.0;
	CGFloat blue = (CGFloat)(rgbValue & 0xff) / 255.0;
	return [NSColor colorWithSRGBRed:red green:green blue:blue alpha:1.0];
}

/// 연사 토글이 적용된 트리거 동작 값을 일반 트리거 동작 값으로 정규화한다.
///
/// - Parameters:
///   - actionCode: 검사할 동작 코드.
/// - Returns: 연사가 제거된 동작 코드.
static UINT8 stripRapidAction(UINT8 actionCode) {
	if (actionCode == JOYACT_TRG1R) {
		return JOYACT_TRG1;
	}
	if (actionCode == JOYACT_TRG2R) {
		return JOYACT_TRG2;
	}
	return actionCode;
}

/// 연사 가능한 트리거 동작이면 연사 코드를 반환한다.
///
/// - Parameters:
///   - actionCode: 검사할 동작 코드.
/// - Returns: 연사 지원 동작이면 `JOYACT_TRG1R`/`JOYACT_TRG2R`, 아니면 `0`.
static UINT8 rapidActionFor(UINT8 actionCode) {
	UINT8 baseAction = stripRapidAction(actionCode);
	if (baseAction == JOYACT_TRG1) {
		return JOYACT_TRG1R;
	}
	if (baseAction == JOYACT_TRG2) {
		return JOYACT_TRG2R;
	}
	return 0;
}

/// 동작 코드에 대응하는 `s_actionEntries` 배열 인덱스를 찾는다.
///
/// - Parameters:
///   - actionCode: 찾을 동작 코드.
/// - Returns: 일치하는 행 인덱스. 찾지 못하면 `0` (`(none)`).
static NSInteger findActionEntryIndex(UINT8 actionCode) {
	UINT8 normalized = stripRapidAction(actionCode);
	NSInteger count = (NSInteger)(sizeof(s_actionEntries) / sizeof(s_actionEntries[0]));
	for (NSInteger index = 0; index < count; index++) {
		if (s_actionEntries[index].actionCode == normalized) {
			return index;
		}
	}
	return 0;
}

/// 게임패드 일러스트와 현재 선택된 버튼을 Retina 해상도 벡터로 그리는 뷰.
@interface NP2PadPreviewView : NSView
@property (nonatomic, assign) int selectedSlot;
@end

@implementation NP2PadPreviewView

/// 좌상단 기준 좌표를 그대로 사용하기 위해 플립 좌표계를 활성화한다.
///
/// - Returns: 항상 `YES`.
- (BOOL)isFlipped {
	return YES;
}

/// 지정한 `PAD_SHAPE_ENTRY` 도형을 `expand`만큼 확장한 `NSBezierPath`로 생성한다.
///
/// - Parameters:
///   - shape: 그릴 버튼 도형 정의.
///   - expand: 외곽선 또는 선택 강조를 위해 늘릴 논리 픽셀 두께.
/// - Returns: 구성된 `NSBezierPath`.
- (NSBezierPath *)pathForShape:(const PAD_SHAPE_ENTRY *)shape expand:(CGFloat)expand {
	if (shape->shapeType == 0) {
		NSRect rect = NSMakeRect((CGFloat)shape->x0 - expand,
								 (CGFloat)shape->y0 - expand,
								 (CGFloat)(shape->x1 - shape->x0) + expand * 2.0,
								 (CGFloat)(shape->y1 - shape->y0) + expand * 2.0);
		CGFloat cornerRadius = (shape->radius > 0) ? ((CGFloat)shape->radius + expand) : 0.0;
		return [NSBezierPath bezierPathWithRoundedRect:rect xRadius:cornerRadius yRadius:cornerRadius];
	}
	CGFloat radius = (CGFloat)shape->radius + expand;
	NSRect ovalRect = NSMakeRect((CGFloat)shape->x0 - radius,
								 (CGFloat)shape->y0 - radius,
								 radius * 2.0,
								 radius * 2.0);
	return [NSBezierPath bezierPathWithOvalInRect:ovalRect];
}

/// 게임패드 본체를 `expand`만큼 확장하여 채운다.
///
/// - Parameters:
///   - expand: 외곽선 두께.
///   - fillColor: 채우기 색상.
- (void)drawControllerBodyWithExpand:(CGFloat)expand color:(NSColor *)fillColor {
	[fillColor setFill];
	NSRect centerRect = NSMakeRect(22.0 - expand, 14.0 - expand,
								   96.0 + expand * 2.0, 33.0 + expand * 2.0);
	CGFloat centerRadius = 10.0 + expand;
	[[NSBezierPath bezierPathWithRoundedRect:centerRect xRadius:centerRadius yRadius:centerRadius] fill];

	for (size_t index = 0; index < (sizeof(s_gripCircles) / sizeof(s_gripCircles[0])); index++) {
		CGFloat centerX = (CGFloat)s_gripCircles[index][0];
		CGFloat centerY = (CGFloat)s_gripCircles[index][1];
		CGFloat radius = (CGFloat)s_gripCircles[index][2] + expand;

		NSRect leftCircle = NSMakeRect(centerX - radius, centerY - radius, radius * 2.0, radius * 2.0);
		[[NSBezierPath bezierPathWithOvalInRect:leftCircle] fill];

		CGFloat mirroredX = (CGFloat)PAD_CANVAS_WIDTH - centerX;
		NSRect rightCircle = NSMakeRect(mirroredX - radius, centerY - radius, radius * 2.0, radius * 2.0);
		[[NSBezierPath bezierPathWithOvalInRect:rightCircle] fill];
	}
}

/// 패드 일러스트 전체와 선택된 버튼의 강조 테두리를 그린다.
///
/// - Parameters:
///   - dirtyRect: 다시 그릴 영역.
- (void)drawRect:(NSRect)dirtyRect {
	(void)dirtyRect;

	[[NSColor windowBackgroundColor] setFill];
	NSRectFill(self.bounds);

	CGFloat scaleX = self.bounds.size.width / (CGFloat)PAD_CANVAS_WIDTH;
	CGFloat scaleY = self.bounds.size.height / (CGFloat)PAD_CANVAS_HEIGHT;
	CGFloat scale = MIN(scaleX, scaleY);
	CGFloat offsetX = (self.bounds.size.width - ((CGFloat)PAD_CANVAS_WIDTH * scale)) * 0.5;
	CGFloat offsetY = (self.bounds.size.height - ((CGFloat)PAD_CANVAS_HEIGHT * scale)) * 0.5;

	[NSGraphicsContext saveGraphicsState];
	NSAffineTransform *transform = [NSAffineTransform transform];
	[transform translateXBy:offsetX yBy:offsetY];
	[transform scaleBy:scale];
	[transform concat];

	NSColor *lineColor = colorFromRGB(PAD_COL_LINE);
	NSColor *bodyColor = colorFromRGB(PAD_COL_BODY);
	NSColor *shadeColor = colorFromRGB(PAD_COL_SHADE);
	NSColor *darkColor = colorFromRGB(PAD_COL_DARK);
	NSColor *selectColor = colorFromRGB(PAD_COL_SELECT);

	// 어깨 버튼(LT/RT -> LB/RB)
	static const int shoulderOrder[4] = { JOYMNG_LT, JOYMNG_RT, 9, 10 };
	for (int index = 0; index < 4; index++) {
		int slot = shoulderOrder[index];
		const PAD_SHAPE_ENTRY *shape = &s_padShapes[slot];
		if (slot == _selectedSlot) {
			[selectColor setFill];
			[[self pathForShape:shape expand:2.0] fill];
		}
		[lineColor setFill];
		[[self pathForShape:shape expand:1.0] fill];
		[colorFromRGB(shape->rgbColor) setFill];
		[[self pathForShape:shape expand:0.0] fill];
	}

	// 본체 및 상단 하이라이트
	[self drawControllerBodyWithExpand:1.0 color:lineColor];
	[self drawControllerBodyWithExpand:0.0 color:shadeColor];
	[bodyColor setFill];
	[[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(23.0, 15.0, 94.0, 25.0) xRadius:9.0 yRadius:9.0] fill];
	for (int index = 0; index < 2; index++) {
		CGFloat cx = 34.0 + (CGFloat)(index * 72);
		[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 12.0, 26.0, 24.0, 24.0)] fill];
	}

	// 십자 키 베이스
	[lineColor setFill];
	NSRectFill(NSMakeRect(34.0, 19.0, 9.0, 23.0));
	NSRectFill(NSMakeRect(27.0, 26.0, 23.0, 9.0));
	[darkColor setFill];
	NSRectFill(NSMakeRect(35.0, 27.0, 7.0, 7.0));

	// 나머지 버튼 및 백패들
	for (int slot = 0; slot < JOYMNG_SLOTS; slot++) {
		if ((slot == JOYMNG_LT) || (slot == JOYMNG_RT) || (slot == 9) || (slot == 10)) {
			continue;
		}
		const PAD_SHAPE_ENTRY *shape = &s_padShapes[slot];
		if ((shape->hideWhenUnselected) && (slot != _selectedSlot)) {
			continue;
		}
		if (slot == _selectedSlot) {
			[selectColor setFill];
			[[self pathForShape:shape expand:2.0] fill];
		}
		if ((slot < 11) || (slot > 14)) {
			[lineColor setFill];
			[[self pathForShape:shape expand:1.0] fill];
		}
		[colorFromRGB(shape->rgbColor) setFill];
		[[self pathForShape:shape expand:0.0] fill];
	}

	if ((_selectedSlot >= 11) && (_selectedSlot <= 14)) {
		[darkColor setFill];
		NSRectFill(NSMakeRect(35.0, 20.0, 7.0, 21.0));
		NSRectFill(NSMakeRect(28.0, 27.0, 21.0, 7.0));
	}

	// 아날로그 스틱 헤드
	[darkColor setFill];
	[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(50.0, 41.0, 8.0, 8.0)] fill];
	[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(82.0, 41.0, 8.0, 8.0)] fill];

	[NSGraphicsContext restoreGraphicsState];
}

@end

/// Gamepad Option 대화상자 전체 상태와 컨트롤러 폴링을 관리하는 컨트롤러.
@interface NP2GamepadDialogController : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSTabViewDelegate> {
	UINT8 _pendingMap[JOYMNG_SLOTS];
	NSInteger _selectedOrderRow;
	BOOL _suppressSelectionEvents;
}
@property (strong) NSPanel *panel;
@property (strong) NSTabView *tabView;
@property (strong) NSLayoutConstraint *tabViewHeightConstraint;
@property (assign) CGFloat tabChromeHeight;
@property (strong) NP2PadPreviewView *padPreviewView;
@property (strong) NSTableView *buttonTableView;
@property (strong) NSTableView *actionTableView;
@property (strong) NSButton *rapidFireCheckbox;
@property (strong) NSTextField *padNameLabel;
@property (strong) NSButton *useGamepadCheckbox;
@property (strong) NSArray<NSButton *> *leftStickRadios;
@property (strong) NSArray<NSButton *> *rightStickRadios;
@property (strong) NSSlider *mouseSpeedSlider;
@property (strong) NSTextField *mouseSpeedLabel;
@end

static __weak NP2GamepadDialogController *s_activeGamepadController = nil;

@implementation NP2GamepadDialogController

/// 현재 게임패드 설정(`np2oscfg`)으로 2탭 UI를 초기화한다.
///
/// - Returns: 초기화된 컨트롤러 인스턴스.
- (instancetype)init {
	self = [super init];
	if (self == nil) {
		return nil;
	}

	for (int slot = 0; slot < JOYMNG_SLOTS; slot++) {
		_pendingMap[slot] = np2oscfg.PADMAP[slot];
	}
	_selectedOrderRow = 0;

	NSTabView *tabView = [[NSTabView alloc] init];
	tabView.translatesAutoresizingMaskIntoConstraints = NO;
	[tabView addTabViewItem:[self createButtonsTab]];
	[tabView addTabViewItem:[self createSticksTab]];

	[self refreshPadNameLabel];
	[self selectButtonRow:0];

	CGFloat maxTabWidth = 0.0;
	for (NSTabViewItem *tabItem in tabView.tabViewItems) {
		[tabItem.view layoutSubtreeIfNeeded];
		NSSize tabSize = tabItem.view.fittingSize;
		maxTabWidth = MAX(maxTabWidth, tabSize.width);
	}

	CGFloat initialContentHeight = ceil(tabView.selectedTabViewItem.view.fittingSize.height);
	_tabViewHeightConstraint = [tabView.heightAnchor constraintEqualToConstant:initialContentHeight + 48.0];
	_tabViewHeightConstraint.priority = NSLayoutPriorityRequired - 1;

	_useGamepadCheckbox = macmodal_create_checkbox(@"Use gamepad", (np2oscfg.PADENABLE != 0), nil, nil);
	/* 공용 OK/Cancel 행 앞에 "Use gamepad" 체크박스를 붙인다 */
	NSStackView *footerRow = macmodal_create_ok_cancel_row(self, @selector(confirmDialog:), @selector(cancelDialog:));
	[footerRow insertArrangedSubview:_useGamepadCheckbox atIndex:0];
	footerRow.alignment = NSLayoutAttributeCenterY;
	footerRow.translatesAutoresizingMaskIntoConstraints = NO;

	NSView *containerView = [[NSView alloc] initWithFrame:NSZeroRect];
	[containerView addSubview:tabView];
	[containerView addSubview:footerRow];
	[NSLayoutConstraint activateConstraints:@[
		[tabView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:16.0],
		[tabView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:20.0],
		[tabView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-20.0],
		[tabView.widthAnchor constraintGreaterThanOrEqualToConstant:MAX(maxTabWidth + 24.0, 510.0)],
		_tabViewHeightConstraint,
		[footerRow.topAnchor constraintEqualToAnchor:tabView.bottomAnchor constant:14.0],
		[footerRow.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:20.0],
		[footerRow.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-20.0],
		[footerRow.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-16.0]
	]];
	[containerView layoutSubtreeIfNeeded];

	NSSize fittingSize = containerView.fittingSize;
	NSSize panelSize = NSMakeSize(MAX(fittingSize.width, 542.0), fittingSize.height);
	containerView.frame = NSMakeRect(0.0, 0.0, panelSize.width, panelSize.height);

	_panel = macmodal_create_panel(@"Gamepad Option", panelSize);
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

/// 탭 전환 시 선택된 탭의 높이에 맞춰 대화상자 패널 크기를 부드럽게 조절한다.
///
/// - Parameters:
///   - tabView: 탭 전환이 발생한 `NSTabView`.
///   - tabViewItem: 새로 선택된 `NSTabViewItem`.
- (void)tabView:(NSTabView *)tabView didSelectTabViewItem:(NSTabViewItem *)tabViewItem {
	macmodal_resize_panel_for_tab(_panel,
								  tabView,
								  _tabViewHeightConstraint,
								  tabViewItem.view,
								  _tabChromeHeight,
								  YES);
}

/// 스크롤 가능한 단일 컬럼 목록 `NSTableView`를 생성한다.
///
/// - Parameters:
///   - outScrollView: 생성된 `NSScrollView`를 반환받을 포인터.
/// - Returns: 구성된 `NSTableView` 인스턴스.
- (NSTableView *)createListTableWithScrollView:(NSScrollView * __strong *)outScrollView {
	NSTableView *tableView = [[NSTableView alloc] init];
	NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"name"];
	column.resizingMask = NSTableColumnAutoresizingMask;
	[tableView addTableColumn:column];
	tableView.headerView = nil;
	tableView.rowHeight = 20.0;
	tableView.allowsMultipleSelection = NO;
	tableView.allowsEmptySelection = NO;
	tableView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
	tableView.dataSource = self;
	tableView.delegate = self;

	NSScrollView *scrollView = [[NSScrollView alloc] init];
	scrollView.documentView = tableView;
	scrollView.hasVerticalScroller = YES;
	scrollView.borderType = NSBezelBorder;

	*outScrollView = scrollView;
	return tableView;
}

/// `Buttons` 탭(패드 일러스트, 버튼 목록, 동작 목록, 연사 체크박스, 패드 이름)을 생성한다.
///
/// - Returns: 구성된 `NSTabViewItem`.
- (NSTabViewItem *)createButtonsTab {
	_padPreviewView = [[NP2PadPreviewView alloc] init];
	[_padPreviewView.widthAnchor constraintEqualToConstant:224].active = YES;
	[_padPreviewView.heightAnchor constraintEqualToConstant:122].active = YES;

	NSScrollView *buttonScrollView = nil;
	_buttonTableView = [self createListTableWithScrollView:&buttonScrollView];
	[buttonScrollView.widthAnchor constraintEqualToConstant:224].active = YES;
	[buttonScrollView.heightAnchor constraintEqualToConstant:136].active = YES;

	NSStackView *leftColumn = [NSStackView stackViewWithViews:@[_padPreviewView, buttonScrollView]];
	leftColumn.orientation = NSUserInterfaceLayoutOrientationVertical;
	leftColumn.alignment = NSLayoutAttributeLeading;
	leftColumn.spacing = 8;

	NSScrollView *actionScrollView = nil;
	_actionTableView = [self createListTableWithScrollView:&actionScrollView];
	[actionScrollView.widthAnchor constraintGreaterThanOrEqualToConstant:220].active = YES;
	[actionScrollView.heightAnchor constraintEqualToConstant:212].active = YES;

	_rapidFireCheckbox = macmodal_create_checkbox(@"Rapid fire", NO, self, @selector(rapidFireChanged:));
	_padNameLabel = macmodal_create_label(@"(no gamepad)", NSTextAlignmentLeft,
										  [NSFont systemFontOfSize:[NSFont smallSystemFontSize]]);
	_padNameLabel.textColor = [NSColor secondaryLabelColor];
	_padNameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
	[_padNameLabel.widthAnchor constraintLessThanOrEqualToConstant:230].active = YES;

	NSStackView *rightColumn = [NSStackView stackViewWithViews:@[
		actionScrollView, _rapidFireCheckbox, _padNameLabel
	]];
	rightColumn.orientation = NSUserInterfaceLayoutOrientationVertical;
	rightColumn.alignment = NSLayoutAttributeLeading;
	rightColumn.spacing = 8;

	NSStackView *columnsRow = [NSStackView stackViewWithViews:@[leftColumn, rightColumn]];
	columnsRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
	columnsRow.alignment = NSLayoutAttributeTop;
	columnsRow.spacing = 12;

	NSTabViewItem *tabItem = [[NSTabViewItem alloc] initWithIdentifier:@"buttons"];
	tabItem.label = @"Buttons";
	tabItem.view = macmodal_wrap_tab_content(columnsRow, NSEdgeInsetsMake(14.0, 16.0, 14.0, 16.0));
	return tabItem;
}

/// `Sticks` 탭(좌/우 스틱 동작, 마우스 속도 슬라이더)을 생성한다.
///
/// - Returns: 구성된 `NSTabViewItem`.
- (NSTabViewItem *)createSticksTab {
	NSArray<NSString *> *stickModeTitles = @[@"None", @"Joystick", @"Mouse", @"Cursor keys"];

	UINT8 leftMode = (np2oscfg.PADSTICK[0] <= JOYSTICK_CURSOR) ? np2oscfg.PADSTICK[0] : JOYSTICK_NONE;
	_leftStickRadios = macmodal_create_radios(stickModeTitles,
											  (NSInteger)leftMode,
											  self,
											  @selector(leftStickChanged:));

	UINT8 rightMode = (np2oscfg.PADSTICK[1] <= JOYSTICK_CURSOR) ? np2oscfg.PADSTICK[1] : JOYSTICK_NONE;
	_rightStickRadios = macmodal_create_radios(stickModeTitles,
											   (NSInteger)rightMode,
											   self,
											   @selector(rightStickChanged:));

	int initialSpeed = np2oscfg.PADMSPD;
	if (initialSpeed < 1) {
		initialSpeed = 1;
	} else if (initialSpeed > JOYMNG_MSPDMAX) {
		initialSpeed = JOYMNG_MSPDMAX;
	}
	_mouseSpeedSlider = macmodal_create_slider(1, JOYMNG_MSPDMAX, (double)initialSpeed, self, @selector(mouseSpeedChanged:));
	[_mouseSpeedSlider.widthAnchor constraintEqualToConstant:220.0].active = YES;

	NSFont *numericFont = [NSFont monospacedDigitSystemFontOfSize:[NSFont systemFontSize] weight:NSFontWeightRegular];
	_mouseSpeedLabel = macmodal_create_label([NSString stringWithFormat:@"%d", initialSpeed],
											 NSTextAlignmentRight,
											 numericFont);
	[_mouseSpeedLabel.widthAnchor constraintEqualToConstant:30.0].active = YES;

	NSStackView *speedRow = macmodal_create_hstack(@[
		macmodal_create_label(@"Slow", NSTextAlignmentLeft, nil),
		_mouseSpeedSlider,
		macmodal_create_label(@"Fast", NSTextAlignmentRight, nil),
		_mouseSpeedLabel
	], 10.0);

	NSGridView *gridView = macmodal_create_form_grid();
	macmodal_grid_add_section_header(gridView, @"Sticks");
	[gridView addRowWithViews:@[
		macmodal_create_label(@"Left stick:", NSTextAlignmentRight, nil),
		macmodal_create_hstack(_leftStickRadios, 14.0)
	]];
	[gridView addRowWithViews:@[
		macmodal_create_label(@"Right stick:", NSTextAlignmentRight, nil),
		macmodal_create_hstack(_rightStickRadios, 14.0)
	]];
	macmodal_grid_add_separator(gridView);

	macmodal_grid_add_section_header(gridView, @"Mouse");
	[gridView addRowWithViews:@[
		macmodal_create_label(@"Speed:", NSTextAlignmentRight, nil),
		speedRow
	]];

	NSTabViewItem *tabItem = [[NSTabViewItem alloc] initWithIdentifier:@"sticks"];
	tabItem.label = @"Sticks";
	tabItem.view = macmodal_wrap_tab_content(gridView, NSEdgeInsetsMake(16.0, 18.0, 16.0, 18.0));
	return tabItem;
}

/// 연결된 게임패드 이름 라벨을 갱신한다.
- (void)refreshPadNameLabel {
	const char *padName = joymng_padname();
	NSString *labelText = (padName != NULL) ? [NSString stringWithUTF8String:padName] : @"(no gamepad)";
	if (![_padNameLabel.stringValue isEqualToString:labelText]) {
		_padNameLabel.stringValue = labelText;
	}
}

/// 현재 선택된 버튼의 할당에 맞춰 `Rapid fire` 체크박스의 활성 상태와 체크 여부를 갱신한다.
- (void)refreshRapidFireState {
	UINT8 actionCode = _pendingMap[s_slotDisplayOrder[_selectedOrderRow]];
	UINT8 rapidCode = rapidActionFor(actionCode);
	_rapidFireCheckbox.enabled = (rapidCode != 0);
	_rapidFireCheckbox.state = ((rapidCode != 0) && (rapidCode == actionCode))
		? NSControlStateValueOn
		: NSControlStateValueOff;
}

/// 지정한 버튼 목록 행을 선택하고 우측 동작 목록 및 패드 일러스트 강조를 동기화한다.
///
/// - Parameters:
///   - row: `s_slotDisplayOrder` 기준 행 인덱스 (`0` ~ `JOYMNG_SLOTS - 1`).
- (void)selectButtonRow:(NSInteger)row {
	if ((row < 0) || (row >= JOYMNG_SLOTS)) {
		return;
	}
	_selectedOrderRow = row;
	int slot = s_slotDisplayOrder[row];
	NSInteger actionRow = findActionEntryIndex(_pendingMap[slot]);

	_suppressSelectionEvents = YES;
	[_buttonTableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
	[_buttonTableView scrollRowToVisible:row];
	[_actionTableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)actionRow] byExtendingSelection:NO];
	[_actionTableView scrollRowToVisible:actionRow];
	_suppressSelectionEvents = NO;

	[self refreshRapidFireState];
	_padPreviewView.selectedSlot = slot;
	[_padPreviewView setNeedsDisplay:YES];
}

/// 실제 게임패드 버튼이 눌렸을 때 해당 슬롯 행을 자동으로 선택한다.
///
/// - Parameters:
///   - slot: 눌린 게임패드 슬롯 번호 (`0` ~ `JOYMNG_SLOTS - 1`).
- (void)handleHardwareButtonPress:(int)slot {
	for (NSInteger row = 0; row < JOYMNG_SLOTS; row++) {
		if (s_slotDisplayOrder[row] == slot) {
			[self selectButtonRow:row];
			break;
		}
	}
}

/// 모달 루프 중 주기적으로 게임패드를 읽어 핫플러그와 버튼 감지를 처리한다.
///
/// - Parameters:
///   - timer: 이벤트를 발생시킨 폴링 타이머.
- (void)pollGamepadEvents:(NSTimer *)timer {
	(void)timer;
	joymng_poll();					/* 눌린 버튼은 joymng_setpresshook 으로 등록한 콜백으로 전달된다 */
	[self refreshPadNameLabel];		/* 연결·분리로 활성 패드가 바뀌었을 수 있다 */
}

/// `Rapid fire` 체크박스 상태 변경을 현재 선택된 버튼 매핑에 반영한다.
///
/// - Parameters:
///   - sender: 클릭된 `Rapid fire` 체크박스.
- (void)rapidFireChanged:(NSButton *)sender {
	int slot = s_slotDisplayOrder[_selectedOrderRow];
	UINT8 currentAction = _pendingMap[slot];
	UINT8 rapidCode = rapidActionFor(currentAction);
	if (rapidCode != 0) {
		_pendingMap[slot] = (sender.state == NSControlStateValueOn)
			? rapidCode
			: stripRapidAction(currentAction);
	}
}

/// 왼쪽 스틱 라디오 버튼 선택을 처리한다.
///
/// - Parameters:
///   - sender: 클릭된 라디오 버튼.
- (void)leftStickChanged:(NSButton *)sender {
	for (NSButton *button in _leftStickRadios) {
		button.state = (button == sender) ? NSControlStateValueOn : NSControlStateValueOff;
	}
}

/// 오른쪽 스틱 라디오 버튼 선택을 처리한다.
///
/// - Parameters:
///   - sender: 클릭된 라디오 버튼.
- (void)rightStickChanged:(NSButton *)sender {
	for (NSButton *button in _rightStickRadios) {
		button.state = (button == sender) ? NSControlStateValueOn : NSControlStateValueOff;
	}
}

/// 마우스 속도 슬라이더 변경을 수치 라벨에 반영한다.
///
/// - Parameters:
///   - sender: 변경된 슬라이더.
- (void)mouseSpeedChanged:(NSSlider *)sender {
	NSInteger speed = llround(sender.doubleValue);
	sender.doubleValue = (double)speed;
	_mouseSpeedLabel.stringValue = [NSString stringWithFormat:@"%ld", (long)speed];
}

/// `OK` 버튼 클릭 시 모달 루프를 확인 코드로 종료한다.
///
/// - Parameters:
///   - sender: 클릭된 `OK` 버튼.
- (void)confirmDialog:(id)sender {
	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseOK];
}

/// `Cancel` 버튼 클릭 시 모달 루프를 취소 코드로 종료한다.
///
/// - Parameters:
///   - sender: 클릭된 `Cancel` 버튼.
- (void)cancelDialog:(id)sender {
	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseCancel];
}

/// 편집된 게임패드 설정을 `np2oscfg`에 저장한다.
- (void)applyConfiguration {
	joymng_releaseall();

	UINT updateFlags = 0;
	UINT8 targetEnable = (_useGamepadCheckbox.state == NSControlStateValueOn) ? 1 : 0;
	if (np2oscfg.PADENABLE != targetEnable) {
		np2oscfg.PADENABLE = targetEnable;
		updateFlags |= SYS_UPDATEOSCFG;
	}

	for (int slot = 0; slot < JOYMNG_SLOTS; slot++) {
		if (np2oscfg.PADMAP[slot] != _pendingMap[slot]) {
			np2oscfg.PADMAP[slot] = _pendingMap[slot];
			updateFlags |= SYS_UPDATEOSCFG;
		}
	}

	NSArray<NSArray<NSButton *> *> *stickGroups = @[_leftStickRadios, _rightStickRadios];
	for (int stickIndex = 0; stickIndex < 2; stickIndex++) {
		NSArray<NSButton *> *radios = stickGroups[stickIndex];
		UINT8 selectedMode = JOYSTICK_NONE;
		for (UINT8 mode = 0; mode < (UINT8)radios.count; mode++) {
			if (radios[mode].state == NSControlStateValueOn) {
				selectedMode = mode;
				break;
			}
		}
		if (np2oscfg.PADSTICK[stickIndex] != selectedMode) {
			np2oscfg.PADSTICK[stickIndex] = selectedMode;
			updateFlags |= SYS_UPDATEOSCFG;
		}
	}

	UINT8 targetSpeed = (UINT8)MIN(MAX(llround(_mouseSpeedSlider.doubleValue), 1), JOYMNG_MSPDMAX);
	if (np2oscfg.PADMSPD != targetSpeed) {
		np2oscfg.PADMSPD = targetSpeed;
		updateFlags |= SYS_UPDATEOSCFG;
	}

	sysmng_update(updateFlags);
}

#pragma mark - NSTableViewDataSource / NSTableViewDelegate

/// 각 테이블 뷰의 행 개수를 반환한다.
///
/// - Parameters:
///   - tableView: 요청한 테이블 뷰.
/// - Returns: 행 개수.
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
	if (tableView == _buttonTableView) {
		return JOYMNG_SLOTS;
	}
	return (NSInteger)(sizeof(s_actionEntries) / sizeof(s_actionEntries[0]));
}

/// 테이블 뷰의 각 셀에 표시할 문자열을 반환한다.
///
/// - Parameters:
///   - tableView: 요청한 테이블 뷰.
///   - tableColumn: 대상 컬럼.
///   - row: 행 인덱스.
/// - Returns: 셀 문자열.
- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
	(void)tableColumn;
	if (tableView == _buttonTableView) {
		int slot = s_slotDisplayOrder[row];
		NSInteger actionIndex = findActionEntryIndex(_pendingMap[slot]);
		return [NSString stringWithFormat:@"%s : %s",
				s_slotDisplayNames[slot],
				s_actionEntries[actionIndex].displayName];
	}
	return [NSString stringWithUTF8String:s_actionEntries[row].displayName];
}

/// 테이블 셀을 직접 편집하지 못하도록 차단한다.
///
/// - Parameters:
///   - tableView: 대상 테이블 뷰.
///   - tableColumn: 대상 컬럼.
///   - row: 행 인덱스.
/// - Returns: 항상 `NO`.
- (BOOL)tableView:(NSTableView *)tableView shouldEditTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
	(void)tableView;
	(void)tableColumn;
	(void)row;
	return NO;
}

/// 버튼 목록 또는 동작 목록의 선택 변경을 처리한다.
///
/// - Parameters:
///   - notification: 선택 변경 알림.
- (void)tableViewSelectionDidChange:(NSNotification *)notification {
	if (_suppressSelectionEvents) {
		return;
	}
	NSTableView *tableView = notification.object;
	NSInteger selectedRow = tableView.selectedRow;
	if (selectedRow < 0) {
		return;
	}

	if (tableView == _buttonTableView) {
		[self selectButtonRow:selectedRow];
	} else if (tableView == _actionTableView) {
		NSInteger actionCount = (NSInteger)(sizeof(s_actionEntries) / sizeof(s_actionEntries[0]));
		if (selectedRow < actionCount) {
			int slot = s_slotDisplayOrder[_selectedOrderRow];
			UINT8 actionCode = s_actionEntries[selectedRow].actionCode;
			if ((_rapidFireCheckbox.state == NSControlStateValueOn) && (rapidActionFor(actionCode) != 0)) {
				actionCode = rapidActionFor(actionCode);
			}
			_pendingMap[slot] = actionCode;
			[_buttonTableView reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)_selectedOrderRow]
										columnIndexes:[NSIndexSet indexSetWithIndex:0]];
			[self refreshRapidFireState];
		}
	}
}

@end

/// `joymng`에서 전달된 하드웨어 버튼 입력을 현재 열린 Gamepad Option 컨트롤러로 전달한다.
///
/// - Parameters:
///   - slot: 눌린 게임패드 슬롯 번호.
static void gamepadPressCallback(int slot) {
	NP2GamepadDialogController *controller = s_activeGamepadController;
	if (controller != nil) {
		[controller handleHardwareButtonPress:slot];
	}
}

/// macOS 네이티브 Gamepad Option 2탭 대화상자를 모달로 표시하고 결과를 반영한다.
void macdlg_pad(void) {
	if (!macmodal_enter()) {
		return;
	}

	NP2GamepadDialogController *controller = [[NP2GamepadDialogController alloc] init];
	s_activeGamepadController = controller;
	joymng_setpresshook(gamepadPressCallback);

	NSTimer *pollTimer = [NSTimer timerWithTimeInterval:(1.0 / 60.0)
												 target:controller
											   selector:@selector(pollGamepadEvents:)
											   userInfo:nil
												repeats:YES];
	[[NSRunLoop currentRunLoop] addTimer:pollTimer forMode:NSModalPanelRunLoopMode];

	NSInteger response = macmodal_run_panel(controller.panel);

	[pollTimer invalidate];
	joymng_setpresshook(NULL);
	s_activeGamepadController = nil;

	if (response == NSModalResponseOK) {
		[controller applyConfiguration];
	}
	macmodal_leave(FALSE);
}
