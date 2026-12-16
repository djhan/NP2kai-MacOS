/**
 * @file	macmodal.m
 * @brief	Cocoa 모달 대화상자 공통 라이프사이클 · UI 헬퍼 · `NSAlert` 및 `About` 패널 구현
 */

#include "compiler.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#include "macmodal.h"
#import "macsc55.h"
#include "scrnmng.h"
#include <vram/scrndraw.h>
#include "soundmng.h"
#include "mousemng.h"
#include "joymng.h"
#include "keystat.h"
#include "timing.h"

static int s_modalDepth = 0;
static const void *kModalPanelDelegateKey = &kModalPanelDelegateKey;

/// `ESC` 키 입력 시 모달 루프를 취소로 종료하는 `NSPanel` 서브클래스.
@interface NP2ModalPanel : NSPanel
@end

@implementation NP2ModalPanel

/// `ESC`(Cancel) 명령 시 모달 루프를 취소 코드로 종료한다.
///
/// - Parameters:
///   - sender: 이벤트를 전달한 객체.
- (void)cancelOperation:(id)sender {

	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseCancel];
}

@end

/// 모달 패널의 닫기(`X`) 버튼 이벤트를 처리하는 윈도우 델리게이트.
@interface NP2ModalPanelDelegate : NSObject <NSWindowDelegate>
@end

@implementation NP2ModalPanelDelegate

/// 닫기(`X`) 버튼 클릭 시 창을 파괴하지 않고 모달 루프를 취소로 종료한다.
///
/// - Parameters:
///   - sender: 닫기 요청을 받은 윈도우.
/// - Returns: 항상 `NO`.
- (BOOL)windowShouldClose:(NSWindow *)sender {

	(void)sender;
	[NSApp stopModalWithCode:NSModalResponseCancel];
	return NO;
}

@end

BOOL macmodal_isactive(void) {

	return (s_modalDepth > 0) ? TRUE : FALSE;
}

NSWindow *macmodal_main_window(void) {

	NSWindow *nativeWindow = (__bridge NSWindow *)scrnmng_getnativewindow();
	return (nativeWindow != nil) ? nativeWindow : [NSApp mainWindow];
}

BOOL macmodal_enter(void) {

	if (s_modalDepth > 0) {
		return FALSE;
	}
	s_modalDepth++;
	mousemng_setcapture(FALSE);
	keystat_allrelease();
	joymng_setpaused(TRUE);
	soundmng_stop();
	macsc55_set_paused(TRUE);
	return TRUE;
}

void macmodal_leave(BOOL shouldRedrawScreen) {

	NSWindow	*mainWindow;

	if (s_modalDepth <= 0) {
		return;
	}
	joymng_setpaused(FALSE);
	timing_reset();
	soundmng_play();
	macsc55_set_paused(FALSE);
	if (shouldRedrawScreen) {
		scrndraw_redraw();
	}
	mainWindow = macmodal_main_window();
	if (mainWindow != nil) {
		[mainWindow makeKeyAndOrderFront:nil];
	}
	s_modalDepth--;
}

