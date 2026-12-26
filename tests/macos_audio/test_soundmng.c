/**
 * @file	test_soundmng.c
 * @brief	가상의 VM 과 `AudioQueue` 시계로 FM/PCM 출력이 빠짐없이 이어지고 목표 지연을 지키는지 검사한다
 */

#include "compiler.h"
#include <AudioToolbox/AudioToolbox.h>

static OSStatus testNewOutput(AudioQueueRef *queue) { *queue = (AudioQueueRef)1; return noErr; }
static OSStatus testAllocate(UInt32 size, AudioQueueBufferRef *buffer);

#define	AudioQueueNewOutput(format, callback, data, loop, mode, flags, queue)	testNewOutput(queue)
#define	AudioQueueAllocateBuffer(queue, size, buffer)	testAllocate(size, buffer)
#define	AudioQueueEnqueueBuffer(queue, buffer, count, packets)	((void)0)
#define	AudioQueueStart(queue, time)	((void)0)
#define	AudioQueuePause(queue)			((void)0)
#define	AudioQueueStop(queue, now)		((void)0)
#define	AudioQueueDispose(queue, now)	((void)0)
/* 실제 시간 대신 가상 시간으로 돌린다 */
static UINT64 s_testTime = 1;
#define	clock_gettime_nsec_np(clock)	(s_testTime)

#include "../../sound/sound.c"
#include "../../sdl/soundmng.c"
#include "../../common/parts.c"

NP2CFG np2cfg;
NP2OSCFG np2oscfg;
PCCORE pccore;
I386CORE i386core;
UINT32 s_testUnused;
int mmxflag;

void beep_eventreset(void) {}
void sysmng_update(UINT flags) { (void)flags; }

static UINT8 s_bufferStorage[MACAUDIO_NQUEUEBUF][65536];
static AudioQueueBuffer s_buffers[MACAUDIO_NQUEUEBUF];
static UINT s_bufferCount = 0;

static OSStatus testAllocate(UInt32 size, AudioQueueBufferRef *buffer) {

	AudioQueueBuffer value = { .mAudioDataBytesCapacity = size, .mAudioData = s_bufferStorage[s_bufferCount % MACAUDIO_NQUEUEBUF] };
	memcpy(&s_buffers[s_bufferCount % MACAUDIO_NQUEUEBUF], &value, sizeof(value));
	*buffer = &s_buffers[s_bufferCount++ % MACAUDIO_NQUEUEBUF];
	return noErr;
}

static UINT32 s_generated;
/* 한 프레임 동안 사운드 I/O 가 일어나는 횟수. 1이면 게임이 사운드 칩을 건드리지 않는 프레임이다 */
static int s_stepsPerFrame = 8;

/// 1, 2, 3 … 을 만드는 음원. 출력이 이 순서대로 나오지 않으면 소리가 빠진 것이다.
static void SOUNDCALL generateRamp(void *handle, SINT32 *pcm, UINT count) {

	(void)handle;
	while (count--) {
		s_generated++;
		*pcm++ = (s_generated % 30000) + 1;
		*pcm++ = (s_generated % 30000) + 1;
	}
}

typedef struct {
	double	averageLatency;
	double	tailLatency;
	double	skippedPercent;
	UINT	brokenSamples;
	UINT	underruns;
} RESULT;

/// VM 을 `seconds` 초 동안 돌린다. 한 프레임(17.7ms)은 4ms 안에 몰아서 실행된다.
///
/// - Parameters:
///   - rate: 샘플링 레이트(Hz).
///   - latency: `Buffer` 설정(ms).
///   - stallMsec: 5초마다 VM 이 멈추는 시간(ms).
static RESULT run(UINT rate, UINT latency, double stallMsec, int seconds) {

	const double frameMsec = 1000.0 / 56.42;
	RESULT result = { 0 };
	double vmTime = 0.0;
	double latencySum = 0.0;
	UINT latencyCount = 0;
	UINT32 played = 0;
	UINT callbackCount = 0;
	static UINT64 timeBase = 1;

	pccore.realclock = 40000000;
	CPU_CLOCK = 0;
	CPU_BASECLOCK = 0;
	CPU_REMCLOCK = 0;
	np2cfg.vol_master = 100;
	np2oscfg.snddrv = SNDDRV_MACOS;
	s_generated = 0;
	if (sound_create(rate, latency) != SUCCESS) {
		printf("sound_create failed\n");
		exit(1);
	}
	sound_changeclock();
	sound_streamregist(NULL, generateRamp);
	soundmng_play();
	const double blockMsec = s_macAudioFrameBytes / 4 * 1000.0 / rate;
	double nextCallback = blockMsec;
	srand(1);

	for (int frame = 0; frame * frameMsec < seconds * 1000.0; frame++) {
		double wallTime = MAX(frame * frameMsec + (rand() % 2000) / 1000.0, vmTime);
		if ((stallMsec > 0.0) && (frame % 282 == 200)) {
			wallTime += stallMsec;
		}
		for (int step = 0; step < s_stepsPerFrame; step++) {
			wallTime += 4.0 / s_stepsPerFrame;
			while (nextCallback <= wallTime) {
				AudioQueueBufferRef buffer = &s_buffers[callbackCount++ % MACAUDIO_NQUEUEBUF];
				macaudio_callback(NULL, s_macAudioQueue, buffer);
				const SINT16 *samples = (const SINT16 *)buffer->mAudioData;
				if ((played > 0) && (samples[s_macAudioFrameBytes / 2 - 1] == 0)) {
					result.underruns++;
				}
				for (UINT index = 0; index < s_macAudioFrameBytes / 4; index++) {
					if (samples[index * 2] == 0) {
						continue;
					}
					played++;
					if (samples[index * 2] != (SINT16)((played % 30000) + 1)) {
						result.brokenSamples++;
					}
				}
				nextCallback += blockMsec;
			}
			s_testTime = timeBase + (UINT64)(wallTime * 1000000.0);
			CPU_CLOCK += (UINT32)(pccore.realclock * (frameMsec / 1000.0) / s_stepsPerFrame);
			soundmng_sync();
			sound_sync();
		}
		vmTime = wallTime;
		if (frame > 300) {
			/* 만든 뒤 아직 스피커로 나가지 않은 소리의 길이 */
			double current = (s_generated - played) * 1000.0 / rate + (MACAUDIO_NQUEUEBUF - 1) * blockMsec + (nextCallback - wallTime);
			latencySum += current;
			latencyCount++;
			result.tailLatency = current;
		}
	}
	result.averageLatency = latencySum / latencyCount;
	result.skippedPercent = 100.0 - s_generated * 100.0 / ((double)rate * seconds);
	timeBase = s_testTime + 1;
	printf("%6uHz Buffer %4ums stall %2.0fms: latency avg %.0fms end %.0fms, generated %+.2f%%, broken %u, underruns %u\n",
		   rate, latency, stallMsec, result.averageLatency, result.tailLatency, -result.skippedPercent, result.brokenSamples, result.underruns);
	sound_destroy();
	return result;
}

static int s_failures = 0;

static void check(BOOL condition, const char *message) {

	if (!condition) {
		printf("  FAILED: %s\n", message);
		s_failures++;
	}
}

int main(void) {

	const UINT rates[] = { 11025, 22050, 44100, 48000, 96000, 192000 };
	for (UINT index = 0; index < NELEMENTS(rates); index++) {
		RESULT result = run(rates[index], 50, 0.0, 30);
		check(result.brokenSamples == 0, "samples are lost or repeated");
		check(fabs(result.skippedPercent) < 0.5, "sound does not follow the VM time");
		check(result.underruns == 0, "sound is interrupted");
		check(result.averageLatency < 65.0, "latency is too long");
	}
	RESULT shortBuffer = run(44100, 40, 0.0, 30);
	check((shortBuffer.underruns == 0) && (shortBuffer.brokenSamples == 0), "sound is interrupted at 40ms");
	check(fabs(shortBuffer.skippedPercent) < 0.5, "sound does not follow the VM time at 40ms");
	check(shortBuffer.averageLatency < 50.0, "latency at 40ms is too long");
	s_stepsPerFrame = 1;
	RESULT idle = run(44100, 50, 0.0, 30);
	check((idle.underruns == 0) && (idle.brokenSamples == 0), "sound is interrupted without sound I/O");
	check(fabs(run(44100, 40, 0.0, 30).skippedPercent) < 0.5, "VM time is lost without sound I/O");
	s_stepsPerFrame = 8;
	RESULT longBuffer = run(44100, 1000, 0.0, 30);
	check((longBuffer.averageLatency > 900.0) && (longBuffer.averageLatency < 1100.0), "latency at 1000ms");
	RESULT stalled = run(44100, 50, 60.0, 29);
	check(stalled.brokenSamples == 0, "samples are lost or repeated after a stall");
	check(run(44100, 50, 15.0, 29).underruns == 0, "a 15ms stall interrupts sound");
	check(stalled.averageLatency < 90.0, "latency keeps growing after stalls");
	soundmng_deinitialize();
	printf("test_soundmng: %s\n", (s_failures == 0) ? "passed" : "FAILED");
	return (s_failures == 0) ? 0 : 1;
}
