/**
 * @file	macsc55.m
 * @brief	Nuked SC-55 소프트웨어 신디사이저 호스트, ROM 검증/북마크 영속화 및 볼륨 패널 구현
 */

#include "compiler.h"
#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>
#include <math.h>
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
	NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES	= 65536,
	NP2_SC55_MIDI_CHUNK_MAX_BYTES		= 1024,
	NP2_SC55_MIDI_COMPACT_THRESHOLD		= 256,
	NP2_SC55_AUDIO_SAMPLE_RATE			= 64000,
	NP2_SC55_AUDIO_CHANNEL_COUNT		= 2,
	NP2_SC55_AUDIO_FRAMES_PER_BUFFER	= 512,
	NP2_SC55_AUDIO_BUFFER_COUNT			= 3,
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


// ---- MIDI 이벤트 FIFO 큐

/// 데드라인과 MIDI 바이트 페이로드를 보관하는 단일 큐 엔트리.
@interface NP2SC55MIDIEvent : NSObject
@property (nonatomic, strong, readonly) NSData *data;
@property (nonatomic, assign, readonly) NSTimeInterval deadline;

- (instancetype)initWithData:(NSData *)data deadline:(NSTimeInterval)deadline;
@end

@implementation NP2SC55MIDIEvent

- (instancetype)initWithData:(NSData *)data deadline:(NSTimeInterval)deadline {

	self = [super init];
	if (self) {
		_data = data;
		_deadline = deadline;
	}
	return self;
}

@end

/// 모노토닉 데드라인 정렬과 UART 백프레셔 분할 전송을 보장하는 MIDI FIFO 큐.
@interface NP2SC55MIDIEventQueue : NSObject {
@private
	NSMutableArray<NP2SC55MIDIEvent *>	*_events;
	NSUInteger							_headIndex;
	NSUInteger							_byteOffset;
	NSUInteger							_pendingBytes;
}

/// 큐에 MIDI 바이트열을 삽입한다.
- (BOOL)enqueueData:(NSData *)data deadline:(NSTimeInterval)deadline;

/// 지정 시각까지 도달한 이벤트를 SC-55 UART로 순차 전송한다.
- (void)flushDueBy:(NSTimeInterval)now;

/// 대기 중인 모든 MIDI 이벤트를 비운다.
- (void)removeAll;

@end

@implementation NP2SC55MIDIEventQueue

- (instancetype)init {

	self = [super init];
	if (self) {
		_events = [NSMutableArray array];
		_headIndex = 0;
		_byteOffset = 0;
		_pendingBytes = 0;
	}
	return self;
}

- (BOOL)enqueueData:(NSData *)data deadline:(NSTimeInterval)deadline {

	if ((!isfinite(deadline)) || (data == nil)) {
		return NO;
	}
	NSUInteger byteCount = data.length;
	if (byteCount > (NP2_SC55_MIDI_QUEUE_CAPACITY_BYTES - _pendingBytes)) {
		return NO;
	}
	if (byteCount == 0) {
		return YES;
	}
	NSTimeInterval orderedDeadline = (_events.count > 0)
		? fmax(deadline, _events.lastObject.deadline)
		: deadline;
	NP2SC55MIDIEvent *event = [[NP2SC55MIDIEvent alloc] initWithData:data deadline:orderedDeadline];
	[_events addObject:event];
	_pendingBytes += byteCount;
	return YES;
}

- (void)flushDueBy:(NSTimeInterval)now {

	while ((_headIndex < _events.count) && (_events[_headIndex].deadline <= now)) {
		NP2SC55MIDIEvent *event = _events[_headIndex];
		NSUInteger totalLength = event.data.length;
		NSUInteger remaining = totalLength - _byteOffset;
		NSUInteger chunkLength = MIN((NSUInteger)NP2_SC55_MIDI_CHUNK_MAX_BYTES, remaining);
		const uint8_t *chunkPointer = (const uint8_t *)event.data.bytes + _byteOffset;

		if (!NP2SC55_Send(chunkPointer, chunkLength)) {
			break;
		}
		_pendingBytes -= chunkLength;
		_byteOffset += chunkLength;
		if (_byteOffset >= totalLength) {
			_headIndex++;
			_byteOffset = 0;
		}
	}

	if ((_headIndex > 0) && ((_headIndex == _events.count) || (_headIndex >= NP2_SC55_MIDI_COMPACT_THRESHOLD))) {
		[_events removeObjectsInRange:NSMakeRange(0, _headIndex)];
		_headIndex = 0;
	}
}

