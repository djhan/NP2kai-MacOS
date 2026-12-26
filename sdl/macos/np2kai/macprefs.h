/**
 * @file	macprefs.h
 * @brief	macOS Preferences(`NSUserDefaults`) 기반 설정 · 창 복원 및 Application Support 경로 관리
 */

#pragma once

#include "ini.h"

#ifdef __cplusplus
extern "C" {
#endif

/// `NSUserDefaults`에서 `INITBL` 항목을 읽어 각 설정 변수에 복원한다.
///
/// - Parameters:
///   - table: 읽어들일 설정 항목 테이블 (`INITBL` 배열).
///   - count: `table`의 항목 개수.
///
/// - Note: Preferences에 아직 저장되지 않은 키는 기존 기본값을 유지한다.
void macprefs_load(const INITBL *table, UINT count);

/// `INITBL` 항목 전체를 `NSUserDefaults`에 저장한다.
///
/// - Parameters:
///   - table: 저장할 설정 항목 테이블 (`INITBL` 배열).
///   - count: `table`의 항목 개수.
void macprefs_save(const INITBL *table, UINT count);

/// 구형 `.cfg` 파일 마이그레이션을 이미 수행했는지 반환한다.
///
/// - Returns: 마이그레이션 완료 상태이면 `TRUE`, 최초 실행이면 `FALSE`.
BOOL macprefs_is_legacy_migrated(void);

/// 구형 `.cfg` 파일 마이그레이션 완료 플래그를 기록한다.
void macprefs_mark_legacy_migrated(void);

/// 저장된 사운드 버퍼가 이전 기본값(150ms)이면 새 기본값(50ms)으로 한 번만 바꾼다.
///
/// - Note: 이후 사용자가 150ms 를 다시 고르면 그대로 유지한다. `macprefs_load()` 전에 호출한다.
void macprefs_migrate_sound_latency(void);

/// macOS 표준 Application Support 아래 `np2kai` 디렉터리 경로(`~/Library/Application Support/np2kai`)를 반환한다.
///
/// - Returns: 디렉터리 UTF-8 경로 문자열 (최초 호출 시 자동 생성). 조회 실패 시 `NULL`.
const char *macprefs_app_support_dir(void);

/// macOS 표준 Application Support 아래 `np2kai` 디렉터리 경로를 버퍼에 복사한다.
///
/// - Parameters:
///   - outPath: UTF-8 경로 문자열을 저장할 버퍼.
///   - bufferSize: `outPath` 버퍼 크기(바이트).
/// - Returns: 디렉터리 확인 및 복사에 성공하면 `TRUE`, 버퍼 부족 등 실패 시 `FALSE`.
BOOL macprefs_get_support_dir(char *outPath, int bufferSize);

/// macOS 표준 Application Support 아래 지정 파일의 전체 경로를 버퍼에 복사한다.
///
/// - Parameters:
///   - outPath: UTF-8 전체 경로를 저장할 버퍼.
///   - bufferSize: `outPath` 버퍼 크기(바이트).
///   - fileName: 지원 폴더 아래에 결합할 파일 이름.
/// - Returns: 경로 구성 및 복사에 성공하면 `TRUE`, 인자가 잘못되었거나 버퍼가 부족하면 `FALSE`.
BOOL macprefs_get_support_path(char *outPath, int bufferSize, const char *fileName);

/// macOS 표준 Application Support 아래 `np2kai/shaders` 디렉터리 경로를 버퍼에 복사한다.
///
/// - Parameters:
///   - outPath: UTF-8 경로 문자열을 저장할 버퍼.
///   - bufferSize: `outPath` 버퍼 크기(바이트).
/// - Returns: 경로 구성 및 복사에 성공하면 `TRUE`, 버퍼 부족 등 실패 시 `FALSE`.
///
/// - Note: 상위 `np2kai` 디렉터리는 생성하지만 `shaders` 폴더 자체는 미리 생성하지 않는다.
///   (`macshader_ensure_default_shaders()`가 폴더 미존재 여부를 판별해 기본 쉐이더를 설치한다.)
BOOL macprefs_get_shaders_dir(char *outPath, int bufferSize);

/// `NSUserDefaults`에서 저장된 메인 창 콘텐츠 영역의 스크린 좌표와 크기를 읽어온다.
///
/// - Parameters:
///   - originX: 콘텐츠 영역 왼쪽 X 좌표를 받을 포인터.
///   - originY: 콘텐츠 영역 아래쪽 Y 좌표를 받을 포인터.
///   - width: 콘텐츠 영역 너비(pt)를 받을 포인터.
///   - height: 콘텐츠 영역 높이(pt)를 받을 포인터.
/// - Returns: 유효한 창 위치·크기가 모두 저장되어 있으면 `TRUE`, 아니면 `FALSE`.
BOOL macprefs_load_window_rect(double *originX, double *originY, double *width, double *height);

/// 메인 창 콘텐츠 영역의 스크린 좌표와 크기를 `NSUserDefaults`에 저장한다.
///
/// - Parameters:
///   - originX: 콘텐츠 영역 왼쪽 X 좌표.
///   - originY: 콘텐츠 영역 아래쪽 Y 좌표.
///   - width: 콘텐츠 영역 너비(pt).
///   - height: 콘텐츠 영역 높이(pt).
void macprefs_save_window_rect(double originX, double originY, double width, double height);

#ifdef __cplusplus
}
#endif
