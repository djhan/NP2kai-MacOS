/**
 * @file	macmidi.h
 * @brief	macOS CoreMIDI, Apple 내장 DLS 신디사이저 및 Nuked SC-55 기반 MIDI 출력 백엔드 인터페이스
 */

#pragma once

#include "commng.h"

#ifdef __cplusplus
extern "C" {
#endif

/// macOS MIDI 백엔드(컨트롤러 테이블 및 공용 CoreMIDI 클라이언트/출력 포트)를 초기화한다.
void macmidi_initialize(void);

/// 공용 Apple DLS 신디사이저, CoreMIDI 출력 포트 및 클라이언트를 안전하게 해제한다.
void macmidi_deinitialize(void);

/// 현재 설정(`np2oscfg.MIDIMODE`, `np2oscfg.MIDIOUT`)에 맞는 `COMMNG` MIDI 출력 핸들을 생성한다.
///
/// - Returns: 활성 MIDI 출력 `COMMNG` 핸들. `Off` 상태이거나 장치 연결 실패 시 `NULL`.
///
/// # 예제
/// ```c
/// COMMNG midiPort = macmidi_create();
/// ```
COMMNG macmidi_create(void);

/// 메뉴에서 선택한 MIDI 출력 모드 및 장치를 다음 안전 지점까지 대기시킨다.
///
/// - Parameters:
///   - midiMode: 선택된 출력 모드 (`NP2_MIDI_OFF`, `NP2_MIDI_APPLE_DLS`, `NP2_MIDI_COREMIDI`, `NP2_MIDI_SC55`).
///   - deviceName: `NP2_MIDI_COREMIDI` 일 때 연결할 출력 장치 표시 이름 (`NULL` 허용).
void macmidi_stage_selection(UINT8 midiMode, const char *deviceName);

/// 대기 중인 MIDI 출력 선택을 `np2oscfg` 에 반영하고 활성 `cm_mpu98` / `cm_smpu98[0]` 연결을 전환한다.
void macmidi_apply_pending(void);

/// CoreMIDI 토폴로지 변경으로 선택 장치가 분리되었거나 엔드포인트가 바뀌었는지 확인하고 전환을 예약한다.
///
/// - Returns: 전환이 예약되었으면 `TRUE`, 변동이 없으면 `FALSE`.
BOOL macmidi_consume_disconnect(void);

#ifdef __cplusplus
}
#endif

#if defined(__OBJC__)
#import <Foundation/Foundation.h>

/// 현재 macOS 에서 온라인 상태인 CoreMIDI 출력 장치 표시 이름 목록을 반환한다.
///
/// - Returns: CoreMIDI destination 엔드포인트 표시 이름 배열.
NSArray<NSString *> *macmidi_copy_destination_names(void);
#endif
