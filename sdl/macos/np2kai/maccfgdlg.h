/**
 * @file	maccfgdlg.h
 * @brief	macOS Cocoa 네이티브 Preferences(Configure) 대화상자 인터페이스
 */

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// macOS 네이티브 Preferences 대화상자(CPU, Architecture, Sound, Resume)를 모달로 표시하고 결과를 반영한다.
void macdlg_cfg(void);

#ifdef __cplusplus
}
#endif
