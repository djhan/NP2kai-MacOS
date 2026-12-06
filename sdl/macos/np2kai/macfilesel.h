/**
 * @file	macfilesel.h
 * @brief	macOS NSOpenPanel / NSSavePanel 기반 파일 선택(FDD/HDD/CD/Font/BMP/S98) 인터페이스
 */

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// macOS `NSOpenPanel`로 플로피 디스크 이미지를 선택하여 지정 드라이브에 마운트한다.
///
/// - Parameters:
///   - driveNumber: 대상 FDD 드라이브 번호 (`0` ~ `3`).
void macdlg_fdd(REG8 driveNumber);

/// macOS `NSOpenPanel`로 HDD 또는 IDE CD-ROM 이미지를 선택하여 지정 슬롯에 연결한다.
///
/// - Parameters:
///   - driveNumber: 대상 슬롯 식별자 (`0x00`~`0x03`: SASI/IDE, `0x20`~`0x23`: SCSI #0~#3).
void macdlg_hdd(REG8 driveNumber);

/// macOS `NSOpenPanel`로 외부 PC-98 폰트 파일(`bmp`/`rom`)을 선택해 적용한다.
void macdlg_font(void);

/// macOS `NSSavePanel`로 현재 화면을 BMP 파일로 저장한다.
void macdlg_bmpsave(void);

/// S98 사운드 로깅을 토글하거나 저장 경로를 선택해 로깅을 시작한다.
void macdlg_s98logging(void);

#ifdef __cplusplus
}
#endif
