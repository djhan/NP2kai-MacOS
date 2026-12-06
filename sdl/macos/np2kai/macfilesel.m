/**
 * @file	macfilesel.m
 * @brief	macOS NSOpenPanel / NSSavePanel 기반 파일 선택(FDD/HDD/CD/Font/BMP/S98) 구현
 */

#include <compiler.h>
#include <diskimage/fddfile.h>
#include <dosio.h>
#include <fdd/diskdrv.h>
#include <fdd/sxsi.h>
#include <font/font.h>
#include <io/iocore.h>
#include <np2.h>
#include <pccore.h>
#if defined(SUPPORT_S98)
#include <sound/s98.h>
#endif
#include <sysmng.h>
#include <vram/scrnsave.h>
#if defined(SUPPORT_WAB)
#include <wab/wab.h>
#include <wab/wabbmpsave.h>
#endif

#import <Cocoa/Cocoa.h>

#import "macfilesel.h"
#import "macmodal.h"
#import "macprefs.h"

/// 파일 다이얼로그에 사용할 초기 디렉터리 `NSURL`을 결정한다.
static NSURL *resolveInitialDirectoryURL(const OEMCHAR *preferredFilePath,
										 const OEMCHAR *fallbackFolderPath) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSMutableArray<NSString *> *candidates = [NSMutableArray array];

	if ((preferredFilePath != NULL) && (preferredFilePath[0] != '\0')) {
		NSString *filePath = [NSString stringWithUTF8String:preferredFilePath];
		if (filePath.length > 0) {
			[candidates addObject:[filePath stringByDeletingLastPathComponent]];
		}
	}
	if ((fallbackFolderPath != NULL) && (fallbackFolderPath[0] != '\0')) {
		NSString *folderPath = [NSString stringWithUTF8String:fallbackFolderPath];
		if (folderPath.length > 0) {
			[candidates addObject:folderPath];
		}
	}

	char supportPath[MAX_PATH];
	if (macprefs_get_support_dir(supportPath, sizeof(supportPath)) && (supportPath[0] != '\0')) {
		NSString *supportDirectory = [NSString stringWithUTF8String:supportPath];
		if (supportDirectory.length > 0) {
			[candidates addObject:supportDirectory];
		}
	}

	char currentDirectory[MAX_PATH];
	file_cpyname(currentDirectory, file_getcd(""), sizeof(currentDirectory));
	if (currentDirectory[0] != '\0') {
		NSString *cdPath = [NSString stringWithUTF8String:currentDirectory];
		if (cdPath.length > 0) {
			[candidates addObject:cdPath];
		}
	}

	for (NSString *candidate in candidates) {
		BOOL isDirectory = NO;
		if ([fileManager fileExistsAtPath:candidate isDirectory:&isDirectory] && isDirectory) {
			return [NSURL fileURLWithPath:candidate isDirectory:YES];
		}
	}
	return nil;
}

/// 선택한 파일 경로의 부모 디렉터리를 상태 폴더 버퍼(`*folder`)에 기억한다.
static void rememberParentFolder(const OEMCHAR *selectedFilePath,
								 OEMCHAR *folderBuffer,
								 int folderBufferSize) {
	if ((selectedFilePath == NULL) || (folderBuffer == NULL) || (folderBufferSize <= 0)) {
		return;
	}
	NSString *pathString = [NSString stringWithUTF8String:selectedFilePath];
	NSString *parentDir = [pathString stringByDeletingLastPathComponent];
	if ((parentDir != nil) && (parentDir.length > 0)) {
		file_cpyname(folderBuffer, parentDir.UTF8String, folderBufferSize);
	}
}

/// `NSOpenPanel`을 실행해 허용된 확장자의 단일 파일 경로를 선택한다.
static BOOL runOpenPanelForFile(NSString *panelTitle,
								NSArray<NSString *> *allowedExtensions,
								const OEMCHAR *preferredFilePath,
								const OEMCHAR *fallbackFolderPath,
								NSView *accessoryView,
								OEMCHAR *outSelectedPath,
								int outBufferSize) {
	NSOpenPanel *openPanel = [NSOpenPanel openPanel];
	openPanel.canChooseFiles = YES;
	openPanel.canChooseDirectories = NO;
	openPanel.allowsMultipleSelection = NO;
	openPanel.title = panelTitle;
	openPanel.accessoryView = accessoryView;
	macmodal_set_allowed_extensions(openPanel, allowedExtensions);
	openPanel.collectionBehavior = (NSWindowCollectionBehaviorMoveToActiveSpace |
									NSWindowCollectionBehaviorFullScreenAuxiliary);

	NSURL *initialURL = resolveInitialDirectoryURL(preferredFilePath, fallbackFolderPath);
	if (initialURL != nil) {
		openPanel.directoryURL = initialURL;
	}

	if ([openPanel runModal] == NSModalResponseOK) {
		const char *fsPath = openPanel.URL.fileSystemRepresentation;
		if (fsPath != NULL) {
			file_cpyname(outSelectedPath, fsPath, outBufferSize);
			return TRUE;
		}
	}
	return FALSE;
}

