/**
 * @file	macsc55.m
 * @brief	Nuked SC-55 소프트웨어 신디사이저 호스트, ROM 검증/북마크 영속화 및 볼륨 패널 구현
 */

#include "compiler.h"
#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>
#include "mousemng.h"
#include "SC55Bridge.h"
#import "macmodal.h"
#import "macsc55.h"

static NSString *const kSC55ErrorDomain = @"djhan.np2kai.sc55";
static NSString *const kSC55OutputVolumeKey = @"SC55OutputVolume";
static NSString *const kSC55RomBookmarkKey = @"SC55ROMFolderBookmark";
static NSString *const kSC55RomBookmarkScopedKey = @"SC55ROMFolderBookmarkIsScoped";

enum {
	NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES	= 65536,	/* 2의 거듭제곱 */
	NP2_SC55_MIDI_CHUNK_MAX_BYTES		= 1024,
	NP2_SC55_AUDIO_SAMPLE_RATE			= 64000,
	NP2_SC55_AUDIO_CHANNEL_COUNT		= 2,
	NP2_SC55_RENDER_MAX_FRAMES			= 4096,		/* `NP2SC55_Render()` 는 한 번에 8192 프레임까지만 만든다 */
	NP2_SC55_WARMUP_BLOCK_FRAMES		= 1024,
	NP2_SC55_WARMUP_BLOCK_COUNT			= 250
};

typedef struct {
	const char	*fileName;
	size_t		allowedSizes[2];
	size_t		allowedCount;
} NP2SC55RomRequirement;

static const NP2SC55RomRequirement kRequiredSC55Roms[] = {
	{ "sc55_rom1.bin",		{ 0x8000,   0       }, 1 },
	{ "sc55_rom2.bin",		{ 0x40000,  0x80000 }, 2 },
	{ "sc55_waverom1.bin",	{ 0x100000, 0       }, 1 },
	{ "sc55_waverom2.bin",	{ 0x100000, 0       }, 1 },
	{ "sc55_waverom3.bin",	{ 0x100000, 0       }, 1 }
};

/// 지정된 메시지로 SC-55 전용 `NSError` 인스턴스를 생성한다.
///
/// - Parameters:
///   - message: 사용자에게 노출할 현지화된 오류 설명 문자열.
/// - Returns: `kSC55ErrorDomain` 오류 객체.
static NSError *createSC55Error(NSString *message) {

	NSString *safeMessage = (message != nil) ? message : @"SC-55 error";
	return [NSError errorWithDomain:kSC55ErrorDomain
							   code:1
						   userInfo:@{ NSLocalizedDescriptionKey: safeMessage }];
}

/// 허용 크기 목록을 사람이 읽을 수 있는 바이트 표기 문자열로 포맷한다.
///
/// - Parameters:
///   - requirement: ROM 파일 요구 크기 정의.
/// - Returns: `"32768"` 또는 `"262144 / 524288"` 형식 문자열.
static NSString *formatAllowedSizes(const NP2SC55RomRequirement *requirement) {

	NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:requirement->allowedCount];
	for (size_t index = 0; index < requirement->allowedCount; index++) {
		[parts addObject:[NSString stringWithFormat:@"%zu", requirement->allowedSizes[index]]];
	}
	return [parts componentsJoinedByString:@" / "];
}

/// 바이트 배열이 전부 `0x00` 또는 `0xFF`로 채워진 빈/손상 ROM이 아닌지 확인한다.
///
/// - Parameters:
///   - romData: 검사할 ROM 데이터.
/// - Returns: 유효한 비공백 데이터가 포함되어 있으면 `YES`, 아니면 `NO`.
static BOOL hasNonBlankRomBytes(NSData *romData) {

	const uint8_t *bytes = (const uint8_t *)romData.bytes;
	NSUInteger length = romData.length;
	for (NSUInteger index = 0; index < length; index++) {
		uint8_t value = bytes[index];
		if ((value != 0x00) && (value != 0xff)) {
			return YES;
		}
	}
	return NO;
}


// ---- MIDI 링 버퍼와 실시간 렌더링

/// SC-55 재생 단계.
typedef NS_ENUM(int, NP2SC55State) {
	/// ROM 을 읽지 않았거나 정지했다.
	NP2SC55StateIdle = 0,
	/// 펌웨어 웜업까지 마쳤지만, 연주할 메시지가 없어 CPU 를 쓰지 않는다.
	NP2SC55StatePrepared,
	/// 오디오 엔진이 소리를 만들고 있다.
	NP2SC55StateRunning
};

static _Atomic(NP2SC55State) s_playState = NP2SC55StateIdle;

/// 에뮬레이션 스레드가 쓰고 오디오 콜백이 읽는 단일 생산자/단일 소비자 링 버퍼. 두 위치는 증가하기만 한다.
static uint8_t s_midiRing[NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES];
static atomic_uint s_midiWritePosition;
static atomic_uint s_midiReadPosition;

/// SC-55 코어와 `s_expectedSampleTime` 을 보호한다. 오디오 콜백은 기다리지 않고 `trylock` 만 쓴다.
static os_unfair_lock s_coreLock = OS_UNFAIR_LOCK_INIT;
/// 다음 콜백의 예상 시각. 음수이면 재생을 막 시작해 비교할 기준이 없다.
static double s_expectedSampleTime = -1.0;

static atomic_bool s_renderFailed;
static atomic_uint s_lateRenderCount;
static atomic_uint s_outputGapCount;
static atomic_ullong s_maxRenderNanoseconds;
static atomic_ullong s_maxRenderBudgetNanoseconds;

/// MIDI 바이트열을 링 버퍼에 넣는다. 에뮬레이션 스레드에서만 호출한다.
///
/// - Parameters:
///   - bytes: 넣을 바이트 배열.
///   - count: 바이트 길이.
/// - Returns: 자리가 모자라면 아무것도 넣지 않고 `NO`.
static BOOL enqueueMidiBytes(const uint8_t *bytes, size_t count) {

	unsigned int writePosition = atomic_load_explicit(&s_midiWritePosition, memory_order_relaxed);
	unsigned int readPosition = atomic_load_explicit(&s_midiReadPosition, memory_order_acquire);
	if (count > (NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES - (writePosition - readPosition))) {
		return NO;
	}
	for (size_t index = 0; index < count; index++) {
		s_midiRing[(writePosition + index) % NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES] = bytes[index];
	}
	atomic_store_explicit(&s_midiWritePosition, writePosition + (unsigned int)count, memory_order_release);
	return YES;
}

/// 대기 중인 MIDI 바이트를 SC-55 UART 로 보낸다. UART 가 가득 차면 나머지는 다음 콜백에서 보낸다.
///
/// - Note: `s_coreLock` 을 잡은 상태에서 호출한다.
static void flushMidiBytesLocked(void) {

	unsigned int writePosition = atomic_load_explicit(&s_midiWritePosition, memory_order_acquire);
	unsigned int readPosition = atomic_load_explicit(&s_midiReadPosition, memory_order_relaxed);
	while (readPosition != writePosition) {
		unsigned int offset = readPosition % NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES;
		unsigned int chunkLength = MIN(writePosition - readPosition, (unsigned int)NP2_SC55_MIDI_CHUNK_MAX_BYTES);
		chunkLength = MIN(chunkLength, NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES - offset);
		if (!NP2SC55_Send(s_midiRing + offset, chunkLength)) {
			break;
		}
		readPosition += chunkLength;
	}
	atomic_store_explicit(&s_midiReadPosition, readPosition, memory_order_release);
}

/// 오디오 콜백에서 SC-55 소리를 바로 만든다. 미리 쌓아 두는 버퍼가 없으므로 추가 지연도 없다.
///
/// - Parameters:
///   - timestamp: 출력 시각.
///   - frameCount: 만들 프레임 수.
///   - output: 채널별 64kHz `float` 출력 버퍼.
/// - Returns: 렌더링에 실패하면 `NO`. 이때 출력은 무음이다.
/// - Warning: 실시간 스레드에서 실행되므로 락 대기, 메모리 할당, Objective-C 호출을 하지 않는다.
static BOOL renderSc55Output(const AudioTimeStamp *timestamp, AVAudioFrameCount frameCount, AudioBufferList *output) {

	for (UInt32 index = 0; index < output->mNumberBuffers; index++) {
		memset(output->mBuffers[index].mData, 0, output->mBuffers[index].mDataByteSize);
	}
	if ((output->mNumberBuffers < NP2_SC55_AUDIO_CHANNEL_COUNT) || atomic_load(&s_renderFailed)) {
		return YES;
	}
	/* 워커가 ROM 교체나 리셋으로 코어를 쓰는 중이면 무음을 낸다 */
	if (!os_unfair_lock_trylock(&s_coreLock)) {
		return YES;
	}

	uint64_t startTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	if ((s_expectedSampleTime >= 0.0) && (timestamp->mSampleTime > (s_expectedSampleTime + 1.0))) {
		atomic_fetch_add_explicit(&s_outputGapCount, 1, memory_order_relaxed);
	}
	s_expectedSampleTime = timestamp->mSampleTime + frameCount;

	flushMidiBytesLocked();
	float *left = (float *)output->mBuffers[0].mData;
	float *right = (float *)output->mBuffers[1].mData;
	BOOL isRendered = YES;
	for (AVAudioFrameCount offset = 0; (offset < frameCount) && isRendered; ) {
		AVAudioFrameCount chunkFrames = MIN(frameCount - offset, (AVAudioFrameCount)NP2_SC55_RENDER_MAX_FRAMES);
		isRendered = NP2SC55_Render(left + offset, right + offset, chunkFrames) ? YES : NO;
		offset += chunkFrames;
	}
	os_unfair_lock_unlock(&s_coreLock);

	uint64_t renderTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - startTime;
	uint64_t budget = (uint64_t)frameCount * 1000000000ull / NP2_SC55_AUDIO_SAMPLE_RATE;
	if (renderTime > budget) {
		atomic_fetch_add_explicit(&s_lateRenderCount, 1, memory_order_relaxed);
	}
	if (renderTime > atomic_load_explicit(&s_maxRenderNanoseconds, memory_order_relaxed)) {
		atomic_store_explicit(&s_maxRenderNanoseconds, renderTime, memory_order_relaxed);
		atomic_store_explicit(&s_maxRenderBudgetNanoseconds, budget, memory_order_relaxed);
	}
	return isRendered;
}

static const uint8_t kGmResetMessage[] = { 0xf0, 0x7e, 0x7f, 0x09, 0x01, 0xf7 };

/// GM System On(`F0 7E 7F 09 01 F7`) 메시지인지 확인한다.
static BOOL isGmResetMessage(const uint8_t *bytes, size_t count) {

	return (count == sizeof(kGmResetMessage)) && (memcmp(bytes, kGmResetMessage, sizeof(kGmResetMessage)) == 0);
}

/// 준비만 된 음원을 켜야 하는 메시지인지 확인한다.
///
/// VM 리셋과 MIDI Panic 이 보내는 정리용 컨트롤 체인지는 꺼진 음원에 영향이 없으므로 제외한다.
///
/// - Parameters:
///   - bytes: 완성된 MIDI 메시지.
///   - count: 바이트 길이.
/// - Returns: 연주에 필요한 메시지이면 `YES`.
static BOOL startsSc55Playback(const uint8_t *bytes, size_t count) {

	if ((count == 0) || (bytes[0] >= 0xf8)) {
		return NO;
	}
	if (((bytes[0] & 0xf0) != 0xb0) || (count != 3)) {
		return YES;
	}
	switch (bytes[1]) {
		case 64:
			return (bytes[2] >= 64);

		case 120:
		case 121:
		case 123:
			return NO;

		default:
			return YES;
	}
}


// ---- SC-55 볼륨 패널 컨트롤러

/// 실시간 SC-55 출력 볼륨을 조절하는 모달리스 유틸리티 패널 컨트롤러.
@interface NP2SC55VolumePanelController : NSObject {
@private
	NSPanel		*_panel;
	NSSlider	*_volumeSlider;
	NSTextField	*_valueLabel;
}

/// 볼륨 조절 패널을 화면에 표시하고 현재 저장된 볼륨으로 슬라이더를 동기화한다.
- (void)showPanel;

/// 볼륨 패널이 생성되어 있으면 화면에서 숨긴다.
- (void)closePanel;

@end

@implementation NP2SC55VolumePanelController

/// 패널과 Auto Layout 기반 컨트롤들을 지연 생성한다.
- (void)ensurePanelBuilt {

	if (_panel != nil) {
		return;
	}

	NSWindowStyleMask styleMask = NSWindowStyleMaskTitled |
								  NSWindowStyleMaskClosable |
								  NSWindowStyleMaskUtilityWindow;
	NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0.0, 0.0, 340.0, 132.0)
												styleMask:styleMask
												  backing:NSBackingStoreBuffered
													defer:NO];
	panel.title = NSLocalizedString(@"sc55.volume.title", @"SC-55 Volume");
	panel.releasedWhenClosed = NO;
	panel.floatingPanel = YES;
	panel.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace |
							   NSWindowCollectionBehaviorFullScreenAuxiliary;

	NSTextField *descriptionLabel = macmodal_create_label(
		NSLocalizedString(@"sc55.volume.label", @"SC-55 Volume"),
		NSTextAlignmentLeft,
		nil);

	NSTextField *valueLabel = macmodal_create_label(
		@"100%",
		NSTextAlignmentRight,
		[NSFont monospacedDigitSystemFontOfSize:[NSFont systemFontSize] weight:NSFontWeightRegular]);
	[valueLabel.widthAnchor constraintGreaterThanOrEqualToConstant:48.0].active = YES;

	NSView *spacer = [[NSView alloc] initWithFrame:NSZeroRect];
	[spacer setContentHuggingPriority:1.0 forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSStackView *headerRow = macmodal_create_hstack(@[ descriptionLabel, spacer, valueLabel ], 8.0);

	NSSlider *slider = macmodal_create_slider(0.0, 100.0, 100.0, self, @selector(onVolumeSliderChanged:));
	[slider.widthAnchor constraintEqualToConstant:300.0].active = YES;
	[slider setAccessibilityLabel:NSLocalizedString(@"sc55.volume.accessibility", @"SC-55 volume (percent)")];

	NSTextField *hintLabel = macmodal_create_label(
		NSLocalizedString(@"sc55.volume.hint", @"0% mutes, 100% is full volume"),
		NSTextAlignmentLeft,
		[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]);
	hintLabel.textColor = [NSColor secondaryLabelColor];

	NSStackView *rootStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
	rootStack.orientation = NSUserInterfaceLayoutOrientationVertical;
	rootStack.alignment = NSLayoutAttributeLeading;
	rootStack.spacing = 10.0;
	rootStack.translatesAutoresizingMaskIntoConstraints = NO;
	[rootStack addArrangedSubview:headerRow];
	[rootStack addArrangedSubview:slider];
	[rootStack addArrangedSubview:hintLabel];
	[headerRow.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor].active = YES;
	[slider.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor].active = YES;

	NSView *contentView = panel.contentView;
	[contentView addSubview:rootStack];
	[NSLayoutConstraint activateConstraints:@[
		[rootStack.topAnchor constraintEqualToAnchor:contentView.topAnchor constant:16.0],
		[rootStack.leadingAnchor constraintEqualToAnchor:contentView.leadingAnchor constant:20.0],
		[rootStack.trailingAnchor constraintEqualToAnchor:contentView.trailingAnchor constant:-20.0],
		[rootStack.bottomAnchor constraintEqualToAnchor:contentView.bottomAnchor constant:-16.0]
	]];

	[panel layoutIfNeeded];
	[panel setContentSize:contentView.fittingSize];
	[panel center];

	_panel = panel;
	_volumeSlider = slider;
	_valueLabel = valueLabel;
}

/// 슬라이더 이동 시 즉시 출력 볼륨과 퍼센트 라벨을 갱신한다.
///
/// - Parameters:
///   - sender: 이벤트를 보낸 `NSSlider`.
- (void)onVolumeSliderChanged:(NSSlider *)sender {

	double percent = sender.doubleValue;
	macsc55_set_volume(percent / 100.0);
	[_valueLabel setStringValue:[NSString stringWithFormat:@"%.0f%%", percent]];
}

- (void)showPanel {

	[self ensurePanelBuilt];
	double percent = macsc55_get_volume() * 100.0;
	[_volumeSlider setDoubleValue:percent];
	[_valueLabel setStringValue:[NSString stringWithFormat:@"%.0f%%", percent]];
	[_panel makeKeyAndOrderFront:nil];
}

- (void)closePanel {

	if (_panel != nil) {
		[_panel orderOut:nil];
	}
}

@end


/// 최근 1초 동안 소리가 끊겼으면 콘솔에 기록한다.
///
/// - Note: `late` 는 계산이 제한 시간을 넘긴 횟수, `gaps` 는 출력 시각이 건너뛴 횟수(실제 끊김)이다.
static void logSc55Underrun(void) {

	unsigned int lateCount = atomic_exchange(&s_lateRenderCount, 0);
	unsigned int gapCount = atomic_exchange(&s_outputGapCount, 0);
	double maxRender = (double)atomic_exchange(&s_maxRenderNanoseconds, 0) / 1000000.0;
	double budget = (double)atomic_load(&s_maxRenderBudgetNanoseconds) / 1000000.0;
	if ((lateCount > 0) || (gapCount > 0)) {
		NSLog(@"np2kai: SC-55 underrun: late %u, gaps %u, max render %.1fms / %.1fms",
			  lateCount, gapCount, maxRender, budget);
	}
}


// ---- Nuked SC-55 오디오/워커 호스트 싱글턴

/// 단일 Nuked SC-55 코어 인스턴스와 64kHz `AVAudioEngine` 출력을 관리하는 클래스.
///
/// 엔진 제어와 ROM 적재는 `_workerQueue` 에서만 하고, 소리는 오디오 콜백(`renderSc55Output`)에서 만든다.
@interface NP2SC55Synthesizer : NSObject {
@private
	dispatch_queue_t		_workerQueue;
	AVAudioEngine			*_audioEngine;
	AVAudioSourceNode		*_sourceNode;
	id						_configurationObserver;
	dispatch_source_t		_underrunLogTimer;
	BOOL					_paused;
	BOOL					_hasHeldGmReset;
	atomic_uint_fast64_t	_configurationGeneration;
	void					(^_failureHandler)(NSString *message);
}

+ (instancetype)sharedInstance;

@property (nonatomic, copy) void (^failureHandler)(NSString *message);

- (BOOL)isRunning;
- (double)volume;
- (void)setVolume:(double)volume;
- (void)startWithRoms:(NSArray<NSData *> *)roms completion:(void (^)(NSError *error))completion;
- (void)stop;
- (void)reset;
- (void)setPaused:(BOOL)paused;
- (void)sendBytes:(const UINT8 *)bytes count:(size_t)count;
- (void)shutdown;

@end

@implementation NP2SC55Synthesizer

+ (instancetype)sharedInstance {

	static NP2SC55Synthesizer *s_sharedSynthesizer = nil;
	static dispatch_once_t onceToken;

	dispatch_once(&onceToken, ^{
		s_sharedSynthesizer = [[NP2SC55Synthesizer alloc] init];
	});
	return s_sharedSynthesizer;
}

- (instancetype)init {

	self = [super init];
	if (self) {
		dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(
			DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
		_workerQueue = dispatch_queue_create("djhan.np2kai.sc55", attributes);
		_audioEngine = [[AVAudioEngine alloc] init];
		atomic_init(&_configurationGeneration, 0);

		__weak NP2SC55Synthesizer *weakSelf = self;
		dispatch_queue_t workerQueue = _workerQueue;
		dispatch_block_t reportRenderFailure = ^{
			[weakSelf handleRenderFailureOnWorker];
		};
		AVAudioFormat *audioFormat =
			[[AVAudioFormat alloc] initStandardFormatWithSampleRate:(double)NP2_SC55_AUDIO_SAMPLE_RATE
														   channels:(AVAudioChannelCount)NP2_SC55_AUDIO_CHANNEL_COUNT];
		_sourceNode = [[AVAudioSourceNode alloc] initWithFormat:audioFormat
													renderBlock:^OSStatus(BOOL *isSilence,
																		  const AudioTimeStamp *timestamp,
																		  AVAudioFrameCount frameCount,
																		  AudioBufferList *output) {
			(void)isSilence;
			if ((!renderSc55Output(timestamp, frameCount, output)) && (!atomic_exchange(&s_renderFailed, true))) {
				/* 재생이 끝나는 오류이므로 실시간 스레드에서 한 번만 GCD 를 쓴다 */
				dispatch_async(workerQueue, reportRenderFailure);
			}
			return noErr;
		}];

		[_audioEngine attachNode:_sourceNode];
		NSError *connectError = nil;
		if (![_audioEngine connect:_sourceNode to:_audioEngine.mainMixerNode format:audioFormat error:&connectError]) {
			NSLog(@"np2kai: SC-55 AVAudioEngine connect failed: %@", connectError);
		}
		_audioEngine.mainMixerNode.outputVolume = (float)[self volume];

		_configurationObserver =
			[[NSNotificationCenter defaultCenter] addObserverForName:AVAudioEngineConfigurationChangeNotification
															  object:_audioEngine
															   queue:nil
														  usingBlock:^(NSNotification *notification) {
			(void)notification;
			NP2SC55Synthesizer *strongSelf = weakSelf;
			if (strongSelf == nil) {
				return;
			}
			dispatch_async(strongSelf->_workerQueue, ^{
				[strongSelf handleAudioConfigurationChangeOnWorker];
			});
		}];
	}
	return self;
}

- (void)dealloc {

	[self shutdown];
}

- (void)shutdown {

	if (_configurationObserver != nil) {
		[[NSNotificationCenter defaultCenter] removeObserver:_configurationObserver];
		_configurationObserver = nil;
	}
	[self stop];
}

/// 메시지를 받을 준비가 되었는지 여부. 준비만 되고 아직 소리를 만들지 않는 상태도 포함한다.
- (BOOL)isRunning {

	return (atomic_load(&s_playState) != NP2SC55StateIdle) ? YES : NO;
}

- (double)volume {

	id storedObject = [[NSUserDefaults standardUserDefaults] objectForKey:kSC55OutputVolumeKey];
	if (![storedObject isKindOfClass:[NSNumber class]]) {
		return 1.0;
	}
	double loaded = [(NSNumber *)storedObject doubleValue];
	if (!isfinite(loaded)) {
		return 1.0;
	}
	return fmin(1.0, fmax(0.0, loaded));
}

- (void)setVolume:(double)volume {

	if (!isfinite(volume)) {
		return;
	}
	double clamped = fmin(1.0, fmax(0.0, volume));
	[[NSUserDefaults standardUserDefaults] setDouble:clamped forKey:kSC55OutputVolumeKey];
	dispatch_async(_workerQueue, ^{
		self->_audioEngine.mainMixerNode.outputVolume = (float)clamped;
	});
}

/// 워커 큐 내부에서 오디오 출력을 멈추고 대기 중인 MIDI 를 비운다.
- (void)stopOnWorker {

	atomic_store(&s_playState, NP2SC55StateIdle);
	if (_underrunLogTimer != nil) {
		dispatch_source_cancel(_underrunLogTimer);
		_underrunLogTimer = nil;
	}
	[_audioEngine stop];
	os_unfair_lock_lock(&s_coreLock);
	atomic_store(&s_midiReadPosition, atomic_load(&s_midiWritePosition));
	os_unfair_lock_unlock(&s_coreLock);
}

/// 런타임 SC-55 치명적 오류 발생 시 엔진을 정지하고 메인 큐 핸들러로 오류를 보고한다.
///
/// - Parameters:
///   - message: 사용자에게 표시할 오류 메시지.
- (void)failOnWorkerWithMessage:(NSString *)message {

	[self stopOnWorker];
	void (^handler)(NSString *) = self.failureHandler;
	if (handler != nil) {
		dispatch_async(dispatch_get_main_queue(), ^{
			handler(message);
		});
	}
}

/// 오디오 콜백이 알린 렌더링 실패를 처리한다. 그 사이 정지했거나 새 ROM 으로 바꿨으면 무시한다.
- (void)handleRenderFailureOnWorker {

	if ((atomic_load(&s_playState) != NP2SC55StateRunning) || (!atomic_load(&s_renderFailed))) {
		return;
	}
	[self failOnWorkerWithMessage:NSLocalizedString(
		@"sc55.error.render_failed",
		@"SC-55 synthesis stopped unexpectedly. Please verify the ROM set.")];
}

/// 오디오 엔진을 켠다. 멈춰 있던 시간은 출력 공백으로 세지 않는다.
///
/// - Parameters:
///   - outError: 실패 시 오류 정보를 반환받을 포인터.
/// - Returns: 엔진이 켜졌으면 `YES`.
- (BOOL)startEngineOnWorker:(NSError **)outError {

	os_unfair_lock_lock(&s_coreLock);
	s_expectedSampleTime = -1.0;
	os_unfair_lock_unlock(&s_coreLock);
	return [_audioEngine startAndReturnError:outError];
}

/// 오디오 출력 장치 변경(`AVAudioEngineConfigurationChangeNotification`) 시 엔진을 재시작한다.
- (void)handleAudioConfigurationChangeOnWorker {

	if ((atomic_load(&s_playState) != NP2SC55StateRunning) || _paused || _audioEngine.isRunning) {
		return;
	}
	NSError *restartError = nil;
	if (![self startEngineOnWorker:&restartError]) {
		NSLog(@"np2kai: SC-55 AVAudioEngine restart failed: %@", restartError);
	}
}

/// 준비된 음원의 오디오 출력을 켠다. 연주할 첫 메시지를 받았을 때 호출된다.
- (void)activateOnWorker {

	/* 그 사이 정지했거나 리셋했거나, 이미 켰으면 무시한다 */
	if ((atomic_load(&s_playState) != NP2SC55StateRunning) || (_underrunLogTimer != nil)) {
		return;
	}
	NSError *engineError = nil;
	if ((!_paused) && (![self startEngineOnWorker:&engineError])) {
		[self failOnWorkerWithMessage:engineError.localizedDescription];
		return;
	}

	atomic_store(&s_lateRenderCount, 0);
	atomic_store(&s_outputGapCount, 0);
	atomic_store(&s_maxRenderNanoseconds, 0);
	_underrunLogTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _workerQueue);
	dispatch_source_set_timer(_underrunLogTimer,
							  dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
							  NSEC_PER_SEC,
							  NSEC_PER_SEC / 10);
	dispatch_source_set_event_handler(_underrunLogTimer, ^{
		logSc55Underrun();
	});
	dispatch_resume(_underrunLogTimer);
}

/// SC-55 v1.21 콜드 스타트 초기화 구간(에뮬레이션 4초)을 무음으로 선행 실행한다.
///
/// - Parameters:
///   - expectedConfigGeneration: 취소 여부를 판별할 구성 세대 번호 (`0`이면 취소 검사 생략).
///   - outError: 실패 시 오류 정보를 반환받을 포인터.
/// - Returns: 웜업 완료 시 `YES`, 실패 또는 취소 시 `NO`.
/// - Note: `s_coreLock` 을 잡은 상태에서 호출한다.
- (BOOL)warmUpFirmwareForConfigGeneration:(uint64_t)expectedConfigGeneration error:(NSError **)outError {

	float leftBuffer[NP2_SC55_WARMUP_BLOCK_FRAMES];
	float rightBuffer[NP2_SC55_WARMUP_BLOCK_FRAMES];

	for (NSUInteger step = 0; step < NP2_SC55_WARMUP_BLOCK_COUNT; step++) {
		if ((expectedConfigGeneration != 0) &&
			(atomic_load(&_configurationGeneration) != expectedConfigGeneration)) {
			return NO;
		}
		if (!NP2SC55_Render(leftBuffer, rightBuffer, NP2_SC55_WARMUP_BLOCK_FRAMES)) {
			if (outError != NULL) {
				*outError = createSC55Error(NSLocalizedString(
					@"sc55.error.startup_failed",
					@"Failed to boot SC-55 firmware. Please verify the ROM set."));
			}
			return NO;
		}
	}
	return YES;
}

