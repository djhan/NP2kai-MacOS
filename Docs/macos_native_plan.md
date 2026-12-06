# NP2kai macOS 네이티브 전환 및 Xcode 프로젝트 추가 개발안

본 문서는 `~/repos/np2`의 Apple macOS 네이티브 전환 이력(1~4단계)을 분석하여, 포크 저장소 `NP2kai-MacOS`([djhan/NP2kai-MacOS](https://github.com/djhan/NP2kai-MacOS), 원본 `upstream`: [AZO234/NP2kai](https://github.com/AZO234/NP2kai))에 **Xcode 프로젝트(`np2kai`)를 신설하고 Metal · Cocoa · AudioToolbox · CoreMIDI · GameController/IOKit HID 기반 네이티브 기능을 이식하기 위한 설계 및 구현 계획서**입니다.

---

## 1. 프로젝트 개요 및 확정 사양

| 항목 | 확정 사양 |
|---|---|
| **대상 저장소** | `origin`: `https://github.com/djhan/NP2kai-MacOS.git` / `upstream`: `https://github.com/AZO234/NP2kai` |
| **Xcode 프로젝트 위치 / 명칭** | 저장소 루트 `np2kai.xcodeproj` (프로젝트 명 및 타겟/앱 번들: `np2kai` / `np2kai.app`) |
| **macOS 전용 소스 경로** | `sdl/macos/np2kai/` (`sdl/unix`, `sdl/windows` 구조와 일관성 유지) |
| **CPU / 기종 타겟** | **IA-32 (`CPUCORE_IA32`) 단일 타겟** (PC-9821 + PC-9801VM/VX 겸용, IDE/ATAPI CD-ROM, SCSI, WAB CL-GD5430, PCI, 대용량 메모리/HDD 지원) |
| **최소 macOS 배포 버전** | **`MACOSX_DEPLOYMENT_TARGET = 27.2`** (`LSMinimumSystemVersion = 27.2`, Xcode 27.2 / macOS SDK 27.2 기준) |
| **UI 및 메뉴 정책** | **모든 메뉴 항목과 다이얼로그 박스를 100% Cocoa 네이티브로 구현**<br>(`embed/menubase/` 및 `embed/menu/` 내장 UI는 macOS 네이티브 빌드에서 제외, 상단 앱 메뉴 바 + `F11`/비캡처 우클릭 Cocoa 컨텍스트 `NSMenu` 제공) |
| **외부 라이브러리 의존성** | **0%** (`libSDL2`/`libSDL3`/`libpng`/`libcdio`/`VERMOUTH_LIB`/`SUPPORT_NET` 제외, 순수 Apple 시스템 프레임워크만 링크) |
| **링크 프레임워크** | `Cocoa`, `Metal`, `QuartzCore`, `AudioToolbox`, `AVFoundation`, `CoreMIDI`, `GameController`, `IOKit`, `Carbon`, `UniformTypeIdentifiers` |
| **Bundle ID / 저장 경로** | `jp.ne.yui.np2kai` / `NSUserDefaults` (`~/Library/Preferences/jp.ne.yui.np2kai.plist`) / `~/Library/Application Support/np2kai` |

---

## 2. `~/repos/np2` 변경 이력(1~4단계) 분석 및 이식 매핑

`~/repos/np2` (`docs/history.md`, `docs/f11_menu.md`, `docs/metal_native_migration_plan.md` 및 커밋 `49195c0` ~ `446b463`)에 반영된 4단계 변경사항을 `np2kai`에 빠짐없이 이식합니다.

| 단계 | `np2` 핵심 변경 내용 | `np2kai` 반영 전략 |
|---|---|---|
| **1단계: Cocoa UI & 앱 메뉴** | 내장 모달 대화상자 Cocoa `NSPanel`/`NSOpenPanel`/`NSAlert` 대체, 상단 macOS 앱 메뉴 바 추가 | 내장 F11/대화상자 의존까지 모두 제거하여 **메뉴와 다이얼로그 100% Cocoa 네이티브화** |
| **2단계: Metal & Apple 네이티브 전환** | `NP2_MACOS_NATIVE=1` 기반 Metal 1-pass 렌더러, Cocoa 이벤트/키보드/마우스, AudioToolbox, `GameController` + `IOKit HID`, `mac_gettick()` | `np2kai`의 `compiler_base.h`, `soundmng.c`, `scrnmng`(`draw32bit` 16/32bpp·WAB·동적 해상도) 구조에 맞게 통합 (`np2_thread`·`np2_tickcount`는 미사용, §3.1) |
| **3단계: 사용성 · MIDI · 품질 고도화** | `NSUserDefaults` 설정 및 창 위치·크기 저장/복원, `Application Support` ROM·폰트 폴백, 창 자유 리사이즈, `NSGridView` + 가변 탭 높이, `CoreMIDI`/Apple DLS Synth + 연결 해제 자동 복귀, Xcode 경고 44건 전량 해소 | `np2kai`의 확장 `INITBL` 전체 타입과 `WAB option`/`Sound option`/`Calendar` 패널까지 일괄 적용, Xcode 경고 0건 목표 |
| **4단계: 코드 리뷰 반영** | ① 마우스 캡처 전환 시 버튼 기록 초기화, 캡처 중 창 이동·리사이즈 시 커서 재고정(`mactask_recentercursor()`), 트랙패드 소수 델타 누적<br>② `nextDrawable` 실패 시 텍스처 링 미진행 보정, `Size x2` 화면 가시 영역 클램핑<br>③ nib 없이 `Edit`/`Window` 메뉴 생성, `Reset` `⌘R` 단축키 제거<br>④ CoreMIDI SysEx를 UMP SysEx7(`MIDISendEventList`)로 전송해 순서 보장, Apple DLS 엔진 공유 및 `AVAudioEngineConfigurationChangeNotification` 자동 재시작, Running Status 취소 및 4KB 초과 SysEx 폐기, 동일 이름 엔드포인트 자동 재연결, 종료/로그아웃 시 All Notes Off<br>⑤ 게임패드 짧은 탭 뗌 지연 보정<br>⑥ 첫 실행 구형 `.cfg` 1회 마이그레이션 및 UTF-8 변환 실패 시 기존 값 보존, `font.tmp` Application Support 우선 생성 | 초기 이식 단계부터 4단계 수정 사항 전체를 기본 설계에 통합 반영 (단, `np2kai` 공유 코어 파일은 이미 UTF-8이므로 기존 인코딩/CRLF 유지) |

---

## 3. `np2` vs `np2kai` 구조 차이 및 해결 설계 (9대 핵심 과제)

`np2`와 `np2kai` 소스 구조를 대조하여 확인된 아키텍처 차이와 해결 방안을 9개 영역으로 정리합니다.

### 3.1 공통 기반 정비 & SDL 의존성 제거
- **`compiler_base.h` 정비** *(공유 코어 중 반드시 수정이 필요한 파일)*:
  - 기존 `NP2_WIN` / `USE_SDL` / `__LIBRETRO__` 전처리기 분기에 `#elif defined(NP2_MACOS_NATIVE)` 분기를 추가하여 SDL 헤더를 제외합니다.
  - `#if !defined(_WINDOWS) && !defined(OBJC_BOOL_DEFINED)` 가드를 추가해 Objective-C의 `BOOL`(`signed char`/`bool`)과 `compiler_base.h`의 `typedef bool BOOL;` 충돌을 방지합니다.
- **`np2_thread` / `np2_tickcount` / `sound/sndcsec.h` — 수정하지 않음** *(검토 반영)*:
  - 데스크톱 SDL 빌드(`CMakeLists.txt` `NP2kai_SDL{1,2,3}_base`)는 `SUPPORT_NP2_THREAD` / `SOUND_CRITICAL` / `SUPPORT_MULTITHREAD`를 정의하지 않으므로 `sndcsec`은 빈 매크로이고 `np2_thread`는 컴파일되지 않습니다. (`SUPPORT_NP2_THREAD`는 wx·opendingux, `SOUND_CRITICAL`은 wx, `SUPPORT_MULTITHREAD`는 wx·Windows 전용)
  - 네이티브 빌드도 이 정의들을 켜지 않으며, AudioQueue 콜백 스레드와 에뮬레이션 스레드 간 보호는 `soundmng.c` 내부 `pthread_mutex_t`(§3.3)로 충분합니다. WAB 멀티스레드(`ga_threadmode`)는 `NP2_WIN` 전용입니다.
  - `SUPPORT_NP2_TICKCOUNT`(CMake `USE_TICKCOUNT` 옵션)도 정의하지 않습니다. 대신 `sdl/macos/np2kai/compiler.h`에서 `GETTICK()`을 `clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000` 기반 `mac_gettick()`으로 정의합니다. (`sdl/unix/compiler.h`의 `SDL_GetTicks()` 대체)
- **`sdl/np2.c`**:
  - `SDL_Window *s_window`, `mousemng_hidecursor(s_window)`, `inputmng_init()`, `menubase_*` / `sysmenu_*` 호출 및 `<embed/menubase/menubase.h>` / `"sysmenu.h"` include를 `#if !defined(NP2_MACOS_NATIVE)`로 감싸고, `np2_exitsave()` 및 `~/Library/Application Support/np2kai/` 기반 세이브/임시 파일 원자적 저장(`*.tmp` 기록 후 교체)을 적용합니다.
  - `sdl/inputmng.c`는 `menubase` 키 탐색 전용(`KEY_MENU`/`KEY_ENTER` 등)이므로 **네이티브 타겟에서 제외**하며 수정하지 않습니다. *(검토 반영: 기존 안의 `kVK_*` 분기 추가는 불필요)*
- **`__MACOSX__` 미사용** *(검토 반영)*:
  - `np2`에서는 SDL2 헤더가 `__MACOSX__`를 정의했으나 `NP2kai` 트리에는 정의처가 없고 SDL도 링크하지 않습니다. 모든 신규 가드는 **`NP2_MACOS_NATIVE` 하나로 통일**합니다.
- **필수 전처리기 정의 및 외부 라이브러리 제외**:
  - `pccore.c`가 참조하는 `NP2KAI_GIT_TAG`, `NP2KAI_GIT_HASH`를 Xcode 빌드 설정(`GCC_PREPROCESSOR_DEFINITIONS`)에 정의합니다.
  - Xcode 정의 집합 = CMake `NP2kai_common_definitions` + `NP2kai_ia32_definitions` + `NP2kai_extra_definitions` + `NP2_MACOS_NATIVE=1` + `OSLINEBREAK_LF`, **단 다음을 제거**: `SUPPORT_PNG`(`libpng`), `VERMOUTH_LIB`(둘 다 `common_definitions`에 포함되어 있으므로 명시적 제거 필요), `SUPPORT_NVL_IMAGES`(`fdd/sxsihdd_nvl.c`가 `dlopen("libnvl.so")`), `SUPPORT_LIBCDIO`, `SUPPORT_NET`/`SUPPORT_LGY98`(`<net/if_tun.h>`), `SUPPORT_SDL_TTF`, `SUPPORT_SDL_AUDIO`, `USE_SDL`/`NP2_SDL`. 내장 CD 이미지 드라이버(`iso/cue/ccd/mds/nrg`)와 내장 `zlib`를 사용합니다.

### 3.2 Metal 1-pass 렌더러 (`macscrn.h` / `macscrn.m`)
- **1-Pass Metal 파이프라인**:
  - `CAMetalLayer` + 런타임 인라인 MSL(Metal Shading Language) 컴파일(별도 `.metallib` 불필요), `displaySyncEnabled = NO`(PC-98 56.4Hz 타이밍 및 `No Wait` 최대 속도 실행 보존).
  - 3-in-flight 텍스처 링 + `nextDrawable` 실패 시 링 인덱스 진행 방지 보정.
  - Fragment Shader에서 **Sharp Bilinear (`Smooth`)** 및 **코사인 적분 주사선 (`Scanlines`)**을 1-pass로 처리합니다. (`Smooth` + `Scanlines` 병용 시 가로축만 보간)
- **`np2kai` 32bpp / WAB / 동적 해상도 대응**:
  - **bpp 결정 규칙** *(검토 반영)*: `sdl/np2.c`의 `draw32bit = np2cfg.usegd5430`이 `scrnmng_create()` 시점에 화면 전체의 bpp를 결정합니다. WAB 전용 버퍼가 따로 32bpp인 것이 아니라, CL-GD5430 활성 시 **PC-98 VRAM 화면과 WAB 화면 모두 32bpp**로 그려집니다. (`scrnmng_getbpp()` 매크로가 `16`을 반환하는 것은 기존 SDL과 동일하게 유지 — 실제 정렬은 `SCRNSURF.xalign`이 결정)
  - **16bpp (RGB565, `draw32bit == 0`)**: 65,536-entry 룩업 테이블(`UINT32[65536]`)로 `MTLPixelFormatBGRA8Unorm` 텍스처 업로드 (Intel/Apple Silicon 공용).
  - **32bpp (`draw32bit != 0`)**: 기존 SDL 경로와 같은 XRGB8888(`0x00FF0000`/`0x0000FF00`/`0x000000FF` 마스크, 리틀엔디언 메모리 순서 B,G,R,X)이므로 **`BGRA8Unorm`에 무변환 업로드**합니다(알파는 셰이더에서 1.0 고정). `scrnmng_bltwab()`은 `wab/cirrus_vga.c`가 채운 `np2wabwnd.pBuffer`를 그대로 복사하며, `scrnmng_blthdc()`, `scrnmng_updatefsres()`, `scrnmng_getsize()`, `scrnmng_update()`를 모두 구현합니다.
  - **메뉴 렌더링 API 스텁**: `scrnmng_entermenu()` / `scrnmng_leavemenu()` / `scrnmng_menudraw()`는 `menubase` 전용이므로 네이티브에서는 선언하지 않거나 빈 구현으로 둡니다.
  - **동적 해상도 변경**: `scrnmng_setwidth()` / `scrnmng_setheight()` 호출 시 GPU in-flight 프레임 완료를 `dispatch_semaphore`로 동기화한 뒤 픽셀 버퍼·변환 버퍼·3-ring Metal 텍스처를 재할당하고 `contentAspectRatio`를 갱신합니다.
- **자유 리사이즈 & 창 복원**:
  - `NSWindowStyleMaskResizable` 기반 자유 리사이즈, 종횡비 유지, 레터박스 보정 논리 좌표 변환(`macscrn_window_to_logical()`), `Size x1` (`⌘1`), `Size x2` (`⌘2`, 화면 가시 영역 초과 방지 클램핑), `FullScreen` (`⌘F`), `scrnmng_getwinscale()` 구현.
  - 창 이동·리사이즈·종료 시 콘텐츠 영역 좌표와 크기를 `NSUserDefaults`에 자동 저장 및 복원합니다.

### 3.3 AudioToolbox 오디오 엔진 (`sdl/soundmng.c`)
- `np2kai`의 기존 `snddrv` 드라이버 구조(`soundmng.c`)와 `soundmng_sync()`/`vol_master` 흐름을 유지하면서 `SNDDRV_MACOS` (`macaudio_setup()`) 백엔드를 추가합니다.
- 포맷: `kAudioFormatLinearPCM`, 16-bit signed integer packed stereo, `np2kai` 지원 샘플레이트(`11025`~`192000Hz`).
- 3개 순환 `AudioQueueBufferRef`를 무음 프리필 후 재생 시작하고, 종료 시 `AudioQueueStop(s_queue, true)` 동기 정지 후 `AudioQueueDispose(s_queue, true)`를 수행합니다.
- `pthread_mutex_t`로 `sndbuf` 프리/필드 큐를 보호하고 `np2cfg.vol_master` 마스터 볼륨 스케일링을 적용합니다.

### 3.4 Cocoa 이벤트 루프 · 키보드 · 마우스 · 하이브리드 게임패드
- **`main.m` / `mactask.m`**:
  - `NSApplication` 부트스트랩 및 `NP2AppDelegate` (`applicationShouldTerminate:` 시 사운드 정지 → MIDI Panic → `np2_exitsave()` → `NSTerminateNow`).
  - `taskmng_rol()`에서 `macmenu_dequeue()` → `joymng_poll()` → `[NSApp nextEventMatchingMask:]` 순으로 처리.
  - `Cmd` 조합 `KeyDown`은 메뉴 단축키로만 소비하고, **`KeyUp`은 `Cmd` 여부와 관계없이 항상 PC-98로 전달**하여 키 눌림 고착을 방지합니다.
  - `FlagsChanged` 이벤트에서 이전 `modifierFlags`와 `keyCode` 비교로 좌/우 `Shift`, `Control`, `Option(GRPH)`, `CapsLock`을 정확히 변환합니다.
  - 마우스 캡처: `CGAssociateMouseAndMouseCursorPosition` + `NSCursor` 1:1 상태 가드, 트랙패드 소수 델타 누적, 캡처 중 창 이동·리사이즈 시 커서 재고정(`mactask_recentercursor()`), 리사이즈 테두리/타이틀 바 클릭 시 캡처 오동작 방지(`mactask_markcontentleftdown()`), 캡처 상태 전환 시 눌린 버튼 기록 초기화(`mactask_resetmousebuttons()`).
- **`mackbd.c`**:
  - `np2`의 Carbon `kVK_*` 물리 키 매핑(JIS 전용 키 및 텐키 Enter 포함)과 `F12` 할당(`Mouse` / `Copy` / `Stop` / `tenkey =` / `tenkey ,`)을 이식합니다.
  - `np2kai`의 `np2oscfg.xrollkey`(PageUp/PageDown 스왑), `KEY_KEY106`/`KEY_KEY101` 전환, `sdlkbd_reset()` 인터페이스를 함께 제공합니다.
- **`macjoy.h` / `macjoy.m` + `sdl/joymng.c`**:
  - `GameController.framework` (`GCController`) + `IOKit HID` (`IOHIDManager`) 하이브리드 백엔드를 적용합니다.
  - `+[GCController supportsHIDDevice:]`로 표준 패드 이중 입력 차단, Y축 반전, `kCFRunLoopCommonModes` 스케줄(모달 실행 중에도 입력 감지), 짧은 탭의 뗌을 다음 poll로 미루는 보정, 23버튼 + 양쪽 아날로그 스틱 매핑을 연동합니다.

### 3.5 100% Cocoa 네이티브 메뉴 및 단축키 (`macmenu.h` / `macmenu.m`)
- 내장 `embed/menubase/` 메뉴 대신 **상단 macOS 앱 메뉴 바(`NSMenu`)**와 **`F11` 키 또는 비캡처 우클릭 시 열리는 Cocoa 컨텍스트 팝업 `NSMenu`**로 모든 메뉴 기능을 제공합니다.
- `nib` 파일 없이 `Edit`(대화상자 텍스트 필드 편집용) 및 `Window` 메뉴를 코드로 직접 생성하며, `Reset`에는 실수 방지를 위해 단축키(`⌘R`)를 할당하지 않습니다.
- **`sdl/sysmenu.c` 처리** *(검토 반영 — 기존 안과 가장 큰 차이)*:
  - `np2`는 `menubase`/`sysmenu.c`를 빌드에 남긴 채 Cocoa 메뉴를 덧씌웠지만, 본 안은 `embed/` 전체를 제외하므로 `sysmenu.c`(`menudlg_create`, `filesel_*`, `dlgcfg_cmd` 등 `embed/menu` 호출 28곳)는 **컴파일할 수 없습니다.**
  - 따라서 `sysmenu.c`는 **네이티브 타겟에서 제외**하고 수정하지 않습니다. 명령 ID는 `sdl/sysmenu.res`의 `MID_*` 열거를 그대로 `#include`해 재사용하고, `sys_cmd()`의 비 UI 상태 변경 로직(설정 토글, `sysmng_update()`, `pccore_reset` 예약 등)은 `macmenu.m`의 디스패처가 동일 의미로 수행합니다. 다이얼로그를 여는 명령만 Cocoa 패널로 분기합니다.
  - macOS 전용 신규 명령(`MID_WINX1`, `MID_WINX2`, `MID_PADOPT`, `MID_MIDI_APPLY`, `MID_F12*` 등)은 `sysmenu.res`를 건드리지 않고 `macmenu.h`에 별도 열거(기존 최대값 이후)로 정의합니다.
  - 메뉴 체크 상태는 `NSMenuDelegate` `menuNeedsUpdate:`에서 `np2cfg`/`np2oscfg`를 읽어 갱신합니다(`sysmenu_update()` 대체).

| 최상위 메뉴 | 주요 항목 및 단축키 | `np2kai` 확장 반영 |
|---|---|---|
| **`Neko Project II kai`** | `About...`, `Preferences...` (`⌘,`), `Hide` (`⌘H`), `Hide Others` (`⌥⌘H`), `Show All`, `Quit` (`⌘Q`) | 앱 명칭 및 버전 정보 반영 |
| **`Edit`** | `Undo` (`⌘Z`), `Redo` (`⇧⌘Z`), `Cut` (`⌘X`), `Copy` (`⌘C`), `Paste` (`⌘V`), `Select All` (`⌘A`) | 다이얼로그/저장 패널 편집용 |
| **`Emulate`** | `Reset` *(단축키 없음)*, `NewDisk...` (`⌘N`), `Font...` | `Font...` ROM 파일 변경 지원 |
| **`Stat`** | `Save 0~9`, `Load 0~9` | `SUPPORT_STATSAVE=10` 연동 |
| **`Disk`** | `FDD1~FDD2` (3~4 드라이브 장착 시 `FDD3~FDD4` 동적 표시), `IDE1`/`IDE2`/`CD-ROM` (또는 `SASI1~2`), `SCSI #0~#3` | IDE HDD + ATAPI CD-ROM, FDD1~4 지원 |
| **`Screen`** | `Window`, `FullScreen` (`⌘F`), `Size x1` (`⌘1`), `Size x2` (`⌘2`), `Disp Vsync`, `Real Palettes`, `No Wait`, 프레임 스킵(`Auto`/`Full`/`1/2`/`1/3`/`1/4`), `Screen option...` | `Video filter` 서브메뉴, `WAB option...` 추가 |
| **`Device`** | `Keyboard` (모드 4종, 메커니컬 록 3종, `F12` 할당 5종, `Gamepad option...`), `Beep`, `SoundBoard`, `Memory`, `Mouse Capture` (`⌥⌘M`), `MIDI` (`Off` / `Apple DLS Synth` / 동적 CoreMIDI), `MIDI Panic`, `Sound option...` | `Key-repeat`, `JP106/US101`, `Swap PageUp/PageDown`, `Send Ctrl+Alt+Del`, 확장 SoundBoard 전체(`118 ROM`, `fmgen`, `SB16`, `Mate-X PCM` 등), 대용량 Memory(`640KB`~`1024.6MB`) |
| **`Other`** | `BMP Save...`, `S98 logging...`, `Fontrom hook`, `Calendar...`, `Joy Reverse`, `Joy Rapid`, `Mouse Rapid`, `ITF work`, `Fix MMTimer`, `WinNT4/2000 IDE Fix`, `Skip over 16MB memcheck`, `Fast memcheck` | `np2kai` 고유 실행 옵션 전체 Cocoa 메뉴화 |
| **`Window`** | `Minimize` (`⌘M`), `Zoom`, `Bring All to Front` | 표준 macOS 창 관리 메뉴 |

### 3.6 100% Cocoa 네이티브 다이얼로그 박스 (전 항목)
`np2`의 공용 `NSGridView` 레이아웃 헬퍼(`macmodal_create_form_grid`, 1pt 구분선 `macmodal_create_separator`, 탭별 가변 높이 `macmodal_resize_panel_for_tab`, `UTType` 확장자 필터 `macmodal_set_allowed_extensions`)를 기반으로 모든 대화상자를 Cocoa 네이티브(`NSPanel`/`NSOpenPanel`/`NSSavePanel`/`NSAlert`)로 구현합니다.

1. **`About` / `NSAlert` (`macmodal.h` / `macmodal.m`)**: `NP2KAI_GIT_TAG` / `NP2KAI_GIT_HASH` 기반 버전 패널 및 `menumbox` 대체 `NSAlert`.
2. **`Preferences...` (`maccfgdlg.h` / `maccfgdlg.m`)**: CPU Base / Multiple (`x1`~`x100`, `embed/menu/dlgcfg.c`와 동일 범위), Architecture (`PC-9801VM` / `PC-9801VX` / `PC-286`), Sound Rate (`11` / `22` / `44 KHz` + 네이티브 추가 `48 KHz`), Buffer (`20`~`1000ms`), `Resume`.
3. **`Screen option...` (`macscrdlg.h` / `macscrdlg.m`)**: `Video`, `Chip`, `Timing`, `Shaders` (`Scanlines`, `Ratio`, `Smooth`) 4탭 구성.
4. **`WAB option...` (`macwabdlg.h` / `macwabdlg.m`)**: `embed/menu/dlgwab.c` 대응 Cocoa 패널 (`General` 탭 + `CL-GD54xx` 탭: 활성화, 칩셋 타입 `NSPopUpButton`, Fake Hardware Cursor).
5. **`Sound option...` (`macsnddlg.h` / `macsnddlg.m`)**: Master / FM / SSG / ADPCM / PCM / Rhythm / Seek 볼륨 믹서 및 사운드 보드 기본 옵션 설정.
6. **`Gamepad option...` (`macpaddlg.h` / `macpaddlg.m`)**: `Buttons` / `Sticks` 2탭, 실시간 패드 버튼 감지 및 매핑.
7. **`Calendar...` (`maccaldlg.h` / `maccaldlg.m`)**: PC-98 가상 실시간 시계(시스템 시각 동기화 / 오프셋 설정).
8. **`NewDisk...` (`newdiskdlg.h` / `newdiskdlg.m`)**: `NSSavePanel` 기반 `HDI`, `NHD`(대용량 포함), `D88`, `VHD` 디스크 이미지 생성.
9. **파일 선택 (`macfilesel.h` / `macfilesel.m`)**: `NSOpenPanel` / `NSSavePanel` 기반 디스크·ROM·로깅 선택
   - FDD: `d88, 88d, d98, 98d, fdi, xdf, hdm, dup, 2hd, tfd, nfd, fdd, hd4, hd5, hd9, h01, hdb, ddb, dd6, dd9, dcp, dcu, flp, bin, fim, img, ima`
   - IDE/SASI HDD: `thd, nhd, hdi, vhd, sln`
   - IDE CD-ROM: `iso, cue, ccd, mds, nrg`
   - SCSI HDD: `hdd, hdn`
   - `Font...`: 폰트 ROM/BMP 선택 (`bmp`, `rom`), `S98 logging...`: `.s98` 저장 경로 선택, `BMP Save...`: 저장 지원.

### 3.7 CoreMIDI & Apple DLS Synth (`macmidi.h` / `macmidi.m`, `sdl/commng.c`)
- **3모드 실시간 전환**: `Off` (기본값) / `Apple DLS Synth` (`AVAudioEngine` + `kAudioUnitSubType_DLSSynth`) / `CoreMIDI` (온라인 엔드포인트 동적 열거).
- **4단계 리뷰 개선사항 기본 탑재**:
  - CoreMIDI SysEx를 UMP SysEx7(`MIDISendEventList`)로 전송하여 짧은 MIDI 메시지와의 전송 순서를 보장.
  - Apple DLS Synth 공유 엔진을 유지하고 `AVAudioEngineConfigurationChangeNotification` 수신 시 자동 재시작.
  - SysEx/System Common 수신 시 Running Status 취소, 4KB 초과 SysEx 안전 폐기, 동일 이름 엔드포인트 재연결, 연결 해제/오프라인 시 자동 `Off` 복귀, 종료/로그아웃 시 All Notes Off 전송.
- **`np2kai` `COMMNG` 규약 연동**:
  - `sdl/commng.h`의 확장 콜백 4종(`writeretry`, `beginblocktranster`, `endblocktranster`, `lastwritesuccess`) 구현.
  - `commng_create(UINT device, BOOL onReset)`에서 `COMCREATE_MPU98II` (및 `COMCREATE_SMPU98_A` / `COMCREATE_SMPU98_B` 포트 연결 경로)에 `macmidi_create()`를 연결하고, `macmidi_apply_pending()`으로 실행 중 포트를 안전하게 교체합니다.

### 3.8 `NSUserDefaults` 설정 영속화 & `Application Support/np2kai` 폴백
- **`macprefs.h` / `macprefs.m` + `sdl/ini.c`**:
  - `np2kai`의 `INITBL` 전체 항목(`INITYPE_BITMAP`, `INITYPE_ARGH8`, `INITYPE_ARGU32`, `INITYPE_ARGS16`, `INITYPE_SINT64`/`UINT64`/`HEX64`, `INITYPE_KB`, `INITYPE_SNDDRV`, `INITYPE_INTERP`, `INIFLAG_RO`/`MAX`/`AND` 포함)과 창 위치·크기·`Shaders`/`WINSCALE`/`MIDIMODE`/`MIDIOUT`/`F12KEY`/패드 설정을 `NSUserDefaults` (`~/Library/Preferences/jp.ne.yui.np2kai.plist`)에 저장·복원합니다.
  - 첫 실행 시 기존 `np21kai.cfg` / `np2kai.cfg`가 있으면 읽어 `NSUserDefaults`로 1회 마이그레이션한 뒤 완료 플래그를 기록하고, 문자열의 UTF-8 변환 실패 시 기존 값을 보존합니다.
- **`~/Library/Application Support/np2kai` ROM · 폰트 탐색 폴백**:
  - 탐색 우선순위: **실행/작업 디렉터리 우선 → 미존재 시 `~/Library/Application Support/np2kai` 폴백**.
  - 수정 대상 (`NP2_MACOS_NATIVE` 가드 한정): `pccore.c` (`getbiospath`), `font/font.c` (`font_load`, `font.tmp`는 `Application Support/np2kai`에 우선 생성), `cbus/sasiio.c` (`sasi.rom`), `cbus/scsiio.c` (`scsi.rom`). (`cbus/ideio.c`는 이미 `getbiospath()`를 경유함)

### 3.9 폰트 생성기 (`sdl/fontmng.c`) *(검토 반영 — 기존 안 누락)*
- 폰트 ROM이 없을 때 `font/fontmake.c`가 `fontmng_get()`으로 `font.tmp`를 생성하므로, `embed/` 메뉴를 제외해도 `fontmng.c`는 링크되어야 합니다.
- `sdl/fontmng.c`는 `USE_SDL`과 `SUPPORT_SDL_TTF`가 모두 미정의이면 내장 `ank12.res` 비트맵 경로만 컴파일되므로 **수정 없이 그대로 포함**합니다. (`np2` 네이티브 빌드와 동일 동작)
- 제약: 이 경로는 ANK(반각)만 생성하므로 **한자 표시는 실제 폰트 ROM(`FONT.ROM` 등) 또는 `Font...` 지정이 필수**입니다. CoreText 기반 한자 생성은 본 범위에서 제외합니다.

---

## 4. 파일 구조 및 수정 대상 파일 목록

### 4.1 신규 생성 파일
| 구분 | 경로 | 역할 |
|---|---|---|
| **Xcode 프로젝트** | `np2kai.xcodeproj/project.pbxproj` | 저장소 루트 프로젝트 (`np2kai` 타겟, IA-32, SDK 27.2) |
| **기반 헤더/번들** | `sdl/macos/np2kai/compiler.h`, `compiler.pch`, `np2kai-Info.plist`, `np2.icns` | `NP2_MACOS_NATIVE=1` 공통 정의, 번들 메타데이터, 아이콘 |
| **화면 & Metal** | `sdl/macos/np2kai/macscrn.h`, `macscrn.m` | `CAMetalLayer` Metal 1-pass 렌더러, 16/32bpp, WAB, 자유 리사이즈 |
| **앱 & 입력** | `sdl/macos/np2kai/main.m`, `mactask.h`, `mactask.m`, `mackbd.c` | `NSApplication` 루프, 마우스 캡처, Carbon 물리 키 매핑 |
| **게임패드** | `sdl/macos/np2kai/macjoy.h`, `macjoy.m` | `GameController` + `IOKit HID` 하이브리드 입력 |
| **메뉴 바** | `sdl/macos/np2kai/macmenu.h`, `macmenu.m` | 상단 앱 메뉴 바 + F11/우클릭 Cocoa 팝업 메뉴, 지연 명령 큐 |
| **MIDI 백엔드** | `sdl/macos/np2kai/macmidi.h`, `macmidi.m` | `Apple DLS Synth` + `CoreMIDI` 출력 및 토폴로지 감시 |
| **설정 & 경로** | `sdl/macos/np2kai/macprefs.h`, `macprefs.m` | `NSUserDefaults` 설정/창 복원, `Application Support/np2kai` |
| **Cocoa 대화상자** | `sdl/macos/np2kai/macmodal.h/.m`, `maccfgdlg.h/.m`, `macscrdlg.h/.m`, `macwabdlg.h/.m`, `macsnddlg.h/.m`, `macpaddlg.h/.m`, `maccaldlg.h/.m`, `macfilesel.h/.m`, `newdiskdlg.h/.m` | 공용 `NSGridView`/탭/알림창 헬퍼 및 전 항목 Cocoa 대화상자 |

### 4.2 기존 파일 최소 수정 대상 (`NP2_MACOS_NATIVE` 가드 적용)
| 파일 | 수정 내용 | 타 플랫폼 영향 |
|---|---|---|
| `compiler_base.h` | `NP2_MACOS_NATIVE` 분기, `OBJC_BOOL_DEFINED` 가드 | 없음 |
| `sdl/np2.c`, `sdl/np2.h` | `SDL_Window`/`inputmng_init`/`menubase`/`sysmenu` 분기, `NP2OSCFG` macOS 항목, `np2_exitsave()`, 원자적 스테이트 저장 | 없음 |
| `sdl/scrnmng.h` | `scrnmng_getnativewindow()`, `scrnmng_getwinscale()`, `scrnmng_setwinscale()` 선언, 메뉴 렌더링 API 분기 | 없음 |
| `sdl/soundmng.h`, `sdl/soundmng.c` | `SNDDRV_MACOS` 및 `AudioQueue` + `pthread_mutex_t` 백엔드 (`snddrv_drv2num`/`num2drv`에 `"macos"` 추가) | 없음 |
| `sdl/mousemng.c`, `sdl/mousemng.h` | `mactask_setmousecapture()` 호출 분기 및 `mousemng_iscaptured()` | 없음 |
| `sdl/joymng.c`, `sdl/joymng.h` | `macjoy.m` 연동, 23버튼·양쪽 스틱 매핑 (`NP2_MACOS_NATIVE` 분기) | 없음 |
| `sdl/commng.c` | `NP2_MACOS_NATIVE` 시 `macmidi_create()` 연동 | 없음 |
| `sdl/ini.c` | `NSUserDefaults` 로드/저장 및 `.cfg` 1회 마이그레이션, macOS 전용 설정 항목 | 없음 |
| `pccore.c`, `font/font.c`, `cbus/sasiio.c`, `cbus/scsiio.c` | `NP2_MACOS_NATIVE` 한정 `Application Support/np2kai` ROM·폰트 폴백 (`font.tmp` 우선 생성) | 없음 |

> **수정하지 않는 파일** *(검토 반영)*: `np2_thread.h/.c`, `np2_tickcount.c`, `sound/sndcsec.h`(§3.1), `sdl/inputmng.c`(§3.1), `sdl/sysmenu.c/.res/.str`(§3.5, `.res`는 include로 재사용만), `sdl/fontmng.c`(§3.9).
> **줄바꿈**: 공유 파일은 CRLF / LF / 혼재(`compiler_base.h`)가 섞여 있으므로 **파일별 기존 줄바꿈과 인코딩을 그대로 유지**하고, 편집 후 `git diff --stat`·`file`로 줄 전체 변경이 없는지 확인합니다.

### 4.3 네이티브 타겟 소스 포함/제외 *(검토 반영 — 기존 안 누락)*
| 구분 | 대상 |
|---|---|
| **포함 (코어)** | CMake `NP2kai_common_sources` + `NP2kai_ia32_sources` (루트 코어, `bios`, `cbus`, `codecnv`, `common`, `diskimage`, `fdd`, `font`, `generic`, `i386c`, `io`, `lio`, `mem`, `sound`, `trap`, `vram`, `wab`). `sxsihdd_nvl.c`·`sound/vermouth`는 정의 제거로 자동 무효화됨 |
| **포함 (`sdl/`)** | `np2.c`, `ini.c`, `dosio.c`, `commng.c`, `cmmidi.c`, `cmserial.c`, `fontmng.c`, `joymng.c`, `mousemng.c`, `soundmng.c`, `sysmng.c`, `timemng.c`, `trace.c` |
| **대체 (`sdl/macos/np2kai/`)** | `sdl/scrnmng.c` → `macscrn.m`, `sdl/taskmng.c` → `mactask.m`, `sdl/kbtrans.c` → `mackbd.c`(`sdlkbd_reset()` 등 공개 함수 시그니처 유지) |
| **제외** | `embed/**`, `sdl/sysmenu.c`, `sdl/inputmng.c`, `sdl/unix/**`, `sdl/windows/**`, `sdl/libretro/**`, `sdl/em/**`, `sdl/opendingux/**`, `i286c`, `i286x`, `i386hax`, `network`, `wx`, `x`, `windows`, `vst3sdk` |

> 정확한 파일 목록은 Phase 1에서 `CMakeLists.txt`의 `NP2kai_common_sources` + `NP2kai_ia32_sources` + `NP2kai_SDL_sources`에서 위 제외·대체 항목을 뺀 결과로 확정합니다. (`NP2kai_Thread_sources`, `NP2kai_TickCount_sources`, `NP2kai_Network_sources`, `NP2kai_HAXM_sources`는 포함하지 않음)

---

## 5. 리스크 및 대응 방안

| 등급 | 리스크 항목 | 대응 방안 |
|---|---|---|
| **Critical** | Objective-C `BOOL` vs `compiler_base.h` `typedef bool BOOL;` 충돌 | `OBJC_BOOL_DEFINED` 가드 적용 및 C/ObjC 공유 구조체 필드는 `UINT8` 등 고정 크기 정수 사용 |
| **Critical** | `embed/` 제외 시 `sdl/sysmenu.c`·`np2.c`·`scrnmng.c`·`taskmng.c`·`kbtrans.c`의 `menubase` 의존으로 링크 실패 | `sysmenu.c`/`inputmng.c` 타겟 제외, `np2.c`는 가드, 나머지는 `macscrn.m`/`mactask.m`/`mackbd.c`로 대체(§3.5, §4.3) |
| **High** | AudioQueue 콜백 스레드와 에뮬레이션 스레드 간 `sndbuf` 경합 | `SOUND_CRITICAL`을 켜지 않고 `soundmng.c` 내부 `pthread_mutex_t`로 보호 (기존 SDL 빌드의 오디오 락과 동일 역할) |
| **High** | 32bpp 모드 판정 오류 및 동적 해상도 변경 시 GPU 자원 충돌 | bpp는 `draw32bit`(=`usegd5430`)로 결정됨을 전제로 구현, `scrnmng_setwidth`/`setheight` 시 `dispatch_semaphore` 동기화 후 버퍼·텍스처 재할당 |
| **Medium** | 폰트 ROM 부재 시 한자 미표시 (`fontmng.c` 비-TTF 경로는 ANK만 생성) | 첫 실행 시 폰트 ROM 미존재 `NSAlert` 안내 및 `Font...` 지정 유도 |
| **High** | `commng_create(device, onReset)` 리셋 시 MIDI 연결 끊김 위험 | `cbus/mpu98ii.c` 및 `cbus/smpu98.c`의 `onReset=TRUE` 호출 흐름을 준수하고, 공유 Apple DLS 엔진으로 불필요한 재생성 방지 |
| **Medium** | `sysmenu.str` 내 `"10240.6MB"` 오타 (`1024.6MB` 의도) 등 UI 문자열 불일치 | Cocoa 네이티브 메뉴 구축 시 올바른 표기(`1024.6MB`)로 정리 |
| **Medium** | 기존 CMake / SDL / wxWidgets / Windows 빌드 회귀 | 모든 플랫폼 변경을 `#if defined(NP2_MACOS_NATIVE)`로 격리, 공유 파일의 기존 인코딩·줄바꿈(CRLF/LF 혼재) 보존 |

---

## 6. 단계별 구현 및 검증 계획

### Phase 1: 공통 기반 정비 및 Xcode 프로젝트 스캐폴드
1. `compiler_base.h`, `sdl/macos/np2kai/compiler.h`(`GETTICK()`/`mac_gettick()` 포함), `compiler.pch`, `np2kai-Info.plist` 구성.
2. 저장소 루트에 `np2kai.xcodeproj` 생성 (`IA-32` 코어, `MACOSX_DEPLOYMENT_TARGET = 27.2`, §3.1 정의 집합, §4.3 소스 목록, 시스템 프레임워크 링크, 경고 억제 옵션 분리).
3. 코어 모듈(`pccore`, `i386c`, `io`, `mem`, `vram`, `wab`, `cbus`, `fdd`, `sound`, `generic`) 컴파일 통과 확인.

### Phase 2: Metal 렌더링 · AudioToolbox · Cocoa 입력 코어
1. `macscrn.h/.m` 구현 (16/32bpp, WAB blit, 동적 해상도, Sharp Bilinear + Scanlines 1-pass, 자유 리사이즈 및 창 복원).
2. `sdl/soundmng.c`에 `SNDDRV_MACOS` (`AudioQueue` + `pthread_mutex_t`) 구현.
3. `main.m`, `mactask.h/.m`, `mackbd.c`, `mousemng.c`, `macjoy.h/.m`, `joymng.c` 구현 → 첫 링크 및 부팅 확인.

### Phase 3: 100% Cocoa 네이티브 메뉴 · 대화상자 · CoreMIDI · 설정 영속화
1. `macmenu.h/.m` 구현 (상단 메뉴 바 + `F11`/비캡처 우클릭 Cocoa 팝업 `NSMenu`, 단축키, `Edit`/`Window` 메뉴).
2. `macmodal.h/.m` 및 전체 Cocoa 대화상자(`maccfgdlg`, `macscrdlg`, `macwabdlg`, `macsnddlg`, `macpaddlg`, `maccaldlg`, `macfilesel`, `newdiskdlg`) 구현.
3. `macmidi.h/.m` + `sdl/commng.c` 연동 (CoreMIDI UMP SysEx7, Apple DLS Synth, 자동 재시작/해제 복귀).
4. `macprefs.h/.m` + `sdl/ini.c` + `Application Support/np2kai` ROM/폰트 폴백 구현.

### Phase 4: 빌드 테스트 및 품질 검증
- **클린 빌드**: `xcodebuild -project np2kai.xcodeproj -scheme np2kai -configuration Debug` 및 `Release` 클린 빌드 (경고 0건 목표).
- **외부 라이브러리 의존성 0개 검증**: `otool -L` 출력에 시스템 프레임워크(`/System/Library/...`, `/usr/lib/...`) 외 `/opt/homebrew`나 `libSDL*`가 없음을 확인.
- **코드 서명 검증**: `codesign --verify --deep --strict` 통과 확인.
- **잔여 SDL 심볼 검사**: 네이티브 빌드 대상 소스에서 `NP2_MACOS_NATIVE` 분기 밖의 `SDL_` / `<SDL` 참조 0건 확인.

### Phase 5: 코드 리뷰 및 사용자 실기 테스트
- 전체 변경분 코드 리뷰 후 이상 없으면 아래 실기 테스트 항목을 사용자와 함께 점검합니다.
  - PC-9801 / PC-9821 부팅, FDD/IDE/CD-ROM/SCSI 마운트, 세이브 스테이트(원자적 저장) 및 Resume
  - WAB(CL-GD5430) 32bpp 화면 출력 및 해상도 동적 변경, `Size x1`/`x2`, `FullScreen`, 자유 리사이즈, `Smooth` + `Scanlines`
  - `F11`/우클릭 Cocoa 팝업 메뉴, 상단 메뉴 바 단축키(`⌘,`, `⌘N`, `⌘F`, `⌘1`, `⌘2`, `⌥⌘M`), `Edit` 복사/붙여넣기
  - 전 다이얼로그(`Preferences`, `Screen`, `WAB`, `Sound`, `Gamepad`, `Calendar`, `NewDisk`, 파일 열기) 동작
  - AudioToolbox 사운드, CoreMIDI/Apple DLS Synth 출력 및 장치 탈착 자동 복귀
  - `GameController` 및 `IOKit HID` 게임패드 인식/매핑, `NSUserDefaults` 및 `Application Support/np2kai` 경로 로드
