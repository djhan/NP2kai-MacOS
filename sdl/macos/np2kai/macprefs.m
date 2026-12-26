/**
 * @file	macprefs.m
 * @brief	macOS Preferences(`NSUserDefaults`) 설정 영속화, 창 위치 복원 및 Application Support 경로 구현
 */

#include "compiler.h"
#include <math.h>
#include <stdint.h>
#include <string.h>
#include "kbdmng.h"
#include "soundmng.h"
#include "macprefs.h"

static NSString *const kPrefWindowRectX = @"WindowRectX";
static NSString *const kPrefWindowRectY = @"WindowRectY";
static NSString *const kPrefWindowRectWidth = @"WindowRectWidth";
static NSString *const kPrefWindowRectHeight = @"WindowRectHeight";
static NSString *const kPrefLegacyMigrated = @"NP2KaiLegacyConfigMigrated";
static NSString *const kPrefSoundLatency = @"Latencys";
static NSString *const kPrefSoundLatencyMigrated = @"NP2KaiSoundLatencyMigrated";

/// `~/Library/Application Support/np2kai` 경로를 조회하고, 없으면 최초 1회 자동 생성한다.
///
/// - Returns: 생성된 지원 디렉터리 경로 (`NSString`). 조회 실패 시 `nil`.
static NSString *supportDirectoryPath(void) {

	static NSString *s_supportDirectory = nil;
	static dispatch_once_t onceToken;

	dispatch_once(&onceToken, ^{
		NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
																		 NSUserDomainMask,
																		 YES);
		NSString *basePath = (paths.count > 0) ? paths[0] : nil;
		if ((basePath != nil) && (basePath.length > 0)) {
			s_supportDirectory = [basePath stringByAppendingPathComponent:@"np2kai"];
			[[NSFileManager defaultManager] createDirectoryAtPath:s_supportDirectory
									  withIntermediateDirectories:YES
													   attributes:nil
															error:nil];
		}
	});
	return s_supportDirectory;
}

/// `NSString` 파일 시스템 경로를 대상 버퍼에 길이 검증 후 안전하게 복사한다.
///
/// - Parameters:
///   - pathString: 복사할 경로 문자열.
///   - outPath: 대상 버퍼.
///   - bufferSize: 대상 버퍼 크기(바이트).
/// - Returns: 복사에 성공하면 `TRUE`, 버퍼 부족 또는 빈 경로이면 `FALSE`.
static BOOL copyFoundationPath(NSString *pathString, char *outPath, int bufferSize) {

	if ((pathString == nil) || (outPath == NULL) || (bufferSize <= 0)) {
		return FALSE;
	}
	const char *fileSystemPath = pathString.fileSystemRepresentation;
	if ((fileSystemPath == NULL) || (strlen(fileSystemPath) >= (size_t)bufferSize)) {
		return FALSE;
	}
	milstr_ncpy(outPath, fileSystemPath, bufferSize);
	return TRUE;
}

/// 비트맵 배열의 지정 비트 위치를 읽거나 갱신한다.
static BOOL readBitmapFlag(const UINT8 *bytes, UINT bitPosition) {

	return ((bytes[bitPosition >> 3] >> (bitPosition & 7)) & 1) ? TRUE : FALSE;
}

static void writeBitmapFlag(UINT8 *bytes, UINT bitPosition, BOOL enabled) {

	UINT8 *target = bytes + (bitPosition >> 3);
	UINT8 mask = (UINT8)(1u << (bitPosition & 7));

	if (enabled) {
		*target |= mask;
	} else {
		*target &= (UINT8)~mask;
	}
}