/// ROM 을 적재하고 펌웨어를 웜업해 바로 연주할 수 있게 준비한다.
///
/// 오디오 출력은 연주할 메시지가 올 때 켜므로, MIDI 를 쓰지 않는 게임에서는 CPU 를 쓰지 않는다.
- (void)startWithRoms:(NSArray<NSData *> *)roms completion:(void (^)(NSError *error))completion {

	void (^finish)(NSError *) = ^(NSError *error) {
		if (completion != nil) {
			dispatch_async(dispatch_get_main_queue(), ^{
				completion(error);
			});
		}
	};
	if (roms.count < NELEMENTS(kRequiredSC55Roms)) {
		finish(createSC55Error(NSLocalizedString(
			@"sc55.error.load_failed",
			@"Failed to load SC-55 ROMs.")));
		return;
	}

	uint64_t expectedGeneration = atomic_fetch_add(&_configurationGeneration, 1) + 1;
	dispatch_async(_workerQueue, ^{
		if (atomic_load(&self->_configurationGeneration) != expectedGeneration) {
			return;
		}
		[self stopOnWorker];

		NSData *program1 = roms[0];
		NSData *program2 = roms[1];
		NSData *wave1 = roms[2];
		NSData *wave2 = roms[3];
		NSData *wave3 = roms[4];

		NSError *warmupError = nil;
		BOOL isWarmedUp = NO;
		os_unfair_lock_lock(&s_coreLock);
		BOOL isLoaded = NP2SC55_Load((const uint8_t *)program1.bytes, program1.length,
									 (const uint8_t *)program2.bytes, program2.length,
									 (const uint8_t *)wave1.bytes,
									 (const uint8_t *)wave2.bytes,
									 (const uint8_t *)wave3.bytes, wave1.length);
		if (isLoaded) {
			isWarmedUp = [self warmUpFirmwareForConfigGeneration:expectedGeneration error:&warmupError];
		}
		os_unfair_lock_unlock(&s_coreLock);

		if (!isLoaded) {
			finish(createSC55Error(NSLocalizedString(
				@"sc55.error.load_failed",
				@"Failed to load SC-55 ROMs.")));
			return;
		}
		if (!isWarmedUp) {
			if (warmupError != nil) {
				finish(warmupError);
			}
			return;
		}
		if (atomic_load(&self->_configurationGeneration) != expectedGeneration) {
			return;
		}
		atomic_store(&s_renderFailed, false);
		atomic_store(&s_playState, NP2SC55StatePrepared);
		finish(nil);
	});
}

- (void)stop {

	atomic_fetch_add(&_configurationGeneration, 1);
	atomic_store(&s_playState, NP2SC55StateIdle);
	dispatch_async(_workerQueue, ^{
		[self stopOnWorker];
	});
}

- (void)reset {

	dispatch_async(_workerQueue, ^{
		if (atomic_load(&s_playState) == NP2SC55StateIdle) {
			return;
		}
		[self stopOnWorker];

		NSError *warmupError = nil;
		os_unfair_lock_lock(&s_coreLock);
		NP2SC55_Reset();
		BOOL isWarmedUp = [self warmUpFirmwareForConfigGeneration:0 error:&warmupError];
		os_unfair_lock_unlock(&s_coreLock);
		if (!isWarmedUp) {
			[self failOnWorkerWithMessage:warmupError.localizedDescription];
			return;
		}
		atomic_store(&s_renderFailed, false);
		atomic_store(&s_playState, NP2SC55StatePrepared);
	});
}

- (void)setPaused:(BOOL)paused {

	dispatch_async(_workerQueue, ^{
		self->_paused = paused;
		if (atomic_load(&s_playState) != NP2SC55StateRunning) {
			return;
		}
		if (paused) {
			[self->_audioEngine pause];
			return;
		}
		NSError *resumeError = nil;
		if (![self startEngineOnWorker:&resumeError]) {
			NSLog(@"np2kai: SC-55 resume play failed: %@", resumeError);
		}
	});
}

/// 완성된 MIDI 메시지를 오디오 콜백에 넘기고, 꺼져 있으면 음원을 켠다. 에뮬레이션 스레드에서만 호출한다.
- (void)sendBytes:(const UINT8 *)bytes count:(size_t)count {

	NP2SC55State playState = atomic_load(&s_playState);
	if (playState == NP2SC55StateIdle) {
		return;
	}
	if (playState == NP2SC55StatePrepared) {
		if (isGmResetMessage(bytes, count)) {
			/* VM 리셋마다 오므로 켜지 않고, 실제로 연주할 때 먼저 보낸다 */
			_hasHeldGmReset = YES;
			return;
		}
		if (!startsSc55Playback(bytes, count)) {
			return;
		}
	}

	BOOL isQueued = YES;
	if (_hasHeldGmReset) {
		_hasHeldGmReset = NO;
		isQueued = enqueueMidiBytes(kGmResetMessage, sizeof(kGmResetMessage));
	}
	isQueued = isQueued && enqueueMidiBytes(bytes, count);
	if (!isQueued) {
		dispatch_async(_workerQueue, ^{
			if (atomic_load(&s_playState) == NP2SC55StateIdle) {
				return;
			}
			[self failOnWorkerWithMessage:NSLocalizedString(
				@"sc55.error.midi_overflow",
				@"SC-55 MIDI input buffer overflowed. Please reselect the MIDI output device.")];
		});
		return;
	}
	/* 켜지는 동안 오는 음 끄기 메시지를 거르지 않도록 바로 연주 상태로 바꾼다 */
	if ((playState == NP2SC55StatePrepared) &&
		atomic_compare_exchange_strong(&s_playState, &playState, NP2SC55StateRunning)) {
		dispatch_async(_workerQueue, ^{
			[self activateOnWorker];
		});
	}
}

@end


// ---- ROM 폴더 읽기, 검증 및 북마크 관리

static NP2SC55VolumePanelController *s_volumePanelController = nil;

