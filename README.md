# Neko Project II kai for MacOS

<p align="center">
 <img src = "./nekomimi_icon.png" width = 256 height = 256>
</p>

# 진정한 언어로 씌어진 해설

**NP2kai for MacOS** 는 맥용 PC9801 에뮬레이터입니다. 이 앱은 [NP2Kai](https://github.com/yosshin4059/NP2kai)에서 포크되었으며, 맥 지원을 위해 수정된 부분이 있습니다.

## 기능
* Apple Silicon 지원
* 네이티브 앱 아이콘 (고양이귀! 고양이귀! 고양이귀! 소리질러!!!!)
* 메뉴에서 각종 기능 접근 가능.
* GLSlang Shader 지원
* CoreMIDI 지원 + SC55 지원 내장

## 동작사양
MacOS 27.2 이상에서 실행 가능합니다.

## 사용법

### 실행
이 프로젝트를 clone(`git clone --recursive`)한 다음(이미 clone 했다면 `git submodule update --init --recursive` 실행), Xcode에서 프로젝트 파일을 열고 빌드하면 됩니다(Slang 쉐이더 프레임워크 `OpenEmuShaders`는 Swift Package로 자동 다운로드됩니다). 또는 릴리즈된 앱을 다운로드받아 더블클릭해서 실행해도 됩니다. 어느 쪽이 좋냐고요? 동전 던지기로 결정하세요.

### bios 와 폰트
앱을 실행할 때, 폰트가 정상적으로 표시되지 않는 등 문제가 발생할 수 있습니다. 
이 때, 앱과 동일한 폴더 또는 `~/Library/Application Support/np2kai` 폴더 안에 다음 파일들을 복사해 넣은 다음, 앱을 재실행하세요.

```
2608_bd.wav 
2608_hh.wav
2608_rim.wav
2608_sd.wav
2608_tom.wav 
2608_top.wav 
bios.rom 
bios9821.rom
font.bmp
FONT.ROM
```

### 각종 설정
`NP2Kai/Settings` 를 선택해서 CPU, CPU 아키텍쳐, 사운드 설정이 가능합니다. 사용하고자 하는 사양으로 맞춰서 사용하세요.

CPU 아키텍쳐를 286으로 설정하고 대용량 NHD 이미지를 하드디스크로 지정하는 경우, `Disk/Use IDE Bios`를 꺼야 합니다. 이게 켜져 있으면 40MB 이하의 HDI 이미지만 정상적으로 부팅 가능합니다.

`Screen/Screen Option/Shader` 에서 GLSlang 쉐이더를 적용할 수 있습니다. 쉐이더 파일은 `~/Library/Application Support/np2kai/shaders` 에 추가할 수 있습니다. Shader를 업데이트해서 이제 다양한 GLSlang 쉐이더를 자유롭게 사용할 수 있습니다.

맥 Audio Midi Setting 에서 연결된 미디 장비가 있는 경우, `Device/Midi Output`에서 미디 장비를 연결할 수 있습니다. 이 옵션이 활성화되면 Pricess Maker 2 등에서 MIDI 음악을 재생하는 게 가능합니다.
또한 YosAwed 씨의 [MPX68K](https://github.com/YosAwed/MPX68K) 프로젝트의 SC55 지원 기능을 추가했습니다. `Device/Midi Output/Choose SC55 Rom Folder...`를 실행해서 SC55의 롬 파일 4개가 들어있는 폴더를 선택하면 됩니다. 이후에는 `Device/Midi Output/SC55`를 체크하는 것만으로 기능을 껐다켰다 할 수 있습니다.
SC55 의 롬 파일은 다음과 같습니다.
| File | Required size |
| --- | --- |
| `sc55_rom1.bin` | 32,768 bytes |
| `sc55_rom2.bin` | 262,144 or 524,288 bytes |
| `sc55_waverom1.bin` | 1,048,576 bytes |
| `sc55_waverom2.bin` | 1,048,576 bytes |
| `sc55_waverom3.bin` | 1,048,576 bytes |
 
`Device/Use Mac Keyboard Layout`이 켜져 있으면 현재 맥 키보드 레이아웃 기준으로 키 입력이 가능합니다. 이걸 끄면 PC98 키보드 레이아웃이 적용됩니다.
`Device/Gamepad Option`에선 연결된 게임패드의 키 매핑이 가능합니다.

그리고 PC98 윈도우 내부를 클릭하면 마우스 캡쳐가 시작되어 PC98 내부의 마우스처럼 동작합니다. 이 상태에서 빠져나오려면 `Command+Option+M` 을 누르십시오.

### 기타
AI가 없었다면 제가 이렇게까지 만들진 못했을 겁니다. 궁금한 점이 있으시다면 저한테 묻는 대신 AI에게 물어보시기 바랍니다 (빵긋).

# English

**NP2kai for MacOS** is a PC9801 emulator for Mac. This app is forked from [NP2Kai](https://github.com/yosshin4059/NP2kai) and includes modifications to support Mac.

## Features

* Apple Silicon support
* Native app icon (Cat ears! Cat ears! Cat ears! Scream it out!!!!)
* Various features accessible from the menu.
* GLSlang Shader support
* CoreMIDI support + Internal SC55 support

## Specification
Runs on macOS 27.2 or later.

## Usage

### Running

Clone this project with submodules (`git clone --recursive`) — or run `git submodule update --init --recursive` if already cloned — then open the project file in Xcode and build it (`OpenEmuShaders` is resolved automatically via Swift Package Manager). Alternatively, download a released app and double-click to run it. Which one is better? Flip a coin to decide.

### BIOS and Fonts

When launching the app, you may run into issues such as fonts not displaying properly.
In this case, copy the following files into the same folder as the app or into `~/Library/Application Support/np2kai`, then restart the app.

```
2608_bd.wav 
2608_hh.wav
2608_rim.wav
2608_sd.wav
2608_tom.wav 
2608_top.wav 
bios.rom 
bios9821.rom
font.bmp
FONT.ROM

```

### Settings

Select `NP2Kai/Settings` to configure CPU, CPU architecture, and sound settings. Set them to match the specs you want to use.

If you set the CPU architecture to 286 and assign a large NHD image as a hard disk, turn off `Disk/Use IDE Bios`. When this is turned on, only HDI images of 40MB or smaller can boot properly.

You can apply GLSlang shaders under `Screen/Screen Option/Shader`. Shader files can be added to `~/Library/Application Support/np2kai/shaders`.

If you have MIDI devices connected in macOS Audio MIDI Setup, you can connect a MIDI device under `Device/Midi Output`. When this option is enabled, you can play MIDI music in games like Princess Maker 2.
Additionally, SC55 support from YosAwed's [MPX68K](https://github.com/YosAwed/MPX68K) project has been added. Run `Device/Midi Output/Choose SC55 Rom Folder...` and select the folder containing the four SC55 ROM files. After that, you can toggle this feature on or off simply by checking or unchecking `Device/Midi Output/SC55`.
The ROM files for the SC-55 are as follows:
| File | Required size |
| --- | --- |
| `sc55_rom1.bin` | 32,768 bytes |
| `sc55_rom2.bin` | 262,144 or 524,288 bytes |
| `sc55_waverom1.bin` | 1,048,576 bytes |
| `sc55_waverom2.bin` | 1,048,576 bytes |
| `sc55_waverom3.bin` | 1,048,576 bytes |

When `Device/Use Mac Keyboard Layout` is turned on, key input follows your current Mac keyboard layout. Turning it off applies the PC98 keyboard layout.
Under `Device/Gamepad Option`, you can map keys for a connected gamepad.

Clicking inside the PC98 window starts mouse capture so the mouse behaves like the mouse inside PC98. To exit this state, press `Command+Option+M`.

### Miscellaneous

Without AI, I wouldn't have been able to build this far. If you have any questions, please ask AI instead of me (grin).

---

# 日本語

**NP2kai for MacOS** はMac向けのPC9801エミュレータです。このアプリは [NP2Kai](https://github.com/yosshin4059/NP2kai) からフォークされており、Mac対応のための修正が加えられています。

## 機能

* Apple Silicon 対応
* ネイティブアプリアイコン（猫耳！猫耳！猫耳！叫べぇぇぇ！！！！）
* メニューから各種機能にアクセス可能。
* GLSlang Shader 対応
* CoreMIDI 対応 + 内装のSC55

## 動作仕様
macOS 27.2 以降で動作します。

## 使い方

### 実行

このプロジェクトをサブモジュール込み（`git clone --recursive`）でcloneしたあと（すでにclone済みの場合は `git submodule update --init --recursive` を実行）、Xcodeでプロジェクトファイルを開いてビルドすればOKです（`OpenEmuShaders` はSwift Package Manager経由で自動的に取得されます）。または、リリースされているアプリをダウンロードしてダブルクリックで実行しても構いません。どちらが良いかって？コイントスで決めてください。

### BIOSとフォント

アプリを起動した際、フォントが正常に表示されないなどの問題が発生することがあります。
その場合は、アプリと同じフォルダ、または `~/Library/Application Support/np2kai` フォルダの中に以下のファイルをコピーしてから、アプリを再起動してください。

```
2608_bd.wav 
2608_hh.wav
2608_rim.wav
2608_sd.wav
2608_tom.wav 
2608_top.wav 
bios.rom 
bios9821.rom
font.bmp
FONT.ROM

```

### 各種設定

`NP2Kai/Settings` を選択すると、CPU、CPUアーキテクチャ、サウンドの設定ができます。使用したいスペックに合わせて設定してください。

CPUアーキテクチャを286に設定し、大容量のNHDイメージをハードディスクとして指定する場合は、`Disk/Use IDE Bios` をオフにする必要があります。これがオンになっていると、40MB以下のHDIイメージのみが正常にブートできます。

`Screen/Screen Option/Shader` からGLSlangシェーダーを適用できます。シェーダーファイルは `~/Library/Application Support/np2kai/shaders` に追加できます。

MacのAudio MIDI設定で接続されているMIDI機器がある場合、`Device/Midi Output` からMIDI機器を接続できます。このオプションを有効にすると、プリンセスメーカー2などでMIDI音楽を再生できます。
また、YosAwed氏の[MPX68K](https://github.com/YosAwed/MPX68K)プロジェクトにおけるSC55サポート機能を追加しました。Device/Midi Output/Choose SC55 Rom Folder...を実行し、4つのSC55用ROMファイルが入ったフォルダを選択してください。その後は、Device/Midi Output/SC55にチェックを入れるだけで機能のオン・オフを切り替えられます。
SC-55のROMファイルは以下の通りです。
| File | Required size |
| --- | --- |
| `sc55_rom1.bin` | 32,768 bytes |
| `sc55_rom2.bin` | 262,144 or 524,288 bytes |
| `sc55_waverom1.bin` | 1,048,576 bytes |
| `sc55_waverom2.bin` | 1,048,576 bytes |
| `sc55_waverom3.bin` | 1,048,576 bytes |

`Device/Use Mac Keyboard Layout` がオンになっていると、現在のMacのキーボードレイアウト基準でキー入力ができます。これをオフにするとPC98のキーボードレイアウトが適用されます。
`Device/Gamepad Option` では、接続したゲームパッドのキーマッピングが可能です。

また、PC98ウィンドウ内をクリックするとマウスキャプチャが開始され、PC98内部のマウスのように動作します。この状態から抜けるには `Command+Option+M` を押してください。

### その他

AIがなかったらここまで作れなかったと思います。気になることがあれば、私に聞く代わりにAIに聞いてみてください（ニッコリ）。

## Change Log

- 2026-12-26: macOS 오디오 끊김 및 지연 개선. FM/PCM 소리 누락을 없애고 지연을 약 650ms에서 50ms로 줄였으며(`Buffer` 기본값 50ms), `SC-55`는 오디오 콜백에서 바로 생성하고 실제 연주할 때만 구동. 메뉴가 열려 VM이 멈춘 동안에는 소리도 멈춤. 상세는 [Docs](Docs/audio_dropout_fix.md) 참조.
  - **English**: Fixed audio dropouts and reduced latency on macOS. FM/PCM sound is no longer lost, and latency is down from about 650ms to 50ms (`Buffer` now defaults to 50ms). `SC-55` audio is now generated directly in the audio callback, and it runs only when music is actually played. Sound also pauses while an open menu has the VM paused. See [Docs](Docs/audio_dropout_fix.md) (Korean) for details.
  - **日本語**: macOSでの音切れと遅延を改善。FM/PCMの音の欠落をなくし、遅延を約650msから50msに短縮しました(`Buffer` の既定値は50ms)。`SC-55` の音はオーディオコールバック内で直接生成し、実際に演奏するときだけ動作します。メニューを開いてVMが停止している間は、音も停止します。詳細は [Docs](Docs/audio_dropout_fix.md)(韓国語)を参照してください。
- 2026-12-24: macOS 마우스 입력 품질 개선(PC-98 기준 해상도 `0.5` 등방 정규화로 6K 대형 디스플레이 과감속 해소, `GCMouse` Raw Input 옵션, 빠른 클릭 래치, 버스 마우스 8-bit 초과분 이월 및 저속 절삭 보정) 및 `Device/Mouse` 서브메뉴 추가. 상세는 [Docs](Docs/macos_mouse_improvement.md) 참조.
- 2026-12-20: `SC-55` 기능 지원 및 OpenEmuShader 포크의 기능 업데이트.
- 2026-12-17: `OpenEmu-Shaders` 포크(`v1.30.1`)로 공백 전용 `#pragma parameter` 설명 및 `parameters` 키 생략 프리셋 오버라이드를 지원하고, `third_party/OpenEmu-Shaders` 서브모듈을 제거해 Remote Swift Package(`XCFramework`) 연동으로 전환. 상세는 [Docs](Docs/openemu_shaders_spm_migration.md) 참조.
- 2026-12-15: Xcode 27.2 기준 potential-bug 경고 4건 수정 (`wab.c` `-Wuninitialized`, `videofilter.c`/`sxsi.c` `-Wreturn-type` ×3). 상세는 [Docs](Docs/potential_bug_warnings_fix.md) 참조.
- 이전 변경 이력은 [history.md](history.md) 참고.