void macdlg_fdd(REG8 driveNumber) {
	if (driveNumber >= MAX_FDDFILE) {
		return;
	}
	if (!macmodal_enter()) {
		return;
	}

	@autoreleasepool {
		NSArray<NSString *> *floppyExtensions = @[
			@"d88", @"88d", @"d98", @"98d", @"fdi", @"xdf", @"hdm",
			@"dup", @"2hd", @"tfd", @"nfd", @"fdd", @"hd4", @"hd5",
			@"hd9", @"h01", @"hdb", @"ddb", @"dd6", @"dd9", @"dcp",
			@"dcu", @"flp", @"bin", @"fim", @"img", @"ima", @"vfd"
		];
		NSString *panelTitle = [NSString stringWithFormat:@"Select Floppy Image (FDD%u)",
								(unsigned int)(driveNumber + 1)];

		NSButton *readOnlyCheck = macmodal_create_checkbox(@"Open as Read-Only", NO, nil, nil);
		NSStackView *accessory = macmodal_create_hstack(@[ readOnlyCheck ], 8.0);
		accessory.edgeInsets = NSEdgeInsetsMake(8.0, 12.0, 8.0, 12.0);

		OEMCHAR selectedPath[MAX_PATH];
		if (runOpenPanelForFile(panelTitle,
								floppyExtensions,
								fdd_diskname(driveNumber),
								fddfolder,
								accessory,
								selectedPath,
								NELEMENTS(selectedPath))) {
			rememberParentFolder(selectedPath, fddfolder, NELEMENTS(fddfolder));
			int isReadOnly = ([readOnlyCheck state] == NSControlStateValueOn) ? 1 : 0;
			diskdrv_setfdd(driveNumber, selectedPath, isReadOnly);
		}
	}

	macmodal_leave(FALSE);
}

void macdlg_hdd(REG8 driveNumber) {
	UINT slotIndex = (UINT)(driveNumber & 0x0f);
	const OEMCHAR *currentPath = NULL;
	NSArray<NSString *> *extensions = nil;
	NSString *panelTitle = nil;

	if (!(driveNumber & 0x20)) {
#if defined(SUPPORT_IDEIO)
		if (slotIndex < 4) {
			if (np2cfg.idetype[slotIndex] == SXSIDEV_CDROM) {
				currentPath = np2cfg.idecd[slotIndex];
				extensions = @[ @"iso", @"cue", @"ccd", @"mds", @"nrg" ];
				panelTitle = [NSString stringWithFormat:@"Select IDE CD-ROM Image (#%u)",
							  (unsigned int)(slotIndex + 1)];
			} else if (np2cfg.idetype[slotIndex] == SXSIDEV_HDD) {
				currentPath = np2cfg.sasihdd[slotIndex];
				extensions = @[ @"thd", @"nhd", @"hdi", @"vhd", @"sln" ];
				panelTitle = [NSString stringWithFormat:@"Select IDE HDD Image (#%u)",
							  (unsigned int)(slotIndex + 1)];
			}
		}
#else
		if (slotIndex < 2) {
			currentPath = np2cfg.sasihdd[slotIndex];
			extensions = @[ @"thd", @"nhd", @"hdi", @"vhd", @"sln" ];
			panelTitle = [NSString stringWithFormat:@"Select SASI%u HDD Image",
						  (unsigned int)(slotIndex + 1)];
		}
#endif
	}
#if defined(SUPPORT_SCSI)
	else if (slotIndex < 4) {
		currentPath = np2cfg.scsihdd[slotIndex];
		extensions = @[ @"hdd", @"hdn", @"nhd", @"hdi" ];
		panelTitle = [NSString stringWithFormat:@"Select SCSI #%u HDD Image",
					  (unsigned int)slotIndex];
	}
#endif

	if ((extensions == nil) || (panelTitle == nil)) {
		return;
	}
	if (!macmodal_enter()) {
		return;
	}

	@autoreleasepool {
		OEMCHAR selectedPath[MAX_PATH];
		if (runOpenPanelForFile(panelTitle,
								extensions,
								currentPath,
								hddfolder,
								nil,
								selectedPath,
								NELEMENTS(selectedPath))) {
			rememberParentFolder(selectedPath, hddfolder, NELEMENTS(hddfolder));
			diskdrv_setsxsi(driveNumber, selectedPath);
		}
	}

	macmodal_leave(FALSE);
}

