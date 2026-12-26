/**
 * @file	test_sc55.m
 * @brief	가짜 펌웨어와 실제 오디오 출력(음량 0)으로 SC-55 호스트의 상태 전환과 끊김 기록을 검사한다
 */

#include "SC55Bridge.h"
#include <stdatomic.h>
#include <unistd.h>

static atomic_uint s_testRenderDelay;
static atomic_uint s_testSentBytes;
static atomic_bool s_testRenderFails;

static bool testRender(float *left, float *right, size_t frames) {

	usleep(atomic_load(&s_testRenderDelay));
	return NP2SC55_Render(left, right, frames) && (!atomic_load(&s_testRenderFails));
}

static bool testSend(const uint8_t *bytes, size_t count) {

	atomic_fetch_add(&s_testSentBytes, (unsigned int)count);
	return NP2SC55_Send(bytes, count);
}

#define	NP2SC55_Render	testRender
#define	NP2SC55_Send	testSend
#include "../../sdl/macos/np2kai/macsc55.m"

BOOL macmodal_enter(void) { return TRUE; }
void macmodal_leave(BOOL redraw) { (void)redraw; }
NSTextField *macmodal_create_label(NSString *text, NSTextAlignment alignment, NSFont *font) { return nil; }
NSStackView *macmodal_create_hstack(NSArray<NSView *> *views, CGFloat spacing) { return nil; }
NSSlider *macmodal_create_slider(double low, double high, double value, id target, SEL action) { return nil; }
void mousemng_setcapture(BOOL capture) { (void)capture; }

static int s_checkCount = 0;

#define	CHECK(condition)	do { \
	s_checkCount++; \
	if (!(condition)) { \
		fprintf(stderr, "FAILED %s:%d: %s\n", __FILE__, __LINE__, #condition); \
		exit(1); \
	} \
} while (0)

