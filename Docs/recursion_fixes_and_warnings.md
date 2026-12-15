# 무한 재귀 버그 수정 및 경고 정리

Xcode 27.2 빌드에서 발견된 무한 재귀 버그 2건을 수정하고, 경고 대량 발생의 원인이던 빌드 옵션을 조정했다.

---

## 1. 수정 내용

### 1.1 `sdl/dosio.c` — `file_attr_c()` 무한 재귀

- **증상**: 파일 속성 조회 시 `file_attr_c()`가 자기 자신을 재호출하여 스택 오버플로.
- **원인**: upstream `a14bb65` 커밋에서 `file_attr(curpath)` 호출이 `file_attr_c(curpath)`로 바뀌면서 자기 호출이 됐다.
- **수정**: `file_attr(curpath)` 호출로 복구. `file_delete_c()`와 동일한 패턴이다.
- **비고**: upstream `AZO234/NP2kai` `wx_alpha`에도 동일하게 존재하는 버그.

### 1.2 `debugsub386.c` — `debugsub_flags()` 무한 재귀

- **증상**: 디버거에서 EFLAGS를 출력할 때 `debugsub_flags()`가 자기 자신을 재호출하여 스텍 오버플로.
- **원인**: upstream `a14bb65` 커밋에서 `flagstr[][2]` 표를 순회하던 원본 구현(`1528c89`)이 `debugsub_flags(CPU_FLAG)`를 직접 호출하는 한 줄로 대체됐다.
- **수정**: `1528c89`의 원본 구현(`flagstr[i][0]`/`flagstr[i][1]`, 비트 `0x8000` 순회, `milstr_ncat`/`str_space` 조합)으로 복원. 복원 후 `git show 1528c89:debugsub386.c`와 바이트 단위로 대조했다(주석 추가 전 기준).
- **비고**: `debugsub_regs()`는 정상 확인, 변경 없음. upstream에도 동일하게 존재하는 버그.

### 1.3 `np2kai.xcodeproj` — `CLANG_WARN_STRICT_PROTOTYPES = NO`

- **증상**: 빌드 경고의 약 70%(원래 약 2006줄 중)가 `-Wstrict-prototypes` 였다.
- **원인**: upstream 헤더 다수가 K&R 스타일(빈 괄호 `()` 함수 선언)인데 Xcode 프로젝트 빌드 설정에서 strict-prototypes 경고를 켜고 있었기 때문.-hotspot은 `io/pcidev.h`, `i386c/ia32/paging.h`, `pccore.h`, `sound/pcm86.h`, `io/serial.h`.
- **수정**: `project.pbxproj`의 Debug/Release 두 구성에서 `CLANG_WARN_STRICT_PROTOTYPES = NO`로 변경. upstream 헤더 약 15개를 수정하는 대신 빌드 옵션으로 억제했다.

## 2. 검증

- `xcodebuild -project np2kai.xcodeproj -scheme np2kai -configuration Debug clean build` → **BUILD SUCCEEDED**.
- 수정 후 `sdl/dosio.c`, `debugsub386.c`의 관련 경고 없음.
- strict-prototypes 진단 0건으로 감소(로그에서 남은 868건은 커맨드라인 플래그 에코).

## 3. 남은 경고 (미처리, 추후 결정)

np2kai 타겟 C 경고 약 570건이 남았다. 상위 플래그:

| 플래그 | 건수 | 비고 |
|---|---|---|
| `-Wunused-value` | 151 | |
| `-Wunused-variable` | 149 | |
| `-Wunused-function` | 97 | |
| `-Wshorten-64-to-32` | 73 | `debugsub386.c`에 5건 포함 |
| `-Wcomma` | 23 | |
| `-Wpointer-sign` | 20 | |
| `-Wconditional-uninitialized` | 12 | |
| 기타 | ~45 | |

주의 후보(실제 버그 가능성):

- `-Wreturn-type` 3건: `vram/videofilter.c:169`, `fdd/sxsi.c:520`, `fdd/sxsi.c:613`
- `-Wuninitialized`: `wab/wab.c:1059`

상위 파일: `cbus/ideio.c`(74), `wab/cirrus_vga.c`(68), `io/fdc.c`(38), `cbus/atapicmd.c`(26), `i386c/ia32/instructions/sse4/sse4_1.c`(25), `cbus/board118.c`(24).

`-Wunknown-warning-option` 2건(`sse4_1.c:28`, `fmgen_fmgen.cpp:6`)은 소스의 GCC pragma 가드로 인한 무해한 경고다.
