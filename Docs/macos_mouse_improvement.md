# macOS 마우스 입력 품질 개선 및 `Device / Mouse` 서브메뉴

## 개요

macOS 네이티브 빌드(`NP2_MACOS_NATIVE`)에서 에뮬레이터 창 내부 마우스 움직임이 어색하고 부자연스럽던 원인을 해결하고, 사용자가 바로 감도와 입력 모드를 조정할 수 있는 `Device / Mouse` 서브메뉴를 추가했습니다.

## 기존 문제 원인

1. **OS 포인터 가속과 게스트 가속의 이중 적용 및 창 배율 미반영**: `NSEvent.deltaX/deltaY`를 스케일링 없이 1:1로 전달해 `x2` 창이나 전체화면에서 지나치게 민감하고 가속이 이중으로 걸렸습니다.
2. **PC-98 버스 마우스 8-bit 래치 포화 손실**: `io/mouseif.c`의 `setportc()`가 `[-128, 127]` 클램핑 후 `mouseif.x/y`를 `0`으로 버려 고속 이동 시 이동량 유실과 대각선 궤적 왜곡이 발생했습니다.
3. **`calc_mousexy()` 저속 이동 정수 절삭**: 고배속 CPU나 고빈도 폴링 시 `dx = sx * diff / moveclock`이 `0`으로 잘려도 `mouseif.lastc`가 전진해, 소량 이동이 프레임 끝에 한꺼번에 몰렸습니다.
4. **워프 직후 델타 스파이크 및 가시성 알림 시 불필요한 재중심화**: `CGWarpMouseCursorPosition()` 호출 순서와 직후 스파이크 폐기가 정리되지 않았습니다.
5. **1프레임 내 빠른 클릭 유실**: 56.4Hz 프레임 샘플링 전에 `Down → Up`이 끝나면 버튼 눌림이 유실되었습니다.

## 주요 변경 내역

### 1. 설정 및 영구 저장 (`sdl/np2.h`, `sdl/np2.c`, `sdl/ini.c`)

- `NP2OSCFG`(`NP2_MACOS_NATIVE`)에 필드 추가:
  - `MOUSERAW` (`MouseRaw`, `INITYPE_BOOL`): Raw Input Mode 사용 여부
  - `MOUSESPD` (`MouseSpd`, `INITYPE_UINT16`): 마우스 속도 배율(%)
- `SLOWMOUS`(`np2cfg.slowmous`)를 macOS에서 읽기 전용(`INIRO_BOOL`) 대신 저장 가능(`INITYPE_BOOL`)으로 변경.

#### 기본값 (권장 세팅)

| 항목 | 기본값 | 이유 |
| --- | --- | --- |
| `Raw Input Mode` (`MOUSERAW`) | `0` (OFF) | AppKit `NSEvent` + 해상도 기준 등방 정규화로 트랙패드·매직마우스·일반 마우스 모두 호스트 커서와 동일한 체감 속도로 동작 |
| `Mouse Speed` (`MOUSESPD`) | `100` (`x1.0`) | PC-98 기준 해상도(`640×400`) 고정 계수(`0.5`)와 결합해 창 크기(`x1`/`x2`/6K 대형 창·전체화면)와 무관하게 일정한 속도로 이동 |
| `Limit Max Mouse Speed` (`slowmous`) | `0` (OFF) | 8-bit 초과분 이월로 고속 이동 왜곡을 해결했으므로 기본 해제 (폭주하는 구형 게임용으로 토글 제공) |

### 2. 해상도 기준 마우스 스케일 정규화 (`sdl/macos/np2kai/macscrn.h`, `sdl/macos/np2kai/macscrn.m`)