/// 조건이 참이 될 때까지 메인 런루프를 돌리며 최대 10초 기다린다.
static BOOL waitUntil(BOOL (^condition)(void)) {

	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10.0];
	while ((!condition()) && (limit.timeIntervalSinceNow > 0.0)) {
		[[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	return condition();
}

/// 켜지자마자 잠드는 펌웨어를 만든다. 소리는 나지 않는다.
static NSArray<NSData *> *createSilentRoms(void) {

	NSMutableArray<NSData *> *roms = [NSMutableArray array];
	for (size_t index = 0; index < NELEMENTS(kRequiredSC55Roms); index++) {
		NSMutableData *rom = [NSMutableData dataWithLength:kRequiredSC55Roms[index].allowedSizes[0]];
		((uint8_t *)rom.mutableBytes)[2] = 1;
		((uint8_t *)rom.mutableBytes)[0x100] = 0x1a;
		[roms addObject:rom];
	}
	return roms;
}

static BOOL prepare(NP2SC55Synthesizer *synthesizer) {

	__block int result = -1;
	[synthesizer startWithRoms:createSilentRoms() completion:^(NSError *error) {
		result = (error == nil) ? 1 : 0;
	}];
	waitUntil(^BOOL { return result >= 0; });
	return result == 1;
}

static void sendMessage(NP2SC55Synthesizer *synthesizer, NSArray<NSNumber *> *message) {

	UINT8 bytes[8];
	for (NSUInteger index = 0; index < message.count; index++) {
		bytes[index] = message[index].unsignedCharValue;
	}
	[synthesizer sendBytes:bytes count:message.count];
}

static void testMessageFilter(void) {

	const uint8_t silent[][3] = { {0xb0, 64, 0}, {0xb3, 120, 0}, {0xbf, 121, 0}, {0xb0, 123, 0}, {0xf8, 0, 0} };
	const uint8_t musical[][3] = { {0x90, 60, 100}, {0xc0, 1, 0}, {0xb0, 7, 100}, {0xb0, 64, 127}, {0xf0, 0x41, 0xf7} };
	for (int index = 0; index < 5; index++) {
		CHECK(!startsSc55Playback(silent[index], 3));
		CHECK(startsSc55Playback(musical[index], 3));
	}
	CHECK(!startsSc55Playback(silent[0], 0));
}

static void testRingBuffer(void) {

	static uint8_t block[NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES];
	atomic_store(&s_midiReadPosition, 0xfffffff0u);
	atomic_store(&s_midiWritePosition, 0xfffffff0u);
	CHECK(enqueueMidiBytes(block, sizeof(block)));
	CHECK(!enqueueMidiBytes(block, 1));
	atomic_store(&s_midiReadPosition, atomic_load(&s_midiWritePosition));
	CHECK(enqueueMidiBytes(block, 1));
	atomic_store(&s_midiReadPosition, atomic_load(&s_midiWritePosition));
}

static void testLifecycle(void) {

	NP2SC55Synthesizer *synthesizer = [NP2SC55Synthesizer sharedInstance];
	__block int failureCount = 0;
	synthesizer.failureHandler = ^(NSString *message) { failureCount++; };
	sendMessage(synthesizer, @[@0x90, @60, @100]);
	CHECK(!synthesizer.isRunning);

	/* 준비하거나 정리용 메시지를 받은 것만으로는 켜지지 않는다 */
	CHECK(prepare(synthesizer));
	CHECK(synthesizer.isRunning);
	sendMessage(synthesizer, @[@0xf0, @0x7e, @0x7f, @0x09, @0x01, @0xf7]);
	sendMessage(synthesizer, @[@0xb0, @123, @0]);
	usleep(50000);
	CHECK(atomic_load(&s_playState) == NP2SC55StatePrepared);

	/* 연주할 메시지를 받으면 켜지고, 보관한 GM Reset(6바이트)을 먼저 보낸다 */
	sendMessage(synthesizer, @[@0x90, @60, @100]);
	/* 켜지는 동안 바로 뒤따라온 음 끄기 메시지도 버리지 않는다 */
	sendMessage(synthesizer, @[@0xb0, @123, @0]);
	CHECK(waitUntil(^BOOL { return atomic_load(&s_testSentBytes) == 12; }));
	CHECK(atomic_load(&s_playState) == NP2SC55StateRunning);

	/* 정상 재생 중에는 기록할 것이 없다 */
	atomic_exchange(&s_outputGapCount, 0);
	usleep(700000);
	CHECK(atomic_load(&s_outputGapCount) == 0);

	/* 일시정지하면 MIDI 가 쌓이고, 재개하면 공백으로 세지 않고 이어진다 */
	[synthesizer setPaused:YES];
	usleep(300000);
	sendMessage(synthesizer, @[@0x80, @60, @0]);
	usleep(100000);
	CHECK(atomic_load(&s_testSentBytes) == 12);
	[synthesizer setPaused:NO];
	CHECK(waitUntil(^BOOL { return atomic_load(&s_testSentBytes) == 15; }));
	CHECK(atomic_load(&s_outputGapCount) == 0);

	/* 계산이 늦으면 late 와 gaps 를 센다 */
	atomic_store(&s_testRenderDelay, 40000);
	CHECK(waitUntil(^BOOL { return (atomic_load(&s_lateRenderCount) > 0) && (atomic_load(&s_outputGapCount) > 0); }));
	atomic_store(&s_testRenderDelay, 0);

	/* 리셋하거나 ROM 을 바꾸면 다시 준비 상태가 된다 */
	[synthesizer reset];
	CHECK(waitUntil(^BOOL { return atomic_load(&s_playState) == NP2SC55StatePrepared; }));
	CHECK(prepare(synthesizer));
	CHECK(atomic_load(&s_playState) == NP2SC55StatePrepared);

	/* 일시정지 중에 켜면 재개할 때까지 소리를 만들지 않는다 */
	unsigned int sentBytes = atomic_load(&s_testSentBytes);
	[synthesizer setPaused:YES];
	sendMessage(synthesizer, @[@0x90, @60, @100]);
	usleep(200000);
	CHECK(atomic_load(&s_testSentBytes) == sentBytes);
	[synthesizer setPaused:NO];
	CHECK(waitUntil(^BOOL { return atomic_load(&s_testSentBytes) == (sentBytes + 3); }));
	CHECK(failureCount == 0);

	/* 렌더링이 실패하면 한 번만 알리고 정지하며, 다시 준비할 수 있다 */
	atomic_store(&s_testRenderFails, true);
	CHECK(waitUntil(^BOOL { return failureCount > 0; }));
	usleep(100000);
	CHECK((failureCount == 1) && (!synthesizer.isRunning));
	atomic_store(&s_testRenderFails, false);
	CHECK(prepare(synthesizer));

	/* 준비 도중 정지하면 정지 상태로 남는다 */
	[synthesizer startWithRoms:createSilentRoms() completion:nil];
	[synthesizer stop];
	usleep(500000);
	CHECK(!synthesizer.isRunning);
}

int main(void) {

	@autoreleasepool {
		/* 등록만 하므로 디스크에 저장되지 않는다 */
		[[NSUserDefaults standardUserDefaults] registerDefaults:@{ kSC55OutputVolumeKey: @0.0 }];
		testMessageFilter();
		testRingBuffer();
		testLifecycle();
		printf("test_sc55: %d checks passed\n", s_checkCount);
	}
	return 0;
}