/// 지정 폴더에서 SC-55 mk1 필수 ROM 5종을 읽고 크기·내용을 검증한다.
///
/// - Parameters:
///   - folderURL: ROM 파일들이 들어 있는 디렉터리 URL.
///   - outError: 검증 또는 I/O 실패 시 오류를 반환받을 포인터.
/// - Returns: 검증된 5개 `NSData` 배열 (`rom1`, `rom2`, `waverom1..3`), 실패 시 `nil`.
static NSArray<NSData *> *readValidatedRomsFromFolder(NSURL *folderURL, NSError **outError) {

	if (folderURL == nil) {
		if (outError != NULL) {
			*outError = createSC55Error(NSLocalizedString(
				@"sc55.error.select_folder",
				@"Please choose an SC-55 ROM folder."));
		}
		return nil;
	}

	BOOL accessed = [folderURL startAccessingSecurityScopedResource];
	NSMutableArray<NSData *> *romList = [NSMutableArray arrayWithCapacity:NELEMENTS(kRequiredSC55Roms)];

	for (size_t index = 0; index < NELEMENTS(kRequiredSC55Roms); index++) {
		const NP2SC55RomRequirement *requirement = &kRequiredSC55Roms[index];
		NSString *fileName = [NSString stringWithUTF8String:requirement->fileName];
		NSURL *fileURL = [folderURL URLByAppendingPathComponent:fileName isDirectory:NO];

		NSDictionary<NSURLResourceKey, id> *resourceValues =
			[fileURL resourceValuesForKeys:@[ NSURLIsRegularFileKey, NSURLFileSizeKey ] error:outError];
		if (resourceValues == nil) {
			if (accessed) {
				[folderURL stopAccessingSecurityScopedResource];
			}
			return nil;
		}

		BOOL isRegularFile = [resourceValues[NSURLIsRegularFileKey] boolValue];
		NSNumber *fileSizeNumber = resourceValues[NSURLFileSizeKey];
		size_t fileSize = (fileSizeNumber != nil) ? (size_t)[fileSizeNumber unsignedLongLongValue] : 0;

		BOOL sizeMatched = NO;
		size_t maxAllowedSize = 0;
		for (size_t sizeIndex = 0; sizeIndex < requirement->allowedCount; sizeIndex++) {
			size_t candidate = requirement->allowedSizes[sizeIndex];
			if (candidate > maxAllowedSize) {
				maxAllowedSize = candidate;
			}
			if (fileSize == candidate) {
				sizeMatched = YES;
			}
		}

		if ((!isRegularFile) || (fileSizeNumber == nil) || (!sizeMatched)) {
			if (outError != NULL) {
				NSString *sizeDescription = formatAllowedSizes(requirement);
				NSString *format = NSLocalizedString(
					@"sc55.error.invalid_size",
					@"%@: invalid ROM size (required: %@ bytes).");
				*outError = createSC55Error([NSString stringWithFormat:format, fileName, sizeDescription]);
			}
			if (accessed) {
				[folderURL stopAccessingSecurityScopedResource];
			}
			return nil;
		}

		NSFileHandle *fileHandle = [NSFileHandle fileHandleForReadingFromURL:fileURL error:outError];
		if (fileHandle == nil) {
			if (accessed) {
				[folderURL stopAccessingSecurityScopedResource];
			}
			return nil;
		}

		/* 메타데이터 검사 직후 파일이 커질 수 있으므로 허용 최대치 + 1바이트까지만 읽는다 */
		NSError *readError = nil;
		NSData *romData = [fileHandle readDataUpToLength:(NSUInteger)(maxAllowedSize + 1) error:&readError];
		[fileHandle closeAndReturnError:nil];

		if (romData == nil) {
			if (outError != NULL) {
				*outError = (readError != nil) ? readError : createSC55Error(NSLocalizedString(
					@"sc55.error.load_failed",
					@"Failed to load SC-55 ROMs."));
			}
			if (accessed) {
				[folderURL stopAccessingSecurityScopedResource];
			}
			return nil;
		}

		BOOL readSizeValid = NO;
		for (size_t sizeIndex = 0; sizeIndex < requirement->allowedCount; sizeIndex++) {
			if (romData.length == requirement->allowedSizes[sizeIndex]) {
				readSizeValid = YES;
				break;
			}
		}

		if ((!readSizeValid) || (!hasNonBlankRomBytes(romData))) {
			if (outError != NULL) {
				NSString *format = NSLocalizedString(
					@"sc55.error.empty_rom",
					@"%@: empty or invalid ROM file.");
				*outError = createSC55Error([NSString stringWithFormat:format, fileName]);
			}
			if (accessed) {
				[folderURL stopAccessingSecurityScopedResource];
			}
			return nil;
		}

		[romList addObject:romData];
	}

	if (accessed) {
		[folderURL stopAccessingSecurityScopedResource];
	}
	return romList;
}

/// `NSUserDefaults`에 저장된 SC-55 ROM 폴더 북마크를 URL로 복원한다.
///
/// - Parameters:
///   - outError: 북마크가 없거나 해석에 실패한 경우 오류를 반환받을 포인터.
/// - Returns: 복원된 폴더 `NSURL`, 실패 시 `nil`.
static NSURL *resolveSavedRomFolderURL(NSError **outError) {

	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	NSData *bookmarkData = [defaults dataForKey:kSC55RomBookmarkKey];
	if (bookmarkData == nil) {
		if (outError != NULL) {
			*outError = createSC55Error(NSLocalizedString(
				@"sc55.error.select_folder",
				@"Please choose an SC-55 ROM folder."));
		}
		return nil;
	}

	id scopedValue = [defaults objectForKey:kSC55RomBookmarkScopedKey];
	BOOL isScoped = [scopedValue isKindOfClass:[NSNumber class]] ? [(NSNumber *)scopedValue boolValue] : YES;
	NSURLBookmarkResolutionOptions options = isScoped ? NSURLBookmarkResolutionWithSecurityScope : 0;
	BOOL isStale = NO;

	return [NSURL URLByResolvingBookmarkData:bookmarkData
									 options:options
							   relativeToURL:nil
						 bookmarkDataIsStale:&isStale
									   error:outError];
}


// ---- 공개 API 구현

void macsc55_initialize(void) {

	(void)[NP2SC55Synthesizer sharedInstance];
}

void macsc55_deinitialize(void) {

	macsc55_close_volume_panel();
	s_volumePanelController = nil;
	[[NP2SC55Synthesizer sharedInstance] shutdown];
}

BOOL macsc55_has_saved_rom_folder(void) {

	return ([[NSUserDefaults standardUserDefaults] dataForKey:kSC55RomBookmarkKey] != nil) ? TRUE : FALSE;
}

BOOL macsc55_is_running(void) {

	return [[NP2SC55Synthesizer sharedInstance] isRunning] ? TRUE : FALSE;
}

void macsc55_stop(void) {

	[[NP2SC55Synthesizer sharedInstance] stop];
}

