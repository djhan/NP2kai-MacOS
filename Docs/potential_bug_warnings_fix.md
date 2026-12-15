# Potential-Bug 경고 수정 (Xcode 27.2)

Xcode 27.2 빌드에서 감지된 potential-bug 경고 4건을 수정한 내역이다.
모두 업스트림 `AZO234/NP2kai`(`wx_alpha`)에도 존재하는 코드이므로, 수정 시
업스트림과의 차이를 줄이기 위한 최소 변경만 적용했다.

## 수정 내역

### 1. `wab/wab.c` — `-Wuninitialized` (`np2wab_getbmp`)

**증상**: `lpbits`가 WIN 브랜치(`CreateDIBSection`)에서만 대입되고
`#else`(macOS/Linux) 브랜치에서는 초기화되지 않은 채로 사용됨.

**분석**:
- `np2wab_reset()`이 `curWidth/curHeight`를 640/480(`WAB_RESERVED_WIDTH/HEIGHT`),
  `wndWidth/wndHeight`도 640/480으로 설정하므로, `#else` 분기의 복사 루프가
  실제로 실행된다. 즉 단순 경고가 아니라 미초기화 사용 + NULL 참조 위험이 있다.
- `SUPPORT_WAB`는 pbxproj에서 정의되며, macOS에서 `MID_BMPSAVE`
  (`sdl/sysmenu.c`) 경로로 `np2wab_writebmp` → `np2wab_getbmp`가 호출된다.
- macOS에서는 `NP2_WIN`도 `NP2_X`도 정의되지 않는다.

**수정**:
- `lpbits = NULL;`로 명시적 초기화.
- `#else` 브랜치에서 `lpbits` 기반 `buf` 계산과 복사 루프를
  `if (lpbits)` 가드로 감싸 NULL 참조를 방지.
- WIN/NP2_X 브랜치는 건드리지 않음. (참고: WIN 브랜치의 `buf` 미대입 문제는
  업스트림 고유 버그이며 이번 승인 범위에서 제외.)

### 2. `vram/videofilter.c` — `-Wreturn-type` (`XYZtoRGB_d`)

**증상**: 반환 타입이 `uint32_t`인데 return 문이 없어 fall-through.

**수정**: `return 0;` 추가.
- 원래 반환 의도(변환 결과 XYZ 팩값)는 없어도 무방하다.
  호출측 `XYZtoRGB()`가 `XYZtoRGB_d()`의 반환값을 사용하지 않는다.

### 3. `fdd/sxsi.c` — `-Wreturn-type` ×2 (`sxsi_state_save`, `sxsi_state_load`)

**증상**: `BRESULT`을 반환해야 하는 함수에서 for 루프 이후 return이 누락됨.

**수정**: 두 함수 모두 루프 정상 종료 시 `return SUCCESS;` 추가.
루프 내 `break`로 빠지는 경로는 각자 return을 이미 가지고 있었다.

## 검증

```
xcodebuild -project np2kai.xcodeproj -scheme np2kai -configuration Debug clean build
```

- `** BUILD SUCCEEDED **` 확인.
- 전체 빌드 로그에서 `-Wuninitialized`, `-Wreturn-type` 경고 0건 확인.
- 잔여 경고(unused-variable/function, pointer-sign, shorten-64-to-32 등)는
  기존부터 존재하던 항목으로 이번 수정 범위와 무관.

## `-Wshadow` 조사 결과

보고된 `-Wshadow` 경고("declaration of 'eip' shadows a parameter")는
**현재 빌드 설정에서 재현되지 않았다.**

- 저장된 빌드 로그에 "shadows a parameter" 진단이 0건.
- 로그에서 "shadow"로 검색되는 유일한 항목은 서드파티(SPIRV/SPIRV-Tools)
  C++ 컴파일 플래그의 `-Wno-shadow`뿐이다.
- np2kai 자체 C 타깃에는 `-Wshadow`가 활성화되어 있지 않다.
  (`-Wno-shadow`는 Xcode 기본 컴파일 라인에서 온다; pbxproj에는
   shadow 관련 설정 없음.)

따라서 구버전 빌드 로그나 Xcode UI 표시에서 나온 것으로 추정된다.
참고로 코드상의 후보 지점은 다음과 같다:

- `i386c/ia32/disasm.c:783` — `disasm(UINT32 *eip, ...)`: `eip`가
  out-param으로 쓰이며(`*eip = ctx->eip`, :809), `cpu_disasm2str(UINT32 eip)`
  (:815)에서도 `eip` 파라미터가 국소 변수로 재선언되는 형태와 유사.
- `i386c/ia32/task.c:187`, `i386c/ia32/cpu.h:1439` — 국소 `UINT32 eip;` 선언.

### 강제 재현 시도 (2026-12-15)

1. **단일 파일**: `disasm.c`를 Xcode 실제 컴파일 라복에 `-Wshadow`만
   활성화(`-Wno-shadow` → `-Wshadow`)하여 컴파일 → 경고 0건, exit 0.
2. **트리 전체**: 빌드 로그의 CompileC 블록 863건 중 순수 C 컴파일 587건을
   골라(나머지 2건은 `builtin-ScanDependencies`) 모두 `-Wshadow`를 켜고
   병렬 컴파일(`.o`/`.d`는 임시 경로로 리다이렉트) →
   - 트리 전체 88개 파일에서 523건 경고(전부 `-Wshadow` 포함 기존 스타일 경고).
   - 최다: `wab/cirrus_vga.c` 76, `cbus/ideio.c` 74, `io/fdc.c` 38,
     `cbus/atapicmd.c` 26, `i386c/.../sse4/sse4_1.c` 25, `cbus/board118.c` 24.
   - **`eip` 관련 경고 0건, `disasm.c` 경고 0건** (리포트에 파일 자체 없음).
3. **git 이력**: `disasm.c`는 2020-05-16(`c38d029`) 이후 변경 없음,
   워킹트리에도 미수정 상태.

**결론**: `eip`가 파라미터를 섀도잉한다는 경고는 현재 소스/설정 어느 형태에서도
재현되지 않는다. 구버전 빌드 로그, 다른 빌드 구성(예: `-Wshadow`를 켠
다른 환경), 또는 Xcode UI의 오래된 진단 표시일 가능성이 높다.
정확한 재현이 필요하면 해당 경고의 원본 로그 라인(파일:줄)을 확보한 뒤
다시 조사한다.