NSPanel *macmodal_create_panel(NSString *title, NSSize contentSize) {

	NSRect				contentRect = NSMakeRect(0.0, 0.0, contentSize.width, contentSize.height);
	NSWindowStyleMask	styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable;
	NP2ModalPanel		*panel;
	NP2ModalPanelDelegate *panelDelegate;

	panel = [[NP2ModalPanel alloc] initWithContentRect:contentRect
											 styleMask:styleMask
											   backing:NSBackingStoreBuffered
												 defer:NO];
	panel.title = (title != nil) ? title : @"";
	panel.releasedWhenClosed = NO;
	panel.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
	panel.level = NSModalPanelWindowLevel;

	panelDelegate = [[NP2ModalPanelDelegate alloc] init];
	panel.delegate = panelDelegate;
	objc_setAssociatedObject(panel, kModalPanelDelegateKey, panelDelegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	return panel;
}

NSInteger macmodal_run_panel(NSPanel *panel) {

	NSInteger response;

	if (panel == nil) {
		return NSModalResponseCancel;
	}
	[panel center];
	[panel makeKeyAndOrderFront:nil];
	response = [NSApp runModalForWindow:panel];
	[panel orderOut:nil];
	return response;
}

int macdlg_mbox(const OEMCHAR *message, const OEMCHAR *title, UINT type) {

	if (!macmodal_enter()) {
		return 0;
	}

	@autoreleasepool {
		static const int buttonResultTable[6][3] = {
			{ DID_OK,		0,			0 },
			{ DID_OK,		DID_CANCEL,	0 },
			{ DID_ABORT,	DID_RETRY,	DID_IGNORE },
			{ DID_YES,		DID_NO,		DID_CANCEL },
			{ DID_YES,		DID_NO,		0 },
			{ DID_RETRY,	DID_NO,		0 }
		};
		NSAlert *alert = [[NSAlert alloc] init];
		NSString *titleString = ((title != NULL) && (title[0] != '\0')) ? [NSString stringWithUTF8String:title] : nil;
		NSString *messageString = (message != NULL) ? [NSString stringWithUTF8String:message] : nil;
		UINT buttonKind = type & 0x0f;
		NSModalResponse modalResponse;
		int selectedResult = 0;

		alert.messageText = (titleString != nil) ? titleString : @"Neko Project II kai";
		alert.informativeText = (messageString != nil) ? messageString : @"";

		switch (type & 0xf0) {
			case MBOX_ICONSTOP:
				alert.alertStyle = NSAlertStyleCritical;
				break;

			case MBOX_ICONEXCLAME:
				alert.alertStyle = NSAlertStyleWarning;
				break;

			default:
				alert.alertStyle = NSAlertStyleInformational;
				break;
		}

		if (buttonKind >= 6) {
			buttonKind = MBOX_OK;
		}
		switch (buttonKind) {
			case MBOX_OKCANCEL:
				[alert addButtonWithTitle:@"OK"];
				[alert addButtonWithTitle:@"Cancel"];
				break;

			case MBOX_ABORT:
				[alert addButtonWithTitle:@"Abort"];
				[alert addButtonWithTitle:@"Retry"];
				[alert addButtonWithTitle:@"Ignore"];
				break;

			case MBOX_YESNOCAN:
				[alert addButtonWithTitle:@"Yes"];
				[alert addButtonWithTitle:@"No"];
				[alert addButtonWithTitle:@"Cancel"];
				break;

			case MBOX_YESNO:
				[alert addButtonWithTitle:@"Yes"];
				[alert addButtonWithTitle:@"No"];
				break;

			case MBOX_RETRY:
				[alert addButtonWithTitle:@"Retry"];
				[alert addButtonWithTitle:@"No"];
				break;

			default:
				[alert addButtonWithTitle:@"OK"];
				break;
		}

		alert.window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
		modalResponse = [alert runModal];

		if (modalResponse == NSAlertFirstButtonReturn) {
			selectedResult = buttonResultTable[buttonKind][0];
		} else if (modalResponse == NSAlertSecondButtonReturn) {
			selectedResult = buttonResultTable[buttonKind][1];
		} else if (modalResponse == NSAlertThirdButtonReturn) {
			selectedResult = buttonResultTable[buttonKind][2];
		}

		macmodal_leave(FALSE);
		return selectedResult;
	}
}

void macmodal_show_timed_alert(NSString *messageText,
							   NSString *informativeText,
							   NSTimeInterval timeoutSeconds) {

	if (!macmodal_enter()) {
		return;
	}

	@autoreleasepool {
		NSAlert *alert = [[NSAlert alloc] init];
		alert.alertStyle = NSAlertStyleInformational;
		alert.messageText = (messageText != nil) ? messageText : @"Neko Project II kai";
		alert.informativeText = (informativeText != nil) ? informativeText : @"";

		NSString *confirmTitle = NSLocalizedString(@"alert.ok", @"OK");
		NSButton *dismissButton = [alert addButtonWithTitle:confirmTitle];
		alert.window.collectionBehavior =
			NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;

		__block BOOL isModalFinished = NO;
		NSTimer *autoCloseTimer = nil;
		if (timeoutSeconds > 0.0) {
			__weak NSButton *weakDismissButton = dismissButton;
			autoCloseTimer = [NSTimer timerWithTimeInterval:timeoutSeconds
													repeats:NO
													  block:^(NSTimer *timer) {
				(void)timer;
				if (!isModalFinished) {
					NSButton *button = weakDismissButton;
					if (button != nil) {
						[button performClick:nil];
					} else {
						[NSApp abortModal];
					}
				}
			}];
			[[NSRunLoop currentRunLoop] addTimer:autoCloseTimer forMode:NSRunLoopCommonModes];
		}

		[alert runModal];
		isModalFinished = YES;
		[autoCloseTimer invalidate];
	}

	macmodal_leave(FALSE);
}

void macdlg_about(void) {

	mousemng_setcapture(FALSE);
	@autoreleasepool {
		NSString *versionString = [NSString stringWithFormat:@"%s (%s) · IA-32",
								   NP2KAI_GIT_TAG, NP2KAI_GIT_HASH];
		NSDictionary<NSAboutPanelOptionKey, id> *aboutOptions = @{
			NSAboutPanelOptionApplicationName: @"Neko Project II kai",
			NSAboutPanelOptionApplicationVersion: versionString,
			NSAboutPanelOptionVersion: @""
		};
		[NSApp orderFrontStandardAboutPanelWithOptions:aboutOptions];
	}
}

NSButton *macmodal_create_checkbox(NSString *title, BOOL isChecked, id target, SEL action) {

	NSButton *checkbox = [NSButton checkboxWithTitle:(title != nil) ? title : @"" target:target action:action];
	checkbox.state = isChecked ? NSControlStateValueOn : NSControlStateValueOff;
	return checkbox;
}

NSArray<NSButton *> *macmodal_create_radios(NSArray<NSString *> *titles,
											 NSInteger selectedIndex,
											 id target,
											 SEL action) {

	NSMutableArray<NSButton *> *radioButtons = [NSMutableArray arrayWithCapacity:titles.count];
	for (NSInteger index = 0; index < (NSInteger)titles.count; index++) {
		NSButton *radio = [NSButton radioButtonWithTitle:titles[index] target:target action:action];
		radio.tag = index;
		radio.state = (index == selectedIndex) ? NSControlStateValueOn : NSControlStateValueOff;
		[radioButtons addObject:radio];
	}
	return radioButtons;
}

NSSlider *macmodal_create_slider(double minValue,
								 double maxValue,
								 double currentValue,
								 id target,
								 SEL action) {

	NSSlider *slider = [NSSlider sliderWithValue:currentValue
										minValue:minValue
										maxValue:maxValue
										  target:target
										  action:action];
	slider.continuous = YES;
	return slider;
}

NSTextField *macmodal_create_label(NSString *text, NSTextAlignment alignment, NSFont *font) {

	NSTextField *label = [NSTextField labelWithString:(text != nil) ? text : @""];
	label.alignment = alignment;
	if (font != nil) {
		label.font = font;
	}
	return label;
}

NSStackView *macmodal_create_ok_cancel_row(id target, SEL okAction, SEL cancelAction) {

	NSButton *cancelButton = [NSButton buttonWithTitle:@"Cancel" target:target action:cancelAction];
	cancelButton.keyEquivalent = @"\033";
	[cancelButton.widthAnchor constraintGreaterThanOrEqualToConstant:80.0].active = YES;

	NSButton *okButton = [NSButton buttonWithTitle:@"OK" target:target action:okAction];
	okButton.keyEquivalent = @"\r";
	[okButton.widthAnchor constraintGreaterThanOrEqualToConstant:80.0].active = YES;

	NSView *spacer = [[NSView alloc] init];
	[spacer setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSStackView *buttonRow = [NSStackView stackViewWithViews:@[spacer, cancelButton, okButton]];
	buttonRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
	buttonRow.spacing = 8.0;
	return buttonRow;
}

NSTextField *macmodal_create_section_header(NSString *title) {

	NSFont *headerFont = [NSFont boldSystemFontOfSize:[NSFont systemFontSize]];
	return macmodal_create_label(title, NSTextAlignmentLeft, headerFont);
}

NSBox *macmodal_create_separator(void) {

	NSBox *separator = [[NSBox alloc] init];
	separator.boxType = NSBoxSeparator;
	[separator.heightAnchor constraintEqualToConstant:1.0].active = YES;
	return separator;
}

NSStackView *macmodal_create_hstack(NSArray<NSView *> *views, CGFloat spacing) {

	NSStackView *row = [NSStackView stackViewWithViews:views];
	row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
	row.alignment = NSLayoutAttributeCenterY;
	row.spacing = spacing;
	return row;
}

NSGridView *macmodal_create_form_grid(void) {

	NSGridView *gridView = [NSGridView gridViewWithNumberOfColumns:2 rows:0];
	gridView.translatesAutoresizingMaskIntoConstraints = NO;
	gridView.rowSpacing = 10.0;
	gridView.columnSpacing = 12.0;
	gridView.yPlacement = NSGridCellPlacementCenter;
	[gridView columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
	[gridView columnAtIndex:1].xPlacement = NSGridCellPlacementLeading;
	[gridView setContentHuggingPriority:NSLayoutPriorityRequired
						 forOrientation:NSLayoutConstraintOrientationVertical];
	return gridView;
}

void macmodal_grid_add_section_header(NSGridView *gridView, NSString *title) {

	NSTextField *headerLabel = macmodal_create_section_header(title);
	NSGridRow *row = [gridView addRowWithViews:@[headerLabel, NSGridCell.emptyContentView]];
	[row mergeCellsInRange:NSMakeRange(0, 2)];
	[gridView cellForView:headerLabel].xPlacement = NSGridCellPlacementLeading;
}

void macmodal_grid_add_separator(NSGridView *gridView) {

	NSBox *separator = macmodal_create_separator();
	NSGridRow *row = [gridView addRowWithViews:@[separator, NSGridCell.emptyContentView]];
	[row mergeCellsInRange:NSMakeRange(0, 2)];
	row.topPadding = 4.0;
	row.bottomPadding = 4.0;
	[gridView cellForView:separator].xPlacement = NSGridCellPlacementFill;
}

NSView *macmodal_wrap_tab_content(NSView *contentView, NSEdgeInsets insets) {

	NSView *containerView = [[NSView alloc] initWithFrame:NSZeroRect];
	contentView.translatesAutoresizingMaskIntoConstraints = NO;
	[containerView addSubview:contentView];

	NSLayoutConstraint *bottomHugging =
		[contentView.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-insets.bottom];
	bottomHugging.priority = NSLayoutPriorityDefaultLow;

	[NSLayoutConstraint activateConstraints:@[
		[contentView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:insets.top],
		[contentView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:insets.left],
		[contentView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-insets.right],
		[contentView.bottomAnchor constraintLessThanOrEqualToAnchor:containerView.bottomAnchor constant:-insets.bottom],
		bottomHugging
	]];
	return containerView;
}

void macmodal_resize_panel_for_tab(NSPanel *panel,
								   NSTabView *tabView,
								   NSLayoutConstraint *tabHeightConstraint,
								   NSView *tabContentView,
								   CGFloat tabChromeHeight,
								   BOOL animate) {

	if ((panel == nil) || (tabView == nil) || (tabHeightConstraint == nil) || (tabContentView == nil)) {
		return;
	}
	[tabContentView layoutSubtreeIfNeeded];
	CGFloat contentHeight = ceil(tabContentView.fittingSize.height);
	tabHeightConstraint.constant = contentHeight + tabChromeHeight;

	NSView *rootView = panel.contentView;
	[rootView layoutSubtreeIfNeeded];
	CGFloat targetContentHeight = ceil(rootView.fittingSize.height);
	CGFloat currentContentWidth = rootView.bounds.size.width;
	if (currentContentWidth <= 0.0) {
		currentContentWidth = ceil(rootView.fittingSize.width);
	}

	NSRect currentFrame = panel.frame;
	NSRect desiredFrame = [panel frameRectForContentRect:NSMakeRect(0.0, 0.0, currentContentWidth, targetContentHeight)];
	desiredFrame.origin.x = currentFrame.origin.x;
	desiredFrame.origin.y = NSMaxY(currentFrame) - desiredFrame.size.height;
	[panel setFrame:desiredFrame display:YES animate:animate];
}

void macmodal_set_allowed_extensions(NSSavePanel *panel, NSArray<NSString *> *extensions) {

	if ((panel == nil) || (extensions == nil)) {
		return;
	}
	NSMutableArray<UTType *> *contentTypes = [NSMutableArray arrayWithCapacity:extensions.count];
	for (NSString *extension in extensions) {
		if (extension.length == 0) {
			continue;
		}
		UTType *contentType = [UTType typeWithFilenameExtension:extension];
		if (contentType != nil) {
			[contentTypes addObject:contentType];
		}
	}
	panel.allowedContentTypes = contentTypes;
}