- `macscrn_mouse_scale(double *scaleX, double *scaleY)` 추가: 창 포인트 너비로 나누면 6K 대형 창/전체화면(`3072×1728 pt`)에서 약 `0.23~0.25`까지 과감속되므로, PC-98 기준 해상도(`640×400`) 대비 고정 기준 계수 `0.5`를 논리 너비에 등방 비례(`clamp(0.5 * logicalWidth / 640.0, 0.25, 2.0)`)해 반환. WAB 고해상도(`800×600`, `1024×768` 등)에서도 대각선 각도 왜곡 없이 자동 비례 보정.
- `windowDidChangeOcclusionState:`에서 `mactask_recentercursor()`를 호출하지 않도록 분리해 가시성 알림 시 불필요한 커서 워프/25ms 드롭을 방지.
- `refreshAfterGeometryChange`에서 전체화면 전환 애니메이션 중(`s_isTransitioningFullScreen`)에는 `mactask_recentercursor()` 반복 호출을 생략하고 전환 완료 시점에 1회만 고정.

### 3. macOS 입력 경로 및 `GCMouse` Raw Input (`sdl/macos/np2kai/mactask.h`, `sdl/macos/np2kai/mactask.m`)

- **AppKit 경로**: `event.deltaX/Y * macscrn_mouse_scale * mouseSpeedScale` 후 `s_motionRemainderX/Y`에 소수 누적해 정수부 전달.
- **Raw Input 경로 (`GameController.framework` `GCMouse`)**:
  - `IOHIDManager`와 달리 macOS 입력 모니터링(Input Monitoring) 권한 요청 없이 OS 포인터 가속을 우회.
  - 전용 `QOS_CLASS_USER_INTERACTIVE` serial dispatch queue(`com.np2kai.rawmouse`)를 `mouse.handlerQueue`에 지정해 RunLoop 디큐 순서와 분리하고, `taskmng_exit()`에서 `mactask_setmousecapture(FALSE)` 선행 호출 및 `mouseMovedHandler = nil` + `dispatch_sync` 배리어로 안전 종료.
  - `GCMouseDidConnectNotification` / `GCMouseDidDisconnectNotification` 구독 및 해제.
  - `GCMouseInput.mouseMovedHandler`의 `deltaY`를 PC-98 좌표계에 맞게 `-deltaY`로 반전해 `os_unfair_lock` 보호 버퍼에 누적 후 `taskmng_rol()`에서 drain.
  - `Raw Input Mode` ON 시 `handleMouseMoved()`는 즉시 전달하지 않고 틱 내 폴백 버퍼(`s_appKitFallbackDeltaX/Y`)에만 누적하고, `drainRawMouseDelta()`에서 **이번 틱 Raw 델타가 도착했거나 최근 150ms 이내 Raw 이벤트가 있었으면 AppKit 버퍼를 폐기**해 이중 카운트를 방지. `GCMouse` 비활성 장치(일부 트랙패드 등) 입력 시에만 스케일 적용 후 폴백 전달.
- **워프 및 상태 전환 순서**:
  - 해제/모드 전환 시 `atomic_store(&s_rawCaptureActive, NO)` → 락 내부 버퍼·타임스탬프 초기화 순서로 교정.
  - 캡처 진입/재중심화는 `CGAssociateMouseAndMouseCursorPosition(false)` 선행 호출 → `CGWarpMouseCursorPosition()` → `CGGetLastMouseDelta()` 폐기 및 25ms 스파이크 가드 → `syncRawCaptureFlag()` 활성화 순서로 처리.
- `mactask_refreshmousemode()`로 메뉴에서 모드/속도 변경 시 누적 잔여치와 원자적 Raw 캡처 플래그 즉시 동기화.
- `mactask_normalize_mousespeed()` 공용 함수로 지원 프리셋(`33, 50, 75, 100, 150, 200, 300`, 비표준 값은 `100` 폴백) 정규화를 `macmenu.m`과 일원화.

### 4. 빠른 클릭 래치 및 포화 보호 (`sdl/mousemng.c`)

- `s_buttonSampled`, `s_pendingRelease` 도입: 코어(`mousemng_getstat(..., clear=1)`)가 아직 샘플링하지 않은 눌림 상태에서 `Up`이 오면 해제를 1프레임 보류해 짧은 클릭(트랙패드 탭-투-클릭 등) 유실을 방지.
- `mousemng_motion()`에서 `SINT16` 포화 클램핑(`[-32768, 32767]`)을 적용해 극단적 누적 시 래핑 방지.

