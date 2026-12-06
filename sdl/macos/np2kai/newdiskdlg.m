/**
 * @file	newdiskdlg.m
 * @brief	macOS NSSavePanel 기반 신규 디스크 이미지(HDI/NHD/VHD/D88) 생성 대화상자 구현
 */

#include <compiler.h>
#include <diskimage/fddfile.h>
#include <dosio.h>
#include <fdd/newdisk.h>
#include <pccore.h>

#import <Cocoa/Cocoa.h>

#import "macmodal.h"
#import "newdiskdlg.h"

enum {
	NP2_NEWDISK_HDI = 0,
	NP2_NEWDISK_NHD,
#if defined(SUPPORT_VPCVHD)
	NP2_NEWDISK_VHD,
#endif
	NP2_NEWDISK_D88
};

enum {
	NP2_HDD_MIN_MB = 5,
	NP2_HDD_MAX_MB = 8192
};

typedef struct {
	UINT		hddType;
	const char	*label;
} NP2HdiPreset;

static const NP2HdiPreset s_hdiPresets[] = {
	{ 0, "5MB" },
	{ 1, "10MB" },
	{ 2, "15MB" },
	{ 3, "20MB" },
	{ 5, "30MB" },
	{ 6, "40MB" },
};

static NSString * const s_hddSizePresets[] = {
	@"20", @"40", @"65", @"80", @"128", @"256", @"512", @"1024", @"2048"
};

/// `NSSavePanel` 하단에 부착되는 디스크 형식 및 용량 설정 액세서리 컨트롤러.
@interface NP2NewDiskAccessoryController : NSObject {
@private
	__weak NSSavePanel	*_savePanel;
	NSStackView			*_accessoryView;
	NSPopUpButton		*_formatPopup;
	NSPopUpButton		*_hdiSizePopup;
	NSComboBox			*_hddSizeCombo;
	NSPopUpButton		*_fddTypePopup;
	NSTextField			*_fddLabelField;
	NSView				*_hdiRow;
	NSView				*_hddSizeRow;
	NSView				*_fddRow;
}

@property (nonatomic, readonly) NSView *accessoryView;

/// 지정한 `NSSavePanel`과 연동된 액세서리 뷰 컨트롤러를 초기화한다.
- (instancetype)initWithSavePanel:(NSSavePanel *)savePanel;

/// 선택된 디스크 형식(`NP2_NEWDISK_*`)을 반환한다.
- (NSInteger)selectedFormatKind;

/// 선택된 HDI 용량 타입 코드를 반환한다.
- (UINT)selectedHdiType;

/// 입력된 HDD 용량(MB)을 `NP2_HDD_MIN_MB` ~ `NP2_HDD_MAX_MB` 범위로 반환한다.
- (UINT)selectedHddSizeMegabytes;

/// 선택된 FDD 이미지 타입 바이트(`DISKTYPE_*`)를 반환한다.
- (REG8)selectedFddType;

/// Shift-JIS 기준 16바이트 이하로 잘린 D88 볼륨 라벨(UTF-8)을 반환한다.
- (NSString *)trimmedVolumeLabel;

@end

static NSStackView *createLabeledRow(NSString *labelTitle, NSArray<NSView *> *views) {
	NSTextField *prefixLabel = macmodal_create_label(labelTitle, NSTextAlignmentRight, nil);
	[prefixLabel.widthAnchor constraintEqualToConstant:64.0].active = YES;

	NSMutableArray<NSView *> *rowViews = [NSMutableArray arrayWithObject:prefixLabel];
	[rowViews addObjectsFromArray:views];
	return macmodal_create_hstack(rowViews, 8.0);
}

@implementation NP2NewDiskAccessoryController

@synthesize accessoryView = _accessoryView;

- (instancetype)initWithSavePanel:(NSSavePanel *)savePanel {
	self = [super init];
	if (self) {
		_savePanel = savePanel;
		[self buildViews];
	}
	return self;
}