void macprefs_load(const INITBL *table, UINT count) {

	@autoreleasepool {
		supportDirectoryPath();
		if ((table == NULL) || (count == 0)) {
			return;
		}
		NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

		for (UINT index = 0; index < count; index++) {
			const INITBL *entry = &table[index];
			if ((entry->item[0] == '\0') || (entry->value == NULL)) {
				continue;
			}
			NSString *preferenceKey = [NSString stringWithUTF8String:entry->item];
			if (preferenceKey == nil) {
				continue;
			}
			id storedObject = [defaults objectForKey:preferenceKey];
			if (storedObject == nil) {
				continue;
			}

			UINT16 baseType = entry->itemtype & INITYPE_MASK;
			switch (baseType) {
				case INITYPE_STR:
					if ([storedObject isKindOfClass:[NSString class]] && (entry->arg > 0)) {
						const char *utf8String = [(NSString *)storedObject UTF8String];
						if (utf8String != NULL) {
							milstr_ncpy((OEMCHAR *)entry->value, utf8String, entry->arg);
						}
					}
					break;

				case INITYPE_BOOL:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						*((UINT8 *)entry->value) = [(NSNumber *)storedObject boolValue] ? 1 : 0;
					}
					break;

				case INITYPE_BITMAP:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						writeBitmapFlag((UINT8 *)entry->value,
										entry->arg,
										[(NSNumber *)storedObject boolValue] ? TRUE : FALSE);
					}
					break;

				case INITYPE_ARGU32:
					if ([storedObject isKindOfClass:[NSData class]] && (entry->arg > 0)) {
						NSData *byteData = (NSData *)storedObject;
						NSUInteger maxBytes = (NSUInteger)entry->arg * sizeof(uint32_t);
						NSUInteger copyBytes = MIN(byteData.length, maxBytes);
						if (copyBytes > 0) {
							memcpy(entry->value, byteData.bytes, copyBytes);
						}
					}
					break;

				case INITYPE_ARGS16:
					if ([storedObject isKindOfClass:[NSData class]] && (entry->arg > 0)) {
						NSData *byteData = (NSData *)storedObject;
						NSUInteger maxBytes = (NSUInteger)entry->arg * sizeof(SINT16);
						NSUInteger copyBytes = MIN(byteData.length, maxBytes);
						if (copyBytes > 0) {
							memcpy(entry->value, byteData.bytes, copyBytes);
						}
					}
					break;

				case INITYPE_ARGH8:
					if ([storedObject isKindOfClass:[NSData class]] && (entry->arg > 0)) {
						NSData *byteData = (NSData *)storedObject;
						NSUInteger copyBytes = MIN(byteData.length, (NSUInteger)entry->arg);
						if (copyBytes > 0) {
							memcpy(entry->value, byteData.bytes, copyBytes);
						}
					}
					break;

				case INITYPE_SINT8:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						*((SINT8 *)entry->value) = (SINT8)[(NSNumber *)storedObject integerValue];
					}
					break;

				case INITYPE_SINT16:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						*((SINT16 *)entry->value) = (SINT16)[(NSNumber *)storedObject integerValue];
					}
					break;

				case INITYPE_SINT32:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						SINT32 loaded = (SINT32)[(NSNumber *)storedObject intValue];
						if (entry->itemtype & INIFLAG_MAX) {
							loaded = (SINT32)MIN((SINT64)loaded, (SINT64)(SINT32)entry->arg);
						}
						if (entry->itemtype & INIFLAG_AND) {
							loaded &= (SINT32)entry->arg;
						}
						*((SINT32 *)entry->value) = loaded;
					}
					break;

				case INITYPE_SINT64:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						*((SINT64 *)entry->value) = (SINT64)[(NSNumber *)storedObject longLongValue];
					}
					break;

				case INITYPE_UINT8:
				case INITYPE_HEX8:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						UINT8 loaded = (UINT8)[(NSNumber *)storedObject unsignedIntValue];
						if (entry->itemtype & INIFLAG_MAX) {
							loaded = (UINT8)MIN((UINT)loaded, entry->arg);
						}
						if (entry->itemtype & INIFLAG_AND) {
							loaded &= (UINT8)entry->arg;
						}
						*((UINT8 *)entry->value) = loaded;
					}
					break;

				case INITYPE_UINT16:
				case INITYPE_HEX16:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						*((UINT16 *)entry->value) = (UINT16)[(NSNumber *)storedObject unsignedIntValue];
					}
					break;

				case INITYPE_UINT32:
				case INITYPE_HEX32:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						UINT32 loaded = (UINT32)[(NSNumber *)storedObject unsignedIntValue];
						if (entry->itemtype & INIFLAG_AND) {
							loaded &= entry->arg;
						}
						*((UINT32 *)entry->value) = loaded;
					}
					break;

				case INITYPE_UINT64:
				case INITYPE_HEX64:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						*((UINT64 *)entry->value) = (UINT64)[(NSNumber *)storedObject unsignedLongLongValue];
					}
					break;

				case INITYPE_BYTE3:
					if ([storedObject isKindOfClass:[NSData class]]) {
						NSData *byteData = (NSData *)storedObject;
						NSUInteger copyBytes = MIN(byteData.length, 3u);
						if (copyBytes > 0) {
							memcpy(entry->value, byteData.bytes, copyBytes);
						}
					}
					break;

				case INITYPE_KB:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						*((UINT8 *)entry->value) = ([(NSNumber *)storedObject unsignedCharValue] == KEY_KEY101)
							? KEY_KEY101 : KEY_KEY106;
					}
					break;

				case INITYPE_SNDDRV:
					if ([storedObject isKindOfClass:[NSString class]]) {
						const char *driverName = [(NSString *)storedObject UTF8String];
						if (driverName != NULL) {
							UINT8 driverNum = snddrv_drv2num(driverName);
							if (driverNum == SNDDRV_SDL) {
								driverNum = SNDDRV_MACOS;
							}
							*((UINT8 *)entry->value) = driverNum;
						}
					}
					break;

				case INITYPE_INTERP:
					if ([storedObject isKindOfClass:[NSNumber class]]) {
						*((UINT8 *)entry->value) = (UINT8)[(NSNumber *)storedObject unsignedCharValue];
					}
					break;

				default:
					break;
			}
		}
	}
}