### 5. PC-98 버스 마우스 코어 보정 (`io/mouseif.c`)

- `_MOUSEIF` 구조체(`io/mouseif.h`) 레이아웃을 변경하지 않아 기존 `statsave` 세이브 파일과 호환 유지.
- `clampMouseAxis(SINT32 value, SINT16 minValue, SINT16 maxValue)` 헬퍼로 32비트 연산 후 클램핑해 16비트 오버플로우 래핑 방지.
- `calc_mousexy()`: 프레임 시작 클럭(`mouseif.lastc`) 고정 기준의 `SINT64` 중간 곱셈 누적 목표치에서 기전달량을 빼는 방식으로 저속 이동 정수 절삭 누락과 오버플로우를 제거하고, `mouseif.x/y`도 `[-512, 512]`로 클램핑 (`mouseif.rapid`는 별도 정적 타임스탬프 `mouseif_rapidlastc`로 토글하며 `mouseif_bind()`에서 방어 동기화).
- `mouseif_sync()`: `mouseif_absflag > 0` 진입 시 잔여 이월량 `mouseif.x/y`를 `0`으로 초기화해 절대좌표 드리프트 방지.
- `setportc()`:
  - `np2cfg.slowmous != 0`: `latch_x/y`를 `[-16, 15]`로 클램핑하고 초과분은 이월하지 않고 폐기(기존 최대 속도 제한 동작 보존, 미끄러짐 회귀 해소).
  - `np2cfg.slowmous == 0`: `latch_x/y`를 `[-128, 127]`로 클램핑하고, `mouseif_absflag > 0`이면 잔여치를 비우며 일반 상대 모드에서는 초과분을 `[-512, 512]` 상한 내 잔여치로 이월.

### 6. `Device / Mouse` 서브메뉴 (`sdl/macos/np2kai/macmenu.m`)

```text
Device
└─ Mouse
   ├─ Mouse Capture             ⌥⌘M
   ├─ ──────────────────────────────
   ├─ Raw Input Mode
   ├─ Limit Max Mouse Speed
   ├─ ──────────────────────────────
   ├─ x3.0
   ├─ x2.0
   ├─ x1.5
   ├─ x1.0
   ├─ x0.75
   ├─ x0.5
   └─ x0.33
```

- 우클릭 컨텍스트 메뉴의 `Mouse Capture` 항목은 기존대로 유지.

## 검증 결과

- `xcodebuild -project np2kai.xcodeproj -scheme np2kai -configuration Debug build` 통과 (`** BUILD SUCCEEDED **`, 컴파일 경고 0건; `appintentsmetadataprocessor` 미사용 안내만 출력).
- 별도 코드 리뷰 서브에이전트를 통해 1차 리뷰 지적 사항 6건(`CGEventSource` no-op 제거 및 `CGAssociate` 순서, `clampMouseAxis` 32비트 승격, 타임스탬프 역전 비교, `MOUSESPD` 폴백 통일, `windowDidChangeOcclusionState:` 분리, 락 내부 캡처 플래그 재확인) 수정 및 재빌드 통과.
- 커밋 `a09fa487` 후속 심층 코드 리뷰 지적 사항(전용 `s_rawMouseQueue` + 틱 끝 AppKit 폴백 판정, `slowmous` 초과분 폐기 분리, `syncRawCaptureFlag` 순서 교정, `mouseif_absflag` 잔여치 클리어, `SINT64` 중간 곱셈 및 `mouseif_rapidlastc` 방어 동기화, 전체화면 전환 중 워프 방지, 종료 시 캡처 해제, `mactask_normalize_mousespeed` 일원화, `mousemng_motion` `SINT16` 포화 보호) 수정 및 재빌드·최종 재리뷰 통과.
- 6K(3072×1728) 대형 디스플레이 과감속 해결을 위해 `macscrn_mouse_scale()`을 PC-98 기준 해상도(`640×400`) 고정 계수(`0.5`) 등방 정규화로 전환(`mactask.m` 폴백 초기값 `0.5` 통일 포함), 재빌드 및 서브에이전트 리뷰 통과.