/// 액세서리 뷰와 형식별 옵션 컨트롤을 구성한다.
- (void)buildViews {
	_formatPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	[_formatPopup addItemWithTitle:@"HDI (SASI/IDE HDD)"];
	[[_formatPopup lastItem] setTag:NP2_NEWDISK_HDI];
	[_formatPopup addItemWithTitle:@"NHD (IDE HDD)"];
	[[_formatPopup lastItem] setTag:NP2_NEWDISK_NHD];
#if defined(SUPPORT_VPCVHD)
	[_formatPopup addItemWithTitle:@"VHD (Virtual PC HDD)"];
	[[_formatPopup lastItem] setTag:NP2_NEWDISK_VHD];
#endif
	[_formatPopup addItemWithTitle:@"D88 (Floppy Disk)"];
	[[_formatPopup lastItem] setTag:NP2_NEWDISK_D88];
	[_formatPopup setTarget:self];
	[_formatPopup setAction:@selector(onFormatChanged:)];

	_hdiSizePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	for (size_t index = 0; index < NELEMENTS(s_hdiPresets); index++) {
		[_hdiSizePopup addItemWithTitle:[NSString stringWithUTF8String:s_hdiPresets[index].label]];
	}
	[_hdiSizePopup selectItemAtIndex:3];

	_hddSizeCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(0, 0, 96, 26)];
	[_hddSizeCombo addItemsWithObjectValues:[NSArray arrayWithObjects:s_hddSizePresets
																count:NELEMENTS(s_hddSizePresets)]];
	[_hddSizeCombo setStringValue:s_hddSizePresets[0]];
	[_hddSizeCombo.widthAnchor constraintEqualToConstant:96.0].active = YES;

	_fddTypePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	[_fddTypePopup addItemsWithTitles:@[ @"2DD", @"2HD" ]];
	if (np2cfg.usefd144) {
		[_fddTypePopup addItemWithTitle:@"1.44MB"];
	}
	[_fddTypePopup selectItemAtIndex:1];

	_fddLabelField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 150, 22)];
	[_fddLabelField setPlaceholderString:@"(up to 16 SJIS bytes)"];
	[_fddLabelField.widthAnchor constraintEqualToConstant:150.0].active = YES;

	NSString *rangeText = [NSString stringWithFormat:@"MB (%d–%d MB)", NP2_HDD_MIN_MB, NP2_HDD_MAX_MB];
	_hdiRow = createLabeledRow(@"Size:", @[ _hdiSizePopup ]);
	_hddSizeRow = createLabeledRow(@"Size:", @[ _hddSizeCombo, macmodal_create_label(rangeText, NSTextAlignmentLeft, nil) ]);
	_fddRow = createLabeledRow(@"Type:", @[
		_fddTypePopup,
		macmodal_create_label(@"Label:", NSTextAlignmentRight, nil),
		_fddLabelField
	]);

	NSView *formatRow = createLabeledRow(@"Format:", @[ _formatPopup ]);
	_accessoryView = [NSStackView stackViewWithViews:@[ formatRow, _hdiRow, _hddSizeRow, _fddRow ]];
	_accessoryView.orientation = NSUserInterfaceLayoutOrientationVertical;
	_accessoryView.alignment = NSLayoutAttributeLeading;
	_accessoryView.spacing = 8.0;
	_accessoryView.edgeInsets = NSEdgeInsetsMake(10.0, 12.0, 10.0, 12.0);

	[self syncFormatUI];
}

/// 선택된 디스크 형식에 맞게 입력 행 표시 여부와 파일 확장자를 갱신한다.
- (void)syncFormatUI {
	NSInteger kind = [self selectedFormatKind];
	_hdiRow.hidden = (kind != NP2_NEWDISK_HDI);
#if defined(SUPPORT_VPCVHD)
	_hddSizeRow.hidden = ((kind != NP2_NEWDISK_NHD) && (kind != NP2_NEWDISK_VHD));
#else
	_hddSizeRow.hidden = (kind != NP2_NEWDISK_NHD);
#endif
	_fddRow.hidden = (kind != NP2_NEWDISK_D88);

	NSString *extension = @"hdi";
	if (kind == NP2_NEWDISK_NHD) {
		extension = @"nhd";
	}
#if defined(SUPPORT_VPCVHD)
	else if (kind == NP2_NEWDISK_VHD) {
		extension = @"vhd";
	}
#endif
	else if (kind == NP2_NEWDISK_D88) {
		extension = @"d88";
	}

	NSSavePanel *panel = _savePanel;
	if (panel != nil) {
		macmodal_set_allowed_extensions(panel, @[ extension ]);
	}
}

- (void)onFormatChanged:(id)sender {
	(void)sender;
	[self syncFormatUI];
}