void macprefs_save(const INITBL *table, UINT count) {

	if ((table == NULL) || (count == 0)) {
		return;
	}

	@autoreleasepool {
		NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

		for (UINT index = 0; index < count; index++) {
			const INITBL *entry = &table[index];
			if ((entry->item[0] == '\0') || (entry->value == NULL)) {
				continue;
			}
			NSString *preferenceKey = [NSString stringWithUTF8String:entry->item];
			if (preferenceKey == nil) {
				continue;
			}

			UINT16 baseType = entry->itemtype & INITYPE_MASK;
			switch (baseType) {
				case INITYPE_STR: {
					NSString *stringValue = [NSString stringWithUTF8String:(const char *)entry->value];
					if (stringValue != nil) {
						[defaults setObject:stringValue forKey:preferenceKey];
					}
					break;
				}

				case INITYPE_BOOL:
					[defaults setBool:(*((const UINT8 *)entry->value) != 0) forKey:preferenceKey];
					break;

				case INITYPE_BITMAP:
					[defaults setBool:(readBitmapFlag((const UINT8 *)entry->value, entry->arg) ? YES : NO)
							   forKey:preferenceKey];
					break;

				case INITYPE_ARGU32:
					if (entry->arg > 0) {
						NSData *byteData = [NSData dataWithBytes:entry->value
														  length:(NSUInteger)entry->arg * sizeof(uint32_t)];
						[defaults setObject:byteData forKey:preferenceKey];
					}
					break;

				case INITYPE_ARGS16:
					if (entry->arg > 0) {
						NSData *byteData = [NSData dataWithBytes:entry->value
														  length:(NSUInteger)entry->arg * sizeof(SINT16)];
						[defaults setObject:byteData forKey:preferenceKey];
					}
					break;

				case INITYPE_ARGH8:
					if (entry->arg > 0) {
						NSData *byteData = [NSData dataWithBytes:entry->value length:(NSUInteger)entry->arg];
						[defaults setObject:byteData forKey:preferenceKey];
					}
					break;

				case INITYPE_SINT8:
					[defaults setObject:@(*((const SINT8 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_SINT16:
					[defaults setObject:@(*((const SINT16 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_SINT32:
					[defaults setObject:@(*((const SINT32 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_SINT64:
					[defaults setObject:@(*((const SINT64 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_UINT8:
				case INITYPE_HEX8:
					[defaults setObject:@(*((const UINT8 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_UINT16:
				case INITYPE_HEX16:
					[defaults setObject:@(*((const UINT16 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_UINT32:
				case INITYPE_HEX32:
					[defaults setObject:@(*((const UINT32 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_UINT64:
				case INITYPE_HEX64:
					[defaults setObject:@(*((const UINT64 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_BYTE3: {
					NSData *byteData = [NSData dataWithBytes:entry->value length:3u];
					[defaults setObject:byteData forKey:preferenceKey];
					break;
				}

				case INITYPE_KB:
				case INITYPE_INTERP:
					[defaults setObject:@(*((const UINT8 *)entry->value)) forKey:preferenceKey];
					break;

				case INITYPE_SNDDRV: {
					const char *driverName = snddrv_num2drv(*((const UINT8 *)entry->value));
					NSString *stringValue = (driverName != NULL)
						? [NSString stringWithUTF8String:driverName]
						: @"macos";
					if (stringValue != nil) {
						[defaults setObject:stringValue forKey:preferenceKey];
					}
					break;
				}

				default:
					break;
			}
		}
	}
}

BOOL macprefs_is_legacy_migrated(void) {

	return [[NSUserDefaults standardUserDefaults] boolForKey:kPrefLegacyMigrated] ? TRUE : FALSE;
}

void macprefs_mark_legacy_migrated(void) {

	[[NSUserDefaults standardUserDefaults] setBool:YES forKey:kPrefLegacyMigrated];
}

void macprefs_migrate_sound_latency(void) {

	@autoreleasepool {
		NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
		if ([defaults boolForKey:kPrefSoundLatencyMigrated]) {
			return;
		}
		if ([defaults integerForKey:kPrefSoundLatency] == 150) {
			[defaults setInteger:50 forKey:kPrefSoundLatency];
		}
		[defaults setBool:YES forKey:kPrefSoundLatencyMigrated];
	}
}

const char *macprefs_app_support_dir(void) {

	static char s_cachedDirectory[MAX_PATH];
	static BOOL s_initialized = FALSE;

	if (!s_initialized) {
		@autoreleasepool {
			if (copyFoundationPath(supportDirectoryPath(), s_cachedDirectory, sizeof(s_cachedDirectory))) {
				s_initialized = TRUE;
			}
		}
	}
	return s_initialized ? s_cachedDirectory : NULL;
}

BOOL macprefs_get_support_dir(char *outPath, int bufferSize) {

	if ((outPath == NULL) || (bufferSize <= 0)) {
		return FALSE;
	}
	@autoreleasepool {
		return copyFoundationPath(supportDirectoryPath(), outPath, bufferSize);
	}
}

BOOL macprefs_get_support_path(char *outPath, int bufferSize, const char *fileName) {

	if ((outPath == NULL) || (bufferSize <= 0) || (fileName == NULL) || (fileName[0] == '\0')) {
		return FALSE;
	}
	@autoreleasepool {
		NSString *directoryPath = supportDirectoryPath();
		NSString *nameString = [NSString stringWithUTF8String:fileName];
		if ((directoryPath == nil) || (nameString == nil)) {
			return FALSE;
		}
		NSString *combinedPath = [directoryPath stringByAppendingPathComponent:nameString];
		return copyFoundationPath(combinedPath, outPath, bufferSize);
	}
}

BOOL macprefs_get_shaders_dir(char *outPath, int bufferSize) {

	return macprefs_get_support_path(outPath, bufferSize, "shaders");
}

BOOL macprefs_load_window_rect(double *originX, double *originY, double *width, double *height) {

	if ((originX == NULL) || (originY == NULL) || (width == NULL) || (height == NULL)) {
		return FALSE;
	}
	@autoreleasepool {
		NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
		id storedX = [defaults objectForKey:kPrefWindowRectX];
		id storedY = [defaults objectForKey:kPrefWindowRectY];
		id storedWidth = [defaults objectForKey:kPrefWindowRectWidth];
		id storedHeight = [defaults objectForKey:kPrefWindowRectHeight];

		if ((![storedX isKindOfClass:[NSNumber class]]) ||
			(![storedY isKindOfClass:[NSNumber class]]) ||
			(![storedWidth isKindOfClass:[NSNumber class]]) ||
			(![storedHeight isKindOfClass:[NSNumber class]])) {
			return FALSE;
		}

		double loadedX = [(NSNumber *)storedX doubleValue];
		double loadedY = [(NSNumber *)storedY doubleValue];
		double loadedWidth = [(NSNumber *)storedWidth doubleValue];
		double loadedHeight = [(NSNumber *)storedHeight doubleValue];

		if ((!isfinite(loadedX)) || (!isfinite(loadedY)) ||
			(!isfinite(loadedWidth)) || (!isfinite(loadedHeight)) ||
			(loadedWidth <= 0.0) || (loadedHeight <= 0.0)) {
			return FALSE;
		}

		*originX = loadedX;
		*originY = loadedY;
		*width = loadedWidth;
		*height = loadedHeight;
		return TRUE;
	}
}

void macprefs_save_window_rect(double originX, double originY, double width, double height) {

	if ((!isfinite(originX)) || (!isfinite(originY)) ||
		(!isfinite(width)) || (!isfinite(height)) ||
		(width <= 0.0) || (height <= 0.0)) {
		return;
	}
	@autoreleasepool {
		NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
		[defaults setDouble:originX forKey:kPrefWindowRectX];
		[defaults setDouble:originY forKey:kPrefWindowRectY];
		[defaults setDouble:width forKey:kPrefWindowRectWidth];
		[defaults setDouble:height forKey:kPrefWindowRectHeight];
	}
}
