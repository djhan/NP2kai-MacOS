# OpenEmu-Shaders 포크 및 Remote Swift Package 전환

## 1. 문제 원인 (`invalid #pragma parameter declaration`)

`real-crt-phosphor` 쉐이더 설치 후 선택 시 `SourceParserError.invalidParameterPragma` (`invalid #pragma parameter declaration`)가 발생한 원인은 다음과 같다.

1. `real-crt-phosphor`의 `params.inc`, `params_grille.inc`, `params_slot.inc`, `gba-comfort-color.slang`에는 RetroArch 메뉴 구분선 용도로 공백 설명 문자열을 가진 `#pragma parameter` 선언이 포함되어 있다 (예: `#pragma parameter GK_SP1 " " 0.0 0.0 0.0 1.0`).
2. `OpenEmu-Shaders`의 `SourceParser`가 호출하는 `Scanner.scanQuotedString()` (`Source/Scanner+Extensions.swift`)이 기본 `charactersToBeSkipped = .whitespacesAndNewlines` 상태에서 `scanUpTo("\"")`를 호출하여, 따옴표 내부의 공백을 먼저 건너뛴 뒤 `nil`을 반환했다.
3. 부가적으로 `presets/4K/*.slangp` 등 `#reference` 기반 프리셋은 `parameters = "..."` 목록 없이 `SOFT_ALL = "0.200000"` 형태로 값을 오버라이드하는데, `ShaderConfigSerialization.makeParameters(from:)` (`Source/Config.swift`)가 `parameters` 키가 없으면 모든 파라미터 오버라이드를 무시하는 한계가 있었다.

---

## 2. `djhan/OpenEmu-Shaders` 포크 수정 내역 (`v1.30.1`)

- 포크 저장소: `https://github.com/djhan/OpenEmu-Shaders.git` (태그 `v1.30.1`, 커밋 `fd65ec8`)
- 주요 수정 사항:
  1. `Source/Scanner+Extensions.swift`: `scanQuotedString()`에서 여는 `"` 소비 직후 `charactersToBeSkipped`를 임시로 `nil`로 전환(`defer`로 복원)하고, `scanString("\"")` / `scanUpToString("\"")`로 공백 전용(`" "`), 빈 문자열(`""`), 선행 공백을 보존하도록 수정.
  2. `Source/Config.swift`: `makeParameters(from:shaderCount:textures:)`를 확장해 `parameters` 키가 생략된 프리셋에서도 예약 키를 제외한 순수 10진수 파라미터 오버라이드를 수집하도록 개선 (`parseDecimalParameterValue`로 `"0x10"`·`"nan"`·`"1px"` 오파싱 차단).
  3. `Source/SourceParser.swift`: 중복 `#pragma format` 시 `invalidParameterPragma` 대신 `SourceParserError.multipleFormatPragma`를 던지도록 수정.
  4. `Source/SlangCompiler.swift` 외 5개 파일: `CGLSLang`, `CSPIRVCross`, `CSPIRVTools`, `ZIPFoundation`을 `internal import`로 전환해 `BUILD_LIBRARY_FOR_DISTRIBUTION = YES` 아카이브 시 `.swiftinterface`에 비공개 모듈이 노출되지 않도록 수정.
  5. `OpenEmuShaders.xcodeproj/project.pbxproj`: 폐기된 `ZIPFoundation` `development` 브랜치 참조를 `0.9.19` 이상으로 변경하고 `MARKETING_VERSION`을 `1.30.1`로 갱신.
  6. `Package.swift`: `OpenEmuShaders` 라이브러리 product 및 `v1.30.1` Release `OpenEmuShaders-1.30.1.xcframework.zip` (`macos-arm64_x86_64`) 바이너리 타겟 정의.

---

## 3. `np2kai-macos` 프로젝트 전환 구조

- `third_party/OpenEmu-Shaders` git 서브모듈 및 `np2kai.xcodeproj/project.pbxproj` 내 `OpenEmuShaders` 네이티브 타겟·`SPIRV.xcodeproj` 참조를 제거했다.
- 대신 `np2kai.xcodeproj`에 Remote Swift Package(`https://github.com/djhan/OpenEmu-Shaders.git`, `upToNextMajorVersion` `1.30.1`)를 연결해 `OpenEmuShaders` 제품을 링크하고 `np2kai.app/Contents/Frameworks/OpenEmuShaders.framework`로 자동 임베드한다.
- 버전 고정 파일: `np2kai.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

---

## 4. 향후 `OpenEmu-Shaders` 포크 업데이트 절차

1. `/Users/djhan/repos/OpenEmu-Shaders`에서 수정 및 단위 테스트·`MARKETING_VERSION` 갱신.
2. Release XCArchive 빌드 후 XCFramework 생성:
   ```bash
   xcodebuild archive -project OpenEmuShaders.xcodeproj -scheme OpenEmuShaders -configuration Release -destination "generic/platform=macOS" -archivePath build/OpenEmuShaders-macOS.xcarchive SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES
   xcodebuild -create-xcframework -archive build/OpenEmuShaders-macOS.xcarchive -framework OpenEmuShaders.framework -output build/OpenEmuShaders.xcframework
   ditto -c -k --norsrc --keepParent build/OpenEmuShaders.xcframework build/OpenEmuShaders-<VERSION>.xcframework.zip
   swift package compute-checksum build/OpenEmuShaders-<VERSION>.xcframework.zip
   ```
3. `Package.swift`의 `version`, `tag`, `checksum` 갱신 후 커밋·태그(`v<VERSION>`)·푸시 및 `gh release create`로 ZIP 에셋 업로드.
4. `np2kai-macos`에서 `Package.resolved` 업데이트(`xcodebuild -resolvePackageDependencies`).
