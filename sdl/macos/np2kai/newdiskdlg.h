/**
 * @file	newdiskdlg.h
 * @brief	macOS NSSavePanel 기반 신규 디스크 이미지(HDI/NHD/VHD/D88) 생성 대화상자 인터페이스
 */

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// 신규 디스크 이미지 생성 모달 대화상자를 표시하고 선택한 이미지를 생성한다.
void macdlg_newdisk(void);

#ifdef __cplusplus
}
#endif
