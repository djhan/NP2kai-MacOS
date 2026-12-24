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
| `Raw Input Mode` (`MOUSERAW`) | `0` (OFF) | AppKit `NSEvent` + 창 배율 정규화로 트랙패드·매직마우스·일반 마우스 모두 호스트 커서와 동일한 체감 속도로 동작 |
| `Mouse Speed` (`MOUSESPD`) | `100` (`x1.0`) | 창 배율 정규화와 결합해 창 크기(`x1`/`x2`/전체화면)와 무관하게 1:1 이동 |
| `Limit Max Mouse Speed` (`slowmous`) | `0` (OFF) | 8-bit 초과분 이월로 고속 이동 왜곡을 해결했으므로 기본 해제 (폭주하는 구형 게임용으로 토글 제공) |

### 2. 창 배율 정규화 (`sdl/macos/np2kai/macscrn.h`, `sdl/macos/np2kai/macscrn.m`)

- `macscrn_mouse_scale(double *scaleX, double *scaleY)` 추가: 현재 뷰포트(`calcViewRect`) 대비 PC-98 논리 해상도(`scrnmng.width`, `scrnmng.height`) 비율을 반환.
- `windowDidChangeOcclusionState:`에서 `mactask_recentercursor()`를 호출하지 않도록 분리해 가시성 알림 시 불필요한 커서 워프/25ms 드롭을 방지.

### 3. macOS 입력 경로 및 `GCMouse` Raw Input (`sdl/macos/np2kai/mactask.h`, `sdl/macos/np2kai/mactask.m`)

- **AppKit 경로**: `event.deltaX/Y * macscrn_mouse_scale * mouseSpeedScale` 후 `s_motionRemainderX/Y`에 소수 누적해 정수부 전달.
- **Raw Input 경로 (`GameController.framework` `GCMouse`)**:
  - `IOHIDManager`와 달리 macOS 입력 모니터링(Input Monitoring) 권한 요청 없이 OS 포인터 가속을 우회.
  - `GCMouseDidConnectNotification` / `GCMouseDidDisconnectNotification` 구독 및 `taskmng_exit()` 시 옵저버·핸들러 해제.
  - `GCMouseInput.mouseMovedHandler`의 `deltaY`를 PC-98 좌표계에 맞게 `-deltaY`로 반전해 `os_unfair_lock` 보호 버퍼에 누적 후 `taskmng_rol()`에서 drain.
  - `Raw Input Mode` ON 시 최근 150ms 이내 `GCMouse` 이벤트가 있으면 `NSEvent` 이동을 무시해 이중 카운트를 방지하며, `GCMouse`가 지원하지 않는 장치(일부 트랙패드 등) 입력 시 자동으로 `NSEvent` 경로로 폴백.
- **워프 가드**: `CGAssociateMouseAndMouseCursorPosition(false)` 선행 호출 후 `CGWarpMouseCursorPosition()`을 수행하고, `CGGetLastMouseDelta()` 폐기 및 25ms 스파이크 가드 적용.
- `mactask_refreshmousemode()`로 메뉴에서 모드/속도 변경 시 누적 잔여치와 원자적 Raw 캡처 플래그 즉시 동기화.
- `mouseSpeedScale()`은 지원 프리셋(`33, 50, 75, 100, 150, 200, 300`)에 포함된 값만 사용하고, 비표준 값은 `1.0`으로 폴백해 메뉴 체크 표시와 일치.

### 4. 빠른 클릭 래치 (`sdl/mousemng.c`)

- `s_buttonSampled`, `s_pendingRelease` 도입: 코어(`mousemng_getstat(..., clear=1)`)가 아직 샘플링하지 않은 눌림 상태에서 `Up`이 오면 해제를 1프레임 보류해 짧은 클릭(트랙패드 탭-투-클릭 등) 유실을 방지.

### 5. PC-98 버스 마우스 코어 보정 (`io/mouseif.c`)

- `_MOUSEIF` 구조체(`io/mouseif.h`) 레이아웃을 변경하지 않아 기존 `statsave` 세이브 파일과 호환 유지.
- `clampMouseAxis(SINT32 value, SINT16 minValue, SINT16 maxValue)` 헬퍼로 32비트 연산 후 클램핑해 16비트 오버플로우 래핑 방지.
- `calc_mousexy()`: 프레임 시작 클럭(`mouseif.lastc`) 고정 기준의 누적 목표치에서 기전달량을 빼는 방식으로 변경해 저속 이동 정수 절삭 누락 제거 (`mouseif.rapid`는 별도 정적 타임스탬프 `mouseif_rapidlastc`로 토글).
- `setportc()`: `latch_x/y`를 `slowmous` 여부에 따라 `[-16, 15]` 또는 `[-128, 127]`로 클램핑하고, 초과분은 버리지 않고 `[-512, 512]` 상한 내 잔여치로 이월.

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
- 별도 코드 리뷰 서브에이전트를 통해 1차 리뷰 지적 사항 6건(`CGEventSource` no-op 제거 및 `CGAssociate` 순서, `clampMouseAxis` 32비트 승격, 타임스탬프 역전 비교, `MOUSESPD` 폴백 통일, `windowDidChangeOcclusionState:` 분리, 락 내부 캡처 플래그 재확인) 수정 후 재빌드 및 최종 재리뷰 통과.