- (NSInteger)selectedFormatKind {
	return [[_formatPopup selectedItem] tag];
}

- (UINT)selectedHdiType {
	NSInteger selectedIndex = [_hdiSizePopup indexOfSelectedItem];
	if ((selectedIndex < 0) || ((size_t)selectedIndex >= NELEMENTS(s_hdiPresets))) {
		return 3;
	}
	return s_hdiPresets[selectedIndex].hddType;
}

- (UINT)selectedHddSizeMegabytes {
	int value = [_hddSizeCombo intValue];
	return (UINT)MIN(MAX(value, NP2_HDD_MIN_MB), NP2_HDD_MAX_MB);
}

- (REG8)selectedFddType {
	switch ([_fddTypePopup indexOfSelectedItem]) {
		case 0:
			return (REG8)(DISKTYPE_2DD << 4);
		case 1:
			return (REG8)(DISKTYPE_2HD << 4);
		default:
			return (REG8)((DISKTYPE_2HD << 4) + 1);
	}
}

- (NSString *)trimmedVolumeLabel {
	NSString *sourceText = [_fddLabelField stringValue];
	NSMutableString *trimmed = [NSMutableString string];
	__block NSUInteger byteCount = 0;

	[sourceText enumerateSubstringsInRange:NSMakeRange(0, sourceText.length)
								   options:NSStringEnumerationByComposedCharacterSequences
								usingBlock:^(NSString *substring, NSRange r1, NSRange r2, BOOL *stop) {
		(void)r1;
		(void)r2;
		NSData *sjisData = [substring dataUsingEncoding:NSShiftJISStringEncoding];
		if ((sjisData == nil) || (byteCount + sjisData.length > 16)) {
			*stop = YES;
			return;
		}
		byteCount += sjisData.length;
		[trimmed appendString:substring];
	}];
	return trimmed;
}

@end

void macdlg_newdisk(void) {
	if (!macmodal_enter()) {
		return;
	}
	@autoreleasepool {
		NSSavePanel *panel = [NSSavePanel savePanel];
		panel.title = @"Create New Disk Image";
		panel.nameFieldStringValue = @"newdisk";
		panel.showsTagField = NO;
		panel.collectionBehavior = (NSWindowCollectionBehaviorMoveToActiveSpace |
									NSWindowCollectionBehaviorFullScreenAuxiliary);

		char currentDirectory[MAX_PATH];
		file_cpyname(currentDirectory, file_getcd(""), sizeof(currentDirectory));
		NSString *dirPath = [NSString stringWithUTF8String:currentDirectory];
		if ((dirPath != nil) && (dirPath.length > 0)) {
			panel.directoryURL = [NSURL fileURLWithPath:dirPath isDirectory:YES];
		}

		NP2NewDiskAccessoryController *accessory =
			[[NP2NewDiskAccessoryController alloc] initWithSavePanel:panel];
		panel.accessoryView = accessory.accessoryView;

		if ([panel runModal] == NSModalResponseOK) {
			const char *fsPath = panel.URL.fileSystemRepresentation;
			if (fsPath != NULL) {
				OEMCHAR targetPath[MAX_PATH];
				file_cpyname(targetPath, fsPath, NELEMENTS(targetPath));

				switch ([accessory selectedFormatKind]) {
					case NP2_NEWDISK_HDI:
						newdisk_hdi(targetPath, [accessory selectedHdiType]);
						break;

					case NP2_NEWDISK_NHD:
						newdisk_nhd(targetPath, [accessory selectedHddSizeMegabytes]);
						break;

#if defined(SUPPORT_VPCVHD)
					case NP2_NEWDISK_VHD:
						newdisk_vpcvhd(targetPath, [accessory selectedHddSizeMegabytes]);
						break;
#endif

					case NP2_NEWDISK_D88: {
						OEMCHAR labelBuffer[64];
						const char *utf8Label = [[accessory trimmedVolumeLabel] UTF8String];
						file_cpyname(labelBuffer,
									 (utf8Label != NULL) ? utf8Label : "",
									 NELEMENTS(labelBuffer));
						newdisk_fdd(targetPath, [accessory selectedFddType], labelBuffer);
						break;
					}

					default:
						break;
				}
			}
		}
	}
	macmodal_leave(FALSE);
}
