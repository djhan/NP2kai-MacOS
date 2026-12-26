# macOS 오디오 끊김 및 지연 개선

## 원인
- **FM/PCM**: `soundmng_sync()` 가 빈 버퍼를 볼 때마다 아직 오지 않은 시간의 소리까지 만들어 채웠다. 뒤이어 온 VM 의 소리는 자리가 없어 버려졌다. 버퍼 7개가 늘 가득 차 지연도 설정값보다 훨씬 길었다.
- **SC-55**: 8ms 버퍼 3개(24ms)를 GCD 로 채웠다. 작업 큐가 10~20ms 만 밀려도 버퍼가 비었다.

## FM/PCM (`sdl/soundmng.c`, `sound/sound.c`)
- 블록을 약 5ms(44.1kHz 에서 256프레임)로 줄이고, 블록이 다 찼을 때만 넘긴다. 앞당겨 만드는 것은 대기 블록이 목표보다 적을 때뿐이다.
- 블록을 넘긴 샘플은 `SOUNDRESERVE`(20ms)에 담아 다음 블록으로 잇는다.
- VM 이 멈췄다 따라잡아 대기량이 늘면 1초에 한 블록씩 줄인다.
- `Configure` 의 `Buffer` 는 장치 지연을 뺀 목표 지연이다. 기본값은 50ms, 하한은 40ms 이다. 저장된 이전 기본값 150ms 는 한 번만 50ms 로 바꾼다.

## SC-55 (`sdl/macos/np2kai/macsc55.m`)
- `AVAudioSourceNode` 콜백에서 소리를 바로 만든다. 미리 쌓는 버퍼가 없다.
- MIDI 는 잠금 없는 링 버퍼로 콜백에 전달한다.
- ROM 을 읽으면 웜업만 해 두고, 연주할 메시지가 올 때 출력을 켠다. 리셋용 메시지(CC 64 해제, 120, 121, 123, GM Reset)로는 켜지지 않는다.

## 끊김 기록
문제가 있을 때만 최대 1초에 한 번 콘솔에 남는다.

| 로그 | 해석 |
|---|---|
| `FM/PCM underrun: … max sync interval` | 간격이 `Buffer` 에 가깝거나 길면 VM 이 늦은 것이다. `Buffer` 를 올린다. |
| `SC-55 underrun: late N` | SC-55 계산이 제한 시간을 넘겼다. |
| `SC-55 underrun: gaps N` | 출력이 실제로 끊겼다. `late` 가 0이면 SC-55 계산이 아닌 다른 원인이다. |

## 검사
`sh tests/macos_audio/run.sh [thread|address]` — 출력 장치가 필요하며 소리는 나지 않는다.
