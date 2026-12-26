/**
 * @file	macsc55.h
 * @brief	Nuked SC-55 소프트웨어 신디사이저 호스트, ROM 검증/영속화 및 볼륨 패널 인터페이스
 */

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// SC-55 호스트 신디사이저(볼륨 초기값 및 오디오 엔진 준비)를 초기화한다.
void macsc55_initialize(void);

/// SC-55 호스트 신디사이저와 볼륨 패널을 안전하게 정지하고 해제한다.
void macsc55_deinitialize(void);

/// `NSUserDefaults`에 저장된 SC-55 ROM 폴더 북마크가 존재하는지 확인한다.
///
/// - Returns: 저장된 북마크가 있으면 `TRUE`, 없으면 `FALSE`.
BOOL macsc55_has_saved_rom_folder(void);

/// SC-55 신디사이저가 MIDI 메시지를 받을 준비가 되었는지 반환한다.
///
/// - Returns: 준비되었거나 연주 중이면 `TRUE`, 아니면 `FALSE`.
BOOL macsc55_is_running(void);

/// SC-55 오디오 엔진과 렌더링 워커를 안전하게 정지한다.
void macsc55_stop(void);

/// 실행 중인 SC-55 펌웨어를 리셋하고 웜업을 다시 수행한다.
void macsc55_reset(void);

/// 모달 대화상자 진입/종료에 맞춰 SC-55 오디오 재생을 일시정지하거나 재개한다.
///
/// - Parameters:
///   - paused: 일시정지할 경우 `TRUE`, 재개할 경우 `FALSE`.
void macsc55_set_paused(BOOL paused);

/// 완성된 MIDI 메시지 바이트열(채널 메시지 또는 SysEx)을 SC-55 입력 큐에 전송한다.
///
/// 준비만 된 상태에서 연주할 메시지를 받으면 오디오 출력을 켠다. 에뮬레이션 스레드에서만 호출한다.
///
/// - Parameters:
///   - bytes: 전송할 MIDI 바이트 배열.
///   - count: `bytes`의 바이트 길이.
///
/// # 예제
/// ```c
/// const UINT8 noteOn[3] = { 0x90, 60, 100 };
/// macsc55_send_bytes(noteOn, sizeof(noteOn));
/// ```
void macsc55_send_bytes(const UINT8 *bytes, size_t count);

/// 현재 저장된 SC-55 출력 볼륨(`0.0`~`1.0`)을 반환한다.
///
/// - Returns: `0.0`~`1.0` 범위로 정규화된 출력 볼륨.
double macsc55_get_volume(void);

/// SC-55 출력 볼륨을 설정하고 `NSUserDefaults`에 저장한다.
///
/// - Parameters:
///   - volume: `0.0`(음소거)~`1.0`(원본 음량) 범위의 출력 볼륨.
void macsc55_set_volume(double volume);

/// SC-55 출력 볼륨을 조절하는 모달리스 플로팅 패널을 화면에 표시한다.
void macsc55_show_volume_panel(void);

/// SC-55 볼륨 패널이 열려 있으면 닫는다.
void macsc55_close_volume_panel(void);

#ifdef __cplusplus
}
#endif

#if defined(__OBJC__)
#import <Foundation/Foundation.h>

/// 런타임 SC-55 오류 발생 시 메인 큐에서 호출되는 실패 핸들러를 등록한다.
///
/// - Parameters:
///   - handler: 현지화된 오류 메시지를 전달받는 블록 (`NULL`/`nil` 허용).
void macsc55_set_failure_handler(void (^handler)(NSString *message));

/// 저장된 SC-55 ROM 폴더 북마크를 복원해 ROM 검증 및 신디사이저 시작을 비동기로 수행한다.
///
/// - Parameters:
///   - completion: 메인 큐에서 호출되는 완료 콜백. 성공 시 `nil`, 실패 시 오류 `NSError`.
void macsc55_restore_and_start(void (^completion)(NSError *error));

/// 지정한 ROM 폴더를 검증하고 북마크를 저장한 뒤 SC-55 신디사이저를 비동기로 시작한다.
///
/// - Parameters:
///   - folderURL: `sc55_rom1.bin`~`sc55_waverom3.bin`이 위치한 폴더 URL.
///   - completion: 메인 큐에서 호출되는 완료 콜백. 성공 시 `nil`, 실패 시 오류 `NSError`.
void macsc55_configure_folder(NSURL *folderURL, void (^completion)(NSError *error));

/// 사용자에게 SC-55 ROM 폴더 선택 패널(`NSOpenPanel`)을 표시한다.
///
/// - Returns: 사용자가 선택한 폴더 URL. 취소한 경우 `nil`.
NSURL *macsc55_run_rom_folder_panel(void);

/// SC-55 관련 오류 알림(`NSAlert`)을 모달로 표시한다.
///
/// - Parameters:
///   - message: 사용자에게 표시할 상세 오류 메시지.
void macsc55_show_error_alert(NSString *message);
#endif