- (void)removeAll {

	[_events removeAllObjects];
	_headIndex = 0;
	_byteOffset = 0;
	_pendingBytes = 0;
}

@end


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


// ---- Nuked SC-55 오디오/워커 호스트 싱글턴

/// 단일 Nuked SC-55 코어 인스턴스와 64kHz `AVAudioEngine` 출력을 직렬 관리하는 클래스.
@interface NP2SC55Synthesizer : NSObject {
@private
	dispatch_queue_t					_workerQueue;
	AVAudioEngine						*_audioEngine;
	AVAudioPlayerNode					*_playerNode;
	AVAudioFormat						*_audioFormat;
	NSMutableArray<AVAudioPCMBuffer *>	*_audioBuffers;
	NP2SC55MIDIEventQueue				*_pendingMIDI;
	id									_configurationObserver;
	NSUInteger							_bufferGeneration;
	BOOL								_running;
	BOOL								_paused;
	atomic_bool							_runningAtomic;
	atomic_uint_fast64_t				_configurationGeneration;
	void								(^_failureHandler)(NSString *message);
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
- (void)sendData:(NSData *)data;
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
		_playerNode = [[AVAudioPlayerNode alloc] init];
		_audioFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:(double)NP2_SC55_AUDIO_SAMPLE_RATE
																	  channels:(AVAudioChannelCount)NP2_SC55_AUDIO_CHANNEL_COUNT];
		_audioBuffers = [NSMutableArray arrayWithCapacity:NP2_SC55_AUDIO_BUFFER_COUNT];
		_pendingMIDI = [[NP2SC55MIDIEventQueue alloc] init];
		_bufferGeneration = 0;
		_running = NO;
		_paused = NO;
		atomic_init(&_runningAtomic, false);
		atomic_init(&_configurationGeneration, 0);

		[_audioEngine attachNode:_playerNode];
		NSError *connectError = nil;
		if (![_audioEngine connect:_playerNode to:_audioEngine.mainMixerNode format:_audioFormat error:&connectError]) {
			NSLog(@"np2kai: SC-55 AVAudioEngine connect failed: %@", connectError);
		}
		_audioEngine.mainMixerNode.outputVolume = (float)[self volume];

		__weak NP2SC55Synthesizer *weakSelf = self;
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