void macsc55_reset(void) {

	[[NP2SC55Synthesizer sharedInstance] reset];
}

void macsc55_set_paused(BOOL paused) {

	[[NP2SC55Synthesizer sharedInstance] setPaused:(paused ? YES : NO)];
}

void macsc55_send_bytes(const UINT8 *bytes, size_t count) {

	if ((bytes == NULL) || (count == 0)) {
		return;
	}
	[[NP2SC55Synthesizer sharedInstance] sendBytes:bytes count:count];
}

double macsc55_get_volume(void) {

	return [[NP2SC55Synthesizer sharedInstance] volume];
}

void macsc55_set_volume(double volume) {

	[[NP2SC55Synthesizer sharedInstance] setVolume:volume];
}

void macsc55_show_volume_panel(void) {

	mousemng_setcapture(FALSE);
	@autoreleasepool {
		if (s_volumePanelController == nil) {
			s_volumePanelController = [[NP2SC55VolumePanelController alloc] init];
		}
		[s_volumePanelController showPanel];
	}
}

void macsc55_close_volume_panel(void) {

	if (s_volumePanelController != nil) {
		[s_volumePanelController closePanel];
	}
}

void macsc55_set_failure_handler(void (^handler)(NSString *message)) {

	[NP2SC55Synthesizer sharedInstance].failureHandler = handler;
}

void macsc55_configure_folder(NSURL *folderURL, void (^completion)(NSError *error)) {

	if (folderURL == nil) {
		NSError *error = createSC55Error(NSLocalizedString(
			@"sc55.error.select_folder",
			@"Please choose an SC-55 ROM folder."));
		if (completion != nil) {
			dispatch_async(dispatch_get_main_queue(), ^{
				completion(error);
			});
		}
		return;
	}

	NSError *romError = nil;
	NSArray<NSData *> *roms = readValidatedRomsFromFolder(folderURL, &romError);
	if (roms == nil) {
		if (completion != nil) {
			dispatch_async(dispatch_get_main_queue(), ^{
				completion(romError);
			});
		}
		return;
	}

	BOOL accessed = [folderURL startAccessingSecurityScopedResource];
	NSError *bookmarkError = nil;
	BOOL isScopedBookmark = YES;
	NSData *bookmarkData = [folderURL bookmarkDataWithOptions:(NSURLBookmarkCreationWithSecurityScope |
															   NSURLBookmarkCreationSecurityScopeAllowOnlyReadAccess)
							   includingResourceValuesForKeys:nil
												relativeToURL:nil
														error:&bookmarkError];
	if (bookmarkData == nil) {
		/* 비샌드박스 개발 빌드에서는 minimal bookmark로 폴백해 경로 선택만 기억한다 */
		bookmarkError = nil;
		isScopedBookmark = NO;
		bookmarkData = [folderURL bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
						   includingResourceValuesForKeys:nil
											relativeToURL:nil
													error:&bookmarkError];
	}
	if (accessed) {
		[folderURL stopAccessingSecurityScopedResource];
	}

	if (bookmarkData == nil) {
		if (completion != nil) {
			dispatch_async(dispatch_get_main_queue(), ^{
				completion(bookmarkError);
			});
		}
		return;
	}

	[[NP2SC55Synthesizer sharedInstance] startWithRoms:roms completion:^(NSError *startError) {
		if (startError == nil) {
			NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
			[defaults setObject:bookmarkData forKey:kSC55RomBookmarkKey];
			[defaults setBool:isScopedBookmark forKey:kSC55RomBookmarkScopedKey];
		}
		if (completion != nil) {
			completion(startError);
		}
	}];
}

void macsc55_restore_and_start(void (^completion)(NSError *error)) {

	NSError *resolveError = nil;
	NSURL *folderURL = resolveSavedRomFolderURL(&resolveError);
	if (folderURL == nil) {
		if (completion != nil) {
			dispatch_async(dispatch_get_main_queue(), ^{
				completion(resolveError);
			});
		}
		return;
	}
	macsc55_configure_folder(folderURL, completion);
}

NSURL *macsc55_run_rom_folder_panel(void) {

	if (!macmodal_enter()) {
		return nil;
	}

	NSURL *selectedURL = nil;
	@autoreleasepool {
		NSOpenPanel *openPanel = [NSOpenPanel openPanel];
		openPanel.title = NSLocalizedString(@"sc55.rom_panel.title", @"Choose SC-55 ROM Folder");
		/* 패널은 문구를 줄바꿈하지 않아 가장 긴 줄이 최소 너비가 된다 */
		openPanel.message = NSLocalizedString(
			@"sc55.rom_panel.message",
			@"Select a folder containing original SC-55 mk1 ROMs (mkII is not supported).\nsc55_rom1.bin, sc55_rom2.bin,\nsc55_waverom1.bin - sc55_waverom3.bin");
		openPanel.canChooseDirectories = YES;
		openPanel.canChooseFiles = NO;
		openPanel.allowsMultipleSelection = NO;
		openPanel.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace |
									   NSWindowCollectionBehaviorFullScreenAuxiliary;

		NSURL *savedURL = resolveSavedRomFolderURL(nil);
		if (savedURL != nil) {
			openPanel.directoryURL = savedURL;
		}

		if ([openPanel runModal] == NSModalResponseOK) {
			selectedURL = openPanel.URL;
		}
	}

	macmodal_leave(FALSE);
	return selectedURL;
}

void macsc55_show_error_alert(NSString *message) {

	BOOL enteredModal = macmodal_enter();
	@autoreleasepool {
		NSAlert *alert = [[NSAlert alloc] init];
		alert.alertStyle = NSAlertStyleWarning;
		alert.messageText = NSLocalizedString(@"sc55.alert.title", @"SC-55 Internal MIDI");
		alert.informativeText = (message != nil) ? message : @"";
		alert.window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace |
										  NSWindowCollectionBehaviorFullScreenAuxiliary;
		[alert runModal];
	}
	if (enteredModal) {
		macmodal_leave(FALSE);
	}
}