void macdlg_font(void) {
	if (!macmodal_enter()) {
		return;
	}

	@autoreleasepool {
		OEMCHAR selectedPath[MAX_PATH];
		if (runOpenPanelForFile(@"Select Font File",
								@[ @"bmp", @"rom" ],
								np2cfg.fontfile,
								NULL,
								nil,
								selectedPath,
								NELEMENTS(selectedPath))) {
			if (font_load(selectedPath, FALSE, np2cfg.fontface)) {
				gdcs.textdisp |= GDCSCRN_ALLDRAW2;
				file_cpyname(np2cfg.fontfile, selectedPath, NELEMENTS(np2cfg.fontfile));
				sysmng_update(SYS_UPDATECFG);
			}
		}
	}

	macmodal_leave(TRUE);
}

void macdlg_bmpsave(void) {
	if (!macmodal_enter()) {
		return;
	}

	@autoreleasepool {
		NSSavePanel *savePanel = [NSSavePanel savePanel];
		savePanel.title = @"Save Screen BMP";
		savePanel.nameFieldStringValue = [NSString stringWithFormat:@"NP2_%04u.bmp", bmpfilenumber];
		savePanel.showsTagField = NO;
		savePanel.collectionBehavior = (NSWindowCollectionBehaviorMoveToActiveSpace |
										NSWindowCollectionBehaviorFullScreenAuxiliary);
		macmodal_set_allowed_extensions(savePanel, @[ @"bmp" ]);

		NSURL *initialURL = resolveInitialDirectoryURL(NULL, bmpfilefolder);
		if (initialURL != nil) {
			savePanel.directoryURL = initialURL;
		}

		if ([savePanel runModal] == NSModalResponseOK) {
			const char *fsPath = savePanel.URL.fileSystemRepresentation;
			if (fsPath != NULL) {
				OEMCHAR targetPath[MAX_PATH];
				file_cpyname(targetPath, fsPath, NELEMENTS(targetPath));
				rememberParentFolder(targetPath, bmpfilefolder, NELEMENTS(bmpfilefolder));

#if defined(SUPPORT_WAB)
				if (np2wab.relay & 0x03) {
					np2wab_writebmp(targetPath);
				} else
#endif
				{
					SCRNSAVE bmp = scrnsave_create();
					if (bmp != NULL) {
						scrnsave_writebmp(bmp, targetPath, SCRNSAVE_AUTO);
						scrnsave_destroy(bmp);
					}
				}

				bmpfilenumber = (bmpfilenumber + 1) % 1000000;
			}
		}
	}

	macmodal_leave(FALSE);
}

void macdlg_s98logging(void) {
#if defined(SUPPORT_S98)
	if (s98logging || S98_isopened()) {
		S98_close();
		s98logging = FALSE;
		return;
	}
	if (!macmodal_enter()) {
		return;
	}

	@autoreleasepool {
		NSSavePanel *savePanel = [NSSavePanel savePanel];
		savePanel.title = @"Start S98 Logging";
		savePanel.nameFieldStringValue = @"np2_0000.s98";
		savePanel.showsTagField = NO;
		savePanel.collectionBehavior = (NSWindowCollectionBehaviorMoveToActiveSpace |
										NSWindowCollectionBehaviorFullScreenAuxiliary);
		macmodal_set_allowed_extensions(savePanel, @[ @"s98" ]);

		NSURL *initialURL = resolveInitialDirectoryURL(NULL, NULL);
		if (initialURL != nil) {
			savePanel.directoryURL = initialURL;
		}

		if ([savePanel runModal] == NSModalResponseOK) {
			const char *fsPath = savePanel.URL.fileSystemRepresentation;
			if (fsPath != NULL) {
				OEMCHAR targetPath[MAX_PATH];
				file_cpyname(targetPath, fsPath, NELEMENTS(targetPath));
				if (S98_open(targetPath) == SUCCESS) {
					s98logging = TRUE;
				}
			}
		}
	}

	macmodal_leave(FALSE);
#endif
}