- (BOOL)isRunning {

	return atomic_load(&_runningAtomic) ? YES : NO;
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

/// 워커 큐 내부에서 SC-55 오디오 엔진과 대기열을 즉시 정지한다.
- (void)stopOnWorker {

	_bufferGeneration++;
	_running = NO;
	_paused = NO;
	atomic_store(&_runningAtomic, false);
	[_playerNode stop];
	[_audioEngine stop];
	[_pendingMIDI removeAll];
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

/// 오디오 출력 장치 변경(`AVAudioEngineConfigurationChangeNotification`) 시 엔진과 버퍼를 재시작한다.
- (void)handleAudioConfigurationChangeOnWorker {

	if (!_running) {
		return;
	}
	if (!_audioEngine.isRunning) {
		NSError *restartError = nil;
		if (![_audioEngine startAndReturnError:&restartError]) {
			NSLog(@"np2kai: SC-55 AVAudioEngine restart failed: %@", restartError);
			return;
		}
	}
	_bufferGeneration++;
	[_playerNode stop];
	for (AVAudioPCMBuffer *buffer in _audioBuffers) {
		[self scheduleBuffer:buffer generation:_bufferGeneration];
	}
	if (!_paused && _running) {
		NSError *playError = nil;
		if (![_playerNode playAndReturnError:&playError]) {
			NSLog(@"np2kai: SC-55 AVAudioPlayerNode play failed: %@", playError);
		}
	}
}

/// SC-55 v1.21 콜드 스타트 초기화 구간(에뮬레이션 4초)을 무음으로 선행 실행한다.
///
/// - Parameters:
///   - expectedConfigGeneration: 취소 여부를 판별할 구성 세대 번호 (`0`이면 취소 검사 생략).
///   - outError: 실패 시 오류 정보를 반환받을 포인터.
/// - Returns: 웜업 완료 시 `YES`, 실패 또는 취소 시 `NO`.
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

/// 지정한 `AVAudioPCMBuffer`에 512프레임(8ms) 오디오를 렌더링해 재생 노드에 예약한다.
///
/// - Parameters:
///   - buffer: 재사용할 PCM 오디오 버퍼.
///   - generation: 정지/리셋 후 구버퍼 콜백을 무시하기 위한 세대 번호.
- (void)scheduleBuffer:(AVAudioPCMBuffer *)buffer generation:(NSUInteger)generation {

	if ((!_running) || (_bufferGeneration != generation)) {
		return;
	}
	float *const *channels = buffer.floatChannelData;
	if (channels == NULL) {
		return;
	}

	[_pendingMIDI flushDueBy:[NSProcessInfo processInfo].systemUptime];
	if (!NP2SC55_Render(channels[0], channels[1], (size_t)NP2_SC55_AUDIO_FRAMES_PER_BUFFER)) {
		[self failOnWorkerWithMessage:NSLocalizedString(
			@"sc55.error.render_failed",
			@"SC-55 synthesis stopped unexpectedly. Please verify the ROM set.")];
		return;
	}

	buffer.frameLength = (AVAudioFrameCount)NP2_SC55_AUDIO_FRAMES_PER_BUFFER;
	__weak NP2SC55Synthesizer *weakSelf = self;
	[_playerNode scheduleBuffer:buffer
		 completionCallbackType:AVAudioPlayerNodeCompletionDataConsumed
			  completionHandler:^(AVAudioPlayerNodeCompletionCallbackType callbackType) {
		(void)callbackType;
		NP2SC55Synthesizer *strongSelf = weakSelf;
		if (strongSelf == nil) {
			return;
		}
		dispatch_async(strongSelf->_workerQueue, ^{
			[strongSelf scheduleBuffer:buffer generation:generation];
		});
	}];
}

- (void)startWithRoms:(NSArray<NSData *> *)roms completion:(void (^)(NSError *error))completion {

	if (roms.count < NELEMENTS(kRequiredSC55Roms)) {
		NSError *error = createSC55Error(NSLocalizedString(
			@"sc55.error.load_failed",
			@"Failed to load SC-55 ROMs."));
		if (completion != nil) {
			dispatch_async(dispatch_get_main_queue(), ^{
				completion(error);
			});
		}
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

		BOOL loaded = NP2SC55_Load((const uint8_t *)program1.bytes, program1.length,
								   (const uint8_t *)program2.bytes, program2.length,
								   (const uint8_t *)wave1.bytes,
								   (const uint8_t *)wave2.bytes,
								   (const uint8_t *)wave3.bytes, wave1.length);
		if (!loaded) {
			NSError *loadError = createSC55Error(NSLocalizedString(
				@"sc55.error.load_failed",
				@"Failed to load SC-55 ROMs."));
			if (completion != nil) {
				dispatch_async(dispatch_get_main_queue(), ^{
					completion(loadError);
				});
			}
			return;
		}

		NSError *warmupError = nil;
		if (![self warmUpFirmwareForConfigGeneration:expectedGeneration error:&warmupError]) {
			[self stopOnWorker];
			if ((warmupError != nil) && (completion != nil)) {
				dispatch_async(dispatch_get_main_queue(), ^{
					completion(warmupError);
				});
			}
			return;
		}

		if (self->_audioBuffers.count == 0) {
			for (NSUInteger index = 0; index < NP2_SC55_AUDIO_BUFFER_COUNT; index++) {
				AVAudioPCMBuffer *buffer =
					[[AVAudioPCMBuffer alloc] initWithPCMFormat:self->_audioFormat
												  frameCapacity:(AVAudioFrameCount)NP2_SC55_AUDIO_FRAMES_PER_BUFFER];
				if (buffer == nil) {
					[self stopOnWorker];
					NSError *bufferError = createSC55Error(NSLocalizedString(
						@"sc55.error.buffer_failed",
						@"Failed to allocate SC-55 audio buffers."));
					if (completion != nil) {
						dispatch_async(dispatch_get_main_queue(), ^{
							completion(bufferError);
						});
					}
					return;
				}
				[self->_audioBuffers addObject:buffer];
			}
		}

		NSError *engineError = nil;
		if (![self->_audioEngine startAndReturnError:&engineError]) {
			[self stopOnWorker];
			if (completion != nil) {
				dispatch_async(dispatch_get_main_queue(), ^{
					completion(engineError);
				});
			}
			return;
		}

		if (atomic_load(&self->_configurationGeneration) != expectedGeneration) {
			[self stopOnWorker];
			return;
		}

		self->_running = YES;
		self->_paused = NO;
		atomic_store(&self->_runningAtomic, true);

		for (AVAudioPCMBuffer *buffer in self->_audioBuffers) {
			[self scheduleBuffer:buffer generation:self->_bufferGeneration];
		}
		if (!self->_running) {
			NSError *initError = createSC55Error(NSLocalizedString(
				@"sc55.error.init_failed",
				@"Failed to initialize SC-55 synthesizer."));
			if (completion != nil) {
				dispatch_async(dispatch_get_main_queue(), ^{
					completion(initError);
				});
			}
			return;
		}
		NSError *playError = nil;
		if (![self->_playerNode playAndReturnError:&playError]) {
			[self stopOnWorker];
			if (completion != nil) {
				dispatch_async(dispatch_get_main_queue(), ^{
					completion(playError);
				});
			}
			return;
		}
		if (completion != nil) {
			dispatch_async(dispatch_get_main_queue(), ^{
				completion(nil);
			});
		}
	});
}

- (void)stop {

	atomic_fetch_add(&_configurationGeneration, 1);
	atomic_store(&_runningAtomic, false);
	dispatch_async(_workerQueue, ^{
		[self stopOnWorker];
	});
}

- (void)reset {

	dispatch_async(_workerQueue, ^{
		if (!self->_running) {
			return;
		}
		self->_bufferGeneration++;
		[self->_playerNode stop];
		[self->_pendingMIDI removeAll];
		NP2SC55_Reset();

		NSError *warmupError = nil;
		if (![self warmUpFirmwareForConfigGeneration:0 error:&warmupError]) {
			[self failOnWorkerWithMessage:warmupError.localizedDescription];
			return;
		}
		for (AVAudioPCMBuffer *buffer in self->_audioBuffers) {
			[self scheduleBuffer:buffer generation:self->_bufferGeneration];
		}
		if (!self->_paused && self->_running) {
			NSError *playError = nil;
			if (![self->_playerNode playAndReturnError:&playError]) {
				[self failOnWorkerWithMessage:playError.localizedDescription];
			}
		}
	});
}

- (void)setPaused:(BOOL)paused {

	dispatch_async(_workerQueue, ^{
		if (!self->_running) {
			return;
		}
		self->_paused = paused;
		if (paused) {
			[self->_playerNode pause];
		} else {
			NSError *playError = nil;
			if (![self->_playerNode playAndReturnError:&playError]) {
				NSLog(@"np2kai: SC-55 resume play failed: %@", playError);
			}
		}
	});
}

- (void)sendData:(NSData *)data {

	if ((data == nil) || (data.length == 0)) {
		return;
	}
	/* 워커 대기 지연이 데드라인에 전파되지 않도록 호출 시점의 단조 시각을 캡처한다 */
	NSTimeInterval deadline = [NSProcessInfo processInfo].systemUptime;
	dispatch_async(_workerQueue, ^{
		if (!self->_running) {
			return;
		}
		if (![self->_pendingMIDI enqueueData:data deadline:deadline]) {
			[self failOnWorkerWithMessage:NSLocalizedString(
				@"sc55.error.midi_overflow",
				@"SC-55 MIDI input buffer overflowed. Please reselect the MIDI output device.")];
		}
	});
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
	@autoreleasepool {
		NSData *packetData = [NSData dataWithBytes:bytes length:count];
		[[NP2SC55Synthesizer sharedInstance] sendData:packetData];
	}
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
		openPanel.message = NSLocalizedString(
			@"sc55.rom_panel.message",
			@"Select a folder containing original SC-55 mk1 ROMs: sc55_rom1.bin, sc55_rom2.bin, sc55_waverom1.bin - sc55_waverom3.bin (mkII is not supported).");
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
