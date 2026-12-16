/**
 * @file	macmidi.m
 * @brief	macOS CoreMIDI, Apple 내장 DLS 신디사이저 및 Nuked SC-55 기반 MIDI 출력 백엔드 구현
 */

#include "compiler.h"
#import <CoreMIDI/CoreMIDI.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>
#include <stdlib.h>
#include "commng.h"
#include <generic/cmver.h>
#include <generic/keydisp.h>
#include "np2.h"
#include "sysmng.h"
#include "macmidi.h"
#import "macsc55.h"

extern COMMNG cm_mpu98;
#if defined(SUPPORT_SMPU98)
extern COMMNG cm_smpu98[2];
#endif

static const UINT8 EXCV_GMRESET[] = {
	0xf0, 0x7e, 0x7f, 0x09, 0x01, 0xf7
};

enum {
	MIDI_SYSEX_BUFFER_SIZE	= 4096,

	MIDI_EXCLUSIVE			= 0xf0,
	MIDI_TIMECODE			= 0xf1,
	MIDI_SONGPOS			= 0xf2,
	MIDI_SONGSELECT			= 0xf3,
	MIDI_CABLESELECT		= 0xf5,
	MIDI_TUNEREQUEST		= 0xf6,
	MIDI_EOX				= 0xf7,
	MIDI_TIMING				= 0xf8,
	MIDI_START				= 0xfa,
	MIDI_CONTINUE			= 0xfb,
	MIDI_STOP				= 0xfc,
	MIDI_ACTIVESENSE		= 0xfe,
	MIDI_SYSTEMRESET		= 0xff,

	MIDICTRL_READY			= 0,
	MIDICTRL_2BYTES,
	MIDICTRL_3BYTES,
	MIDICTRL_EXCLUSIVE,
	MIDICTRL_TIMECODE,
	MIDICTRL_SYSTEM
};

typedef struct {
	UINT8	prog;
	UINT8	press;
	UINT16	bend;
	UINT8	ctrl[28];
} _MIDICH, *MIDICH;

typedef struct {
	void	*backendRef;
	UINT	midictrl;
	UINT	midisyscnt;
	UINT	mpos;
	UINT8	midilast;
	_MIDICH	mch[16];
	UINT8	buffer[MIDI_SYSEX_BUFFER_SIZE];
} _MACMIDI, *MACMIDI;

static const UINT8 midictrltbl[] = {
	0, 1, 5, 7, 10, 11, 64,
	65, 66, 67, 84, 91, 93,
	94,						/* SC-88 */
	71, 72, 73, 74			/* XG */
};

static UINT8			s_midiCtrlIndex[128];
static MIDIClientRef	s_midiClient = 0;
static MIDIPortRef		s_midiOutputPort = 0;
static atomic_bool		s_midiTopologyChanged = false;

static BOOL				s_hasPendingSelection = FALSE;
static UINT8			s_pendingMidiMode = NP2_MIDI_OFF;
static char				s_pendingMidiOut[128] = "";

@class NP2MacMidiBackend;
/// 공유 Apple DLS Synth 백엔드. 리셋·스테이트 로드 시 불필요한 재생성을 피한다.
static NP2MacMidiBackend *s_sharedDlsBackend = nil;
/// 공유 Nuked SC-55 백엔드. 리셋·스테이트 로드 시 불필요한 ROM 재로드 및 웜업을 피한다.
static NP2MacMidiBackend *s_sharedSc55Backend = nil;
static BOOL s_isSc55Restoring = FALSE;

/// Apple DLS Synth (`AVAudioEngine`) 또는 CoreMIDI 출력 엔드포인트 상태를 보유하는 객체.
@interface NP2MacMidiBackend : NSObject
@property (nonatomic, assign) UINT8 mode;
@property (nonatomic, assign) MIDIEndpointRef destinationEndpoint;
@property (nonatomic, strong) AVAudioEngine *audioEngine;
@property (nonatomic, strong) AVAudioUnitMIDIInstrument *dlsSynth;
@property (nonatomic, strong) id configurationObserver;
@end

@implementation NP2MacMidiBackend

/// 오디오 그래프와 장치 구성 변경 옵저버를 안전하게 해제한다.
- (void)shutdown {

	if (_configurationObserver != nil) {
		[[NSNotificationCenter defaultCenter] removeObserver:_configurationObserver];
		_configurationObserver = nil;
	}
	if (_audioEngine != nil) {
		if (_audioEngine.isRunning) {
			[_audioEngine stop];
		}
		if (_dlsSynth != nil) {
			[_audioEngine detachNode:_dlsSynth];
		}
	}
	_dlsSynth = nil;
	_audioEngine = nil;
	_destinationEndpoint = 0;
}

- (void)dealloc {

	[self shutdown];
}

@end


// ---- CoreMIDI / Apple DLS 백엔드 관리

/// 공용 CoreMIDI 클라이언트와 출력 포트를 초기화한다.
///
/// - Returns: 출력 포트를 사용할 수 있으면 `TRUE`, 실패 시 `FALSE`.
static BOOL ensureCoreMidiClient(void) {

	if (s_midiClient == 0) {
		OSStatus status = MIDIClientCreateWithBlock(CFSTR("Neko Project II kai"),
													&s_midiClient,
													^(const MIDINotification *message) {
			if ((message != NULL) &&
				((message->messageID == kMIDIMsgSetupChanged) ||
				 (message->messageID == kMIDIMsgObjectRemoved) ||
				 (message->messageID == kMIDIMsgPropertyChanged))) {
				atomic_store(&s_midiTopologyChanged, true);
			}
		});
		if (status != noErr) {
			s_midiClient = 0;
			return FALSE;
		}
	}
	if (s_midiOutputPort == 0) {
		OSStatus status = MIDIOutputPortCreate(s_midiClient,
											   CFSTR("MPU-PC98II Out"),
											   &s_midiOutputPort);
		if (status != noErr) {
			s_midiOutputPort = 0;
			return FALSE;
		}
	}
	return TRUE;
}

/// CoreMIDI 엔드포인트 및 상위 엔티티/장치가 온라인 상태인지 확인한다.
///
/// - Parameters:
///   - endpoint: 상태를 검사할 `MIDIEndpointRef`.
/// - Returns: 온라인이면 `TRUE`, 오프라인이거나 무효하면 `FALSE`.
static BOOL isEndpointOnline(MIDIEndpointRef endpoint) {

	SInt32			isOffline = 0;
	MIDIEntityRef	entity = 0;
	MIDIDeviceRef	device = 0;

	if (endpoint == 0) {
		return FALSE;
	}
	if ((MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyOffline, &isOffline) == noErr) && (isOffline != 0)) {
		return FALSE;
	}
	if ((MIDIEndpointGetEntity(endpoint, &entity) == noErr) && (entity != 0)) {
		isOffline = 0;
		if ((MIDIObjectGetIntegerProperty(entity, kMIDIPropertyOffline, &isOffline) == noErr) && (isOffline != 0)) {
			return FALSE;
		}
		if ((MIDIEntityGetDevice(entity, &device) == noErr) && (device != 0)) {
			isOffline = 0;
			if ((MIDIObjectGetIntegerProperty(device, kMIDIPropertyOffline, &isOffline) == noErr) && (isOffline != 0)) {
				return FALSE;
			}
		}
	}
	return TRUE;
}

/// CoreMIDI 엔드포인트의 표시 이름을 UTF-8 `NSString` 으로 반환한다.
///
/// - Parameters:
///   - endpoint: 이름을 조회할 `MIDIEndpointRef`.
/// - Returns: 표시 이름 문자열. 조회 실패 시 `nil`.
static NSString *copyEndpointDisplayName(MIDIEndpointRef endpoint) {

	CFStringRef	propertyName = NULL;
	OSStatus	status;

	if (endpoint == 0) {
		return nil;
	}
	status = MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &propertyName);
	if ((status != noErr) || (propertyName == NULL)) {
		propertyName = NULL;
		status = MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &propertyName);
	}
	if ((status != noErr) || (propertyName == NULL)) {
		return nil;
	}
	NSString *displayName = CFBridgingRelease(propertyName);
	return (displayName.length > 0) ? displayName : nil;
}

/// 지정한 표시 이름과 일치하는 온라인 CoreMIDI destination 엔드포인트를 찾는다.
///
/// - Parameters:
///   - targetName: 찾을 출력 장치의 UTF-8 표시 이름.
/// - Returns: 일치하는 온라인 `MIDIEndpointRef`, 없으면 `0`.
static MIDIEndpointRef findDestinationByName(const char *targetName) {

	ItemCount	count;
	NSString	*desiredName;

	if ((targetName == NULL) || (targetName[0] == '\0')) {
		return 0;
	}
	desiredName = [NSString stringWithUTF8String:targetName];
	if (desiredName.length == 0) {
		return 0;
	}

	count = MIDIGetNumberOfDestinations();
	for (ItemCount index = 0; index < count; index++) {
		MIDIEndpointRef endpoint = MIDIGetDestination(index);
		if (!isEndpointOnline(endpoint)) {
			continue;
		}
		NSString *endpointName = copyEndpointDisplayName(endpoint);
		if ((endpointName != nil) && [endpointName isEqualToString:desiredName]) {
			return endpoint;
		}
	}
	return 0;
}

/// Apple 내장 `kAudioUnitSubType_DLSSynth` 백엔드를 생성하고 `AVAudioEngine` 을 시작한다.
///
/// - Returns: 초기화된 `NP2MacMidiBackend`, 실패 시 `nil`.
static NP2MacMidiBackend *createAppleDlsBackend(void) {

	AudioComponentDescription componentDescription = {
		.componentType = kAudioUnitType_MusicDevice,
		.componentSubType = kAudioUnitSubType_DLSSynth,
		.componentManufacturer = kAudioUnitManufacturer_Apple,
		.componentFlags = 0,
		.componentFlagsMask = 0
	};
	AVAudioUnitMIDIInstrument *synth =
		[[AVAudioUnitMIDIInstrument alloc] initWithAudioComponentDescription:componentDescription];
	if (synth == nil) {
		return nil;
	}

	AVAudioEngine *engine = [[AVAudioEngine alloc] init];
	[engine attachNode:synth];

	NSError *error = nil;
	if (![engine connect:synth to:engine.mainMixerNode format:nil error:&error]) {
		[engine detachNode:synth];
		return nil;
	}
	if (![engine startAndReturnError:&error]) {
		[engine detachNode:synth];
		return nil;
	}

	NP2MacMidiBackend *backend = [[NP2MacMidiBackend alloc] init];
	backend.mode = NP2_MIDI_APPLE_DLS;
	backend.audioEngine = engine;
	backend.dlsSynth = synth;

	__weak NP2MacMidiBackend *weakBackend = backend;
	backend.configurationObserver =
		[[NSNotificationCenter defaultCenter] addObserverForName:AVAudioEngineConfigurationChangeNotification
														  object:engine
														   queue:[NSOperationQueue mainQueue]
													  usingBlock:^(NSNotification *notification) {
			(void)notification;
			AVAudioEngine *audioEngine = weakBackend.audioEngine;
			if ((audioEngine != nil) && (!audioEngine.isRunning)) {
				NSError *restartError = nil;
				if (![audioEngine startAndReturnError:&restartError]) {
					NSLog(@"np2kai: Apple DLS Synth restart failed: %@", restartError);
				}
			}
		}];
	return backend;
}

/// 공유 Apple DLS Synth 백엔드를 반환한다 (미생성 시 초기화).
///
/// - Returns: 공유 `NP2MacMidiBackend`, 실패 시 `nil`.
static NP2MacMidiBackend *acquireSharedDlsBackend(void) {

	if (s_sharedDlsBackend == nil) {
		s_sharedDlsBackend = createAppleDlsBackend();
	}
	return s_sharedDlsBackend;
}

/// 공유 Apple DLS Synth 백엔드를 정지하고 해제한다.
static void releaseSharedDlsBackend(void) {

	if (s_sharedDlsBackend != nil) {
		[s_sharedDlsBackend shutdown];
		s_sharedDlsBackend = nil;
	}
}

/// 공유 Nuked SC-55 백엔드를 반환한다 (미생성 시 초기화하고 저장된 ROM이 있으면 자동 시작한다).
///
/// - Returns: 공유 SC-55 `NP2MacMidiBackend`.
static NP2MacMidiBackend *acquireSharedSc55Backend(void) {

	if (s_sharedSc55Backend == nil) {
		NP2MacMidiBackend *backend = [[NP2MacMidiBackend alloc] init];
		backend.mode = NP2_MIDI_SC55;
		s_sharedSc55Backend = backend;
	}
	if ((!macsc55_is_running()) && (!s_isSc55Restoring) && macsc55_has_saved_rom_folder()) {
		s_isSc55Restoring = TRUE;
		macsc55_restore_and_start(^(NSError *error) {
			s_isSc55Restoring = FALSE;
			if ((error != nil) && (np2oscfg.MIDIMODE == NP2_MIDI_SC55)) {
				macsc55_show_error_alert(error.localizedDescription);
			}
		});
	}
	return s_sharedSc55Backend;
}

/// 공유 Nuked SC-55 백엔드를 정지하고 해제한다.
static void releaseSharedSc55Backend(void) {

	s_isSc55Restoring = FALSE;
	macsc55_close_volume_panel();
	macsc55_stop();
	s_sharedSc55Backend = nil;
}

/// 지정한 장치 이름에 연결된 CoreMIDI 백엔드를 생성한다.
///
/// - Parameters:
///   - deviceName: CoreMIDI 출력 장치 표시 이름.
/// - Returns: 초기화된 `NP2MacMidiBackend`, 실패 시 `nil`.
static NP2MacMidiBackend *createCoreMidiBackend(const char *deviceName) {

	MIDIEndpointRef destination;
	NP2MacMidiBackend *backend;

	if (!ensureCoreMidiClient()) {
		return nil;
	}
	destination = findDestinationByName(deviceName);
	if (destination == 0) {
		return nil;
	}
	backend = [[NP2MacMidiBackend alloc] init];
	backend.mode = NP2_MIDI_COREMIDI;
	backend.destinationEndpoint = destination;
	return backend;
}


// ---- MIDI 전송 및 패닉

/// `MIDIEventList` 를 CoreMIDI 출력 포트로 전송하고, 실패 시 토폴로지 재확인을 예약한다.
///
/// - Parameters:
///   - backend: 대상 CoreMIDI 백엔드.
///   - eventList: 전송할 `MIDIEventList`.
static void sendCoreMidiEventList(NP2MacMidiBackend *backend, const MIDIEventList *eventList) {

	if (MIDISendEventList(s_midiOutputPort, backend.destinationEndpoint, eventList) != noErr) {
		atomic_store(&s_midiTopologyChanged, true);
	}
}

/// 채널 보이스 MIDI 메시지를 활성 백엔드로 전송한다.
///
/// - Parameters:
///   - backend: 대상 MIDI 백엔드.
///   - status: MIDI 상태 바이트 (`0x80`..`0xEF`).
///   - data1: 첫 번째 데이터 바이트.
///   - data2: 두 번째 데이터 바이트 (`0xC0`/`0xD0` 에서는 무시됨).
static void sendShortMessage(NP2MacMidiBackend *backend, UINT8 status, UINT8 data1, UINT8 data2) {

	BOOL	isTwoBytes;

	if (backend == nil) {
		return;
	}
	isTwoBytes = ((status & 0xe0) == 0xc0);
	if (backend.mode == NP2_MIDI_APPLE_DLS) {
		if (isTwoBytes) {
			[backend.dlsSynth sendMIDIEvent:status data1:data1];
		} else {
			[backend.dlsSynth sendMIDIEvent:status data1:data1 data2:data2];
		}
	} else if (backend.mode == NP2_MIDI_SC55) {
		UINT8 messageBytes[3] = { status, data1, data2 };
		macsc55_send_bytes(messageBytes, isTwoBytes ? 2u : 3u);
	} else if ((backend.mode == NP2_MIDI_COREMIDI) &&
			   (backend.destinationEndpoint != 0) &&
			   (s_midiOutputPort != 0)) {
		MIDIMessage_32 word = MIDI1UPChannelVoiceMessage(0,
														 (UInt8)((status >> 4) & 0x0f),
														 (UInt8)(status & 0x0f),
														 data1,
														 isTwoBytes ? 0 : data2);
		MIDIEventList eventList;
		MIDIEventPacket *packet = MIDIEventListInit(&eventList, kMIDIProtocol_1_0);
		packet = MIDIEventListAdd(&eventList, sizeof(eventList), packet, 0, 1, &word);
		if (packet != NULL) {
			sendCoreMidiEventList(backend, &eventList);
		}
	}
}

/// SysEx 메시지를 UMP SysEx7 패킷(`MIDISendEventList`)으로 분할해 CoreMIDI 로 전송한다.
///
/// - Parameters:
///   - backend: 대상 CoreMIDI 백엔드.
///   - bytes: SysEx 바이트 배열.
///   - length: 바이트 길이.
static void sendCoreMidiSysEx(NP2MacMidiBackend *backend, const UINT8 *bytes, UINT length) {

	UInt32			listStorage[256];
	MIDIEventList	*eventList = (MIDIEventList *)listStorage;
	MIDIEventPacket	*packet;
	const UINT8		*payload = bytes;
	UINT			payloadLength = length;
	UINT			offset = 0;

	if ((payloadLength > 0) && (payload[0] == MIDI_EXCLUSIVE)) {
		payload++;
		payloadLength--;
	}
	if ((payloadLength > 0) && (payload[payloadLength - 1] == MIDI_EOX)) {
		payloadLength--;
	}

	packet = MIDIEventListInit(eventList, kMIDIProtocol_1_0);
	do {
		UINT			chunkLength = MIN(payloadLength - offset, (UINT)kMIDI1UPMaxSysexSize);
		BOOL			isFirst = (offset == 0);
		BOOL			isLast = ((offset + chunkLength) >= payloadLength);
		UInt8			sysexStatus;
		MIDIMessage_64	message;
		UInt32			words[2];
		MIDIEventPacket	*nextPacket;

		if (isFirst) {
			sysexStatus = isLast ? kMIDISysExStatusComplete : kMIDISysExStatusStart;
		} else {
			sysexStatus = isLast ? kMIDISysExStatusEnd : kMIDISysExStatusContinue;
		}
		message = MIDI1UPSysExArray(0, sysexStatus, payload + offset, payload + offset + chunkLength);
		words[0] = message.word0;
		words[1] = message.word1;
		nextPacket = MIDIEventListAdd(eventList, sizeof(listStorage), packet, 0, 2, words);
		if (nextPacket == NULL) {
			sendCoreMidiEventList(backend, eventList);
			packet = MIDIEventListInit(eventList, kMIDIProtocol_1_0);
			nextPacket = MIDIEventListAdd(eventList, sizeof(listStorage), packet, 0, 2, words);
			if (nextPacket == NULL) {
				return;
			}
		}
		packet = nextPacket;
		offset += chunkLength;
	} while (offset < payloadLength);
	sendCoreMidiEventList(backend, eventList);
}

/// 완성된 SysEx 메시지(`0xF0`..`0xF7`)를 활성 백엔드로 전송한다.
///
/// - Parameters:
///   - backend: 대상 MIDI 백엔드.
///   - bytes: SysEx 바이트 배열.
///   - length: 바이트 길이.
static void sendSysExMessage(NP2MacMidiBackend *backend, const UINT8 *bytes, UINT length) {

	if ((backend == nil) || (bytes == NULL) || (length == 0)) {
		return;
	}
	if (backend.mode == NP2_MIDI_APPLE_DLS) {
		@autoreleasepool {
			NSData *sysexData = [NSData dataWithBytes:bytes length:length];
			[backend.dlsSynth sendMIDISysExEvent:sysexData];
		}
	} else if (backend.mode == NP2_MIDI_SC55) {
		macsc55_send_bytes(bytes, (size_t)length);
	} else if ((backend.mode == NP2_MIDI_COREMIDI) &&
			   (backend.destinationEndpoint != 0) &&
			   (s_midiOutputPort != 0)) {
		sendCoreMidiSysEx(backend, bytes, length);
	}
}

/// 전 16 MIDI 채널에 All Sound Off 및 All Notes Off 를 전송해 잔류음을 정지한다.
///
/// - Parameters:
///   - backend: 대상 MIDI 백엔드.
static void sendAllChannelsOff(NP2MacMidiBackend *backend) {

	if (backend == nil) {
		return;
	}
	for (UINT8 channel = 0; channel < 16; channel++) {
		UINT8 work[3];
		work[0] = (UINT8)(0xb0 + channel);
		work[1] = 0x78;
		work[2] = 0x00;
		sendShortMessage(backend, work[0], work[1], work[2]);

		work[1] = 0x7b;
		keydisp_midi(work);
		sendShortMessage(backend, work[0], work[1], work[2]);
	}
}

/// MIDI Panic(GM Reset SysEx + All Channels Off + Reset All Controllers)을 전송한다.
///
/// - Parameters:
///   - midi: 대상 `MACMIDI` 핸들.
static void midireset(MACMIDI midi) {

	NP2MacMidiBackend *backend = (__bridge NP2MacMidiBackend *)midi->backendRef;
	if (backend == nil) {
		return;
	}
	sendSysExMessage(backend, EXCV_GMRESET, sizeof(EXCV_GMRESET));
	sendAllChannelsOff(backend);
	for (UINT8 channel = 0; channel < 16; channel++) {
		sendShortMessage(backend, (UINT8)(0xb0 + channel), 0x79, 0x00);
	}
}

/// 복원된 16채널 상태(`mch`)를 현재 MIDI 출력 백엔드로 재전송한다.
///
/// - Parameters:
///   - midi: 복원할 채널 상태를 보유한 `MACMIDI` 핸들.
static void midisetparam(MACMIDI midi) {

	NP2MacMidiBackend	*backend = (__bridge NP2MacMidiBackend *)midi->backendRef;
	MIDICH				mch;

	if (backend == nil) {
		return;
	}
	mch = midi->mch;
	for (UINT8 channel = 0; channel < 16; channel++, mch++) {
		if (mch->press != 0xff) {
			sendShortMessage(backend, (UINT8)(0xd0 + channel), (UINT8)(mch->press & 0x7f), 0);
		}
		if (mch->bend != 0xffff) {
			sendShortMessage(backend,
							 (UINT8)(0xe0 + channel),
							 (UINT8)(mch->bend & 0x7f),
							 (UINT8)((mch->bend >> 8) & 0x7f));
		}
		for (UINT index = 0; index < NELEMENTS(midictrltbl); index++) {
			if (mch->ctrl[index + 1] != 0xff) {
				sendShortMessage(backend,
								 (UINT8)(0xb0 + channel),
								 midictrltbl[index],
								 (UINT8)(mch->ctrl[index + 1] & 0x7f));
			}
		}
		if (mch->prog != 0xff) {
			sendShortMessage(backend, (UINT8)(0xc0 + channel), (UINT8)(mch->prog & 0x7f), 0);
		}
	}
}


// ---- `COMMNG` 콜백 구현 (`sdl/commng.h`)

static UINT midiread(COMMNG self, UINT8 *data) {

	(void)self;
	(void)data;
	return 0;
}

static UINT midiwrite(COMMNG self, UINT8 data) {

	MACMIDI midi = (MACMIDI)(self + 1);
	NP2MacMidiBackend *backend = (__bridge NP2MacMidiBackend *)midi->backendRef;

	switch (data) {
		case MIDI_TIMING:
		case MIDI_START:
		case MIDI_CONTINUE:
		case MIDI_STOP:
		case MIDI_ACTIVESENSE:
		case MIDI_SYSTEMRESET:
			return 1;
	}

	if ((midi->midictrl == MIDICTRL_EXCLUSIVE) && (data & 0x80) && (data != MIDI_EOX)) {
		midi->midictrl = MIDICTRL_READY;
	}

	if (midi->midictrl == MIDICTRL_READY) {
		if (data & 0x80) {
			midi->mpos = 0;
			switch (data & 0xf0) {
				case 0xc0:
				case 0xd0:
					midi->midictrl = MIDICTRL_2BYTES;
					midi->midilast = data;
					break;

				case 0x80:
				case 0x90:
				case 0xa0:
				case 0xb0:
				case 0xe0:
					midi->midictrl = MIDICTRL_3BYTES;
					midi->midilast = data;
					break;

				default:
					/* SysEx 및 System Common 메시지는 Running Status 를 취소한다 */
					midi->midilast = 0;
					switch (data) {
						case MIDI_EXCLUSIVE:
							midi->midictrl = MIDICTRL_EXCLUSIVE;
							break;

						case MIDI_TIMECODE:
							midi->midictrl = MIDICTRL_TIMECODE;
							break;

						case MIDI_SONGPOS:
							midi->midictrl = MIDICTRL_SYSTEM;
							midi->midisyscnt = 3;
							break;

						case MIDI_SONGSELECT:
							midi->midictrl = MIDICTRL_SYSTEM;
							midi->midisyscnt = 2;
							break;

						case MIDI_CABLESELECT:
							midi->midictrl = MIDICTRL_SYSTEM;
							midi->midisyscnt = 1;
							break;

						default:
							return 1;
					}
					break;
			}
		} else {
			if ((midi->midilast & 0x80) == 0) {
				return 1;
			}
			UINT8 runningCmd = midi->midilast & 0xf0;
			midi->buffer[0] = midi->midilast;
			midi->mpos = 1;
			midi->midictrl = ((runningCmd == 0xc0) || (runningCmd == 0xd0)) ? MIDICTRL_2BYTES : MIDICTRL_3BYTES;
		}
	}

	if (midi->mpos < MIDI_SYSEX_BUFFER_SIZE) {
		midi->buffer[midi->mpos] = data;
		midi->mpos++;
	}

	switch (midi->midictrl) {
		case MIDICTRL_2BYTES:
			if (midi->mpos >= 2) {
				midi->buffer[1] &= 0x7f;
				MIDICH mch = midi->mch + (midi->buffer[0] & 0x0f);
				switch (midi->buffer[0] & 0xf0) {
					case 0xc0:
						mch->prog = midi->buffer[1];
						break;

					case 0xd0:
						mch->press = midi->buffer[1];
						break;
				}
				keydisp_midi(midi->buffer);
				sendShortMessage(backend, midi->buffer[0], midi->buffer[1], 0);
				midi->midictrl = MIDICTRL_READY;
				return 2;
			}
			break;

		case MIDICTRL_3BYTES:
			if (midi->mpos >= 3) {
				midi->buffer[1] &= 0x7f;
				midi->buffer[2] &= 0x7f;
				MIDICH mch = midi->mch + (midi->buffer[0] & 0x0f);
				switch (midi->buffer[0] & 0xf0) {
					case 0xb0:
						if (midi->buffer[1] == 123) {
							mch->press = 0;
							mch->bend = 0x4000;
							mch->ctrl[1 + 1] = 0;
							mch->ctrl[5 + 1] = 127;
							mch->ctrl[6 + 1] = 0;
							mch->ctrl[7 + 1] = 0;
							mch->ctrl[8 + 1] = 0;
							mch->ctrl[9 + 1] = 0;
						} else {
							mch->ctrl[s_midiCtrlIndex[midi->buffer[1]]] = midi->buffer[2];
						}
						break;

					case 0xe0:
						mch->bend = LOADINTELWORD(midi->buffer + 1);
						break;
				}
				keydisp_midi(midi->buffer);
				sendShortMessage(backend, midi->buffer[0], midi->buffer[1], midi->buffer[2]);
				midi->midictrl = MIDICTRL_READY;
				return 3;
			}
			break;

		case MIDICTRL_EXCLUSIVE:
			/* 4KB 를 초과한 SysEx 는 EOX 까지 소비한 뒤 안전하게 폐기한다 */
			if (data == MIDI_EOX) {
				midi->midictrl = MIDICTRL_READY;
				if (midi->buffer[midi->mpos - 1] != MIDI_EOX) {
					return 1;
				}
				sendSysExMessage(backend, midi->buffer, midi->mpos);
				return midi->mpos;
			}
			break;

		case MIDICTRL_TIMECODE:
			if (midi->mpos >= 2) {
				if ((data == 0x7e) || (data == 0x7f)) {
					midi->midictrl = MIDICTRL_EXCLUSIVE;
				} else {
					midi->midictrl = MIDICTRL_READY;
					return 2;
				}
			}
			break;

		case MIDICTRL_SYSTEM:
			if (midi->mpos >= midi->midisyscnt) {
				midi->midictrl = MIDICTRL_READY;
				return midi->midisyscnt;
			}
			break;
	}
	return 0;
}

static UINT midiwriteretry(COMMNG self) {

	(void)self;
	return 1;
}

static void midibeginblock(COMMNG self) {

	(void)self;
}

static void midiendblock(COMMNG self) {

	(void)self;
}

static UINT midilastwritesuccess(COMMNG self) {

	(void)self;
	return 1;
}

static UINT8 midigetstat(COMMNG self) {

	(void)self;
	return 0x00;
}

static INTPTR midimsg(COMMNG self, UINT msg, INTPTR param) {

	MACMIDI	midi = (MACMIDI)(self + 1);
	COMFLAG	flag;

	switch (msg) {
		case COMMSG_MIDIRESET:
			midireset(midi);
			return 1;

		case COMMSG_SETFLAG:
			flag = (COMFLAG)param;
			if ((flag != NULL) &&
				(flag->size == sizeof(_COMFLAG) + sizeof(midi->mch)) &&
				(flag->sig == COMSIG_MIDI)) {
				CopyMemory(midi->mch, flag + 1, sizeof(midi->mch));
				midisetparam(midi);
				return 1;
			}
			break;

		case COMMSG_GETFLAG:
			flag = (COMFLAG)_MALLOC(sizeof(_COMFLAG) + sizeof(midi->mch), "MIDI FLAG");
			if (flag != NULL) {
				flag->size = sizeof(_COMFLAG) + sizeof(midi->mch);
				flag->sig = COMSIG_MIDI;
				flag->ver = 0;
				flag->param = 0;
				CopyMemory(flag + 1, midi->mch, sizeof(midi->mch));
				return (INTPTR)flag;
			}
			break;
	}
	return 0;
}

static void midirelease(COMMNG self) {

	MACMIDI midi = (MACMIDI)(self + 1);
	@autoreleasepool {
		if (midi->backendRef != NULL) {
			NP2MacMidiBackend *backend = (NP2MacMidiBackend *)CFBridgingRelease(midi->backendRef);
			midi->backendRef = NULL;
			sendAllChannelsOff(backend);
			if ((backend != s_sharedDlsBackend) && (backend != s_sharedSc55Backend)) {
				[backend shutdown];
			}
		}
	}
	_MFREE(self);
}

/// 지정한 `COMMNG` 포트 슬롯을 현재 `np2oscfg` MIDI 설정에 맞게 안전하게 재연결한다.
///
/// - Parameters:
///   - portPtr: 교체할 `COMMNG` 변수 포인터 (`&cm_mpu98` 등).
///   - deviceType: `COMCREATE_MPU98II` 또는 `COMCREATE_SMPU98_A`.
static void reconnectMidiPort(COMMNG *portPtr, UINT deviceType) {

	if ((portPtr == NULL) || (*portPtr == NULL)) {
		return;
	}
	COMFLAG savedFlag = (COMFLAG)(*portPtr)->msg(*portPtr, COMMSG_GETFLAG, 0);
	commng_destroy(*portPtr);
	*portPtr = NULL;

	if (np2oscfg.MIDIMODE != NP2_MIDI_OFF) {
		*portPtr = commng_create(deviceType, FALSE);
		if ((savedFlag != NULL) && (*portPtr != NULL) && ((*portPtr)->connect == COMCONNECT_MIDI)) {
			(*portPtr)->msg(*portPtr, COMMSG_SETFLAG, (INTPTR)savedFlag);
		}
	}
	if (savedFlag != NULL) {
		_MFREE(savedFlag);
	}
}


// ---- 공개 API

void macmidi_initialize(void) {

	ZeroMemory(s_midiCtrlIndex, sizeof(s_midiCtrlIndex));
	for (UINT index = 0; index < NELEMENTS(midictrltbl); index++) {
		s_midiCtrlIndex[midictrltbl[index]] = (UINT8)(index + 1);
	}
	s_midiCtrlIndex[32] = 1;
	ensureCoreMidiClient();
	macsc55_initialize();
	macsc55_set_failure_handler(^(NSString *message) {
		if (np2oscfg.MIDIMODE == NP2_MIDI_SC55) {
			macmidi_stage_selection(NP2_MIDI_OFF, "");
			macmidi_apply_pending();
			sysmng_update(SYS_UPDATEOSCFG);
		}
		macsc55_show_error_alert(message);
	});
}

void macmidi_deinitialize(void) {

	releaseSharedSc55Backend();
	macsc55_deinitialize();
	releaseSharedDlsBackend();
	if (s_midiOutputPort != 0) {
		MIDIPortDispose(s_midiOutputPort);
		s_midiOutputPort = 0;
	}
	if (s_midiClient != 0) {
		MIDIClientDispose(s_midiClient);
		s_midiClient = 0;
	}
}

COMMNG macmidi_create(void) {

	if (np2oscfg.MIDIMODE == NP2_MIDI_OFF) {
		return NULL;
	}

	NP2MacMidiBackend *backend = nil;
	@autoreleasepool {
		if (np2oscfg.MIDIMODE == NP2_MIDI_APPLE_DLS) {
			backend = acquireSharedDlsBackend();
		} else if (np2oscfg.MIDIMODE == NP2_MIDI_SC55) {
			backend = acquireSharedSc55Backend();
		} else if (np2oscfg.MIDIMODE == NP2_MIDI_COREMIDI) {
			backend = createCoreMidiBackend(np2oscfg.MIDIOUT);
			if (backend == nil) {
				np2oscfg.MIDIMODE = NP2_MIDI_OFF;
				np2oscfg.MIDIOUT[0] = '\0';
				sysmng_update(SYS_UPDATEOSCFG);
			}
		}
		if (backend == nil) {
			return NULL;
		}

		COMMNG ret = (COMMNG)_MALLOC(sizeof(_COMMNG) + sizeof(_MACMIDI), "MACMIDI");
		if (ret == NULL) {
			if ((backend != s_sharedDlsBackend) && (backend != s_sharedSc55Backend)) {
				[backend shutdown];
			}
			return NULL;
		}

		ret->connect = COMCONNECT_MIDI;
		ret->read = midiread;
		ret->write = midiwrite;
		ret->writeretry = midiwriteretry;
		ret->beginblocktranster = midibeginblock;
		ret->endblocktranster = midiendblock;
		ret->lastwritesuccess = midilastwritesuccess;
		ret->getstat = midigetstat;
		ret->msg = midimsg;
		ret->release = midirelease;
		ret->lastdata = 0;
		ret->lastdatafail = 0;
		ret->lastdatatime = 0;

		MACMIDI midi = (MACMIDI)(ret + 1);
		ZeroMemory(midi, sizeof(_MACMIDI));
		midi->backendRef = (void *)CFBridgingRetain(backend);
		midi->midictrl = MIDICTRL_READY;
		midi->midilast = 0x80;
		FillMemory(midi->mch, sizeof(midi->mch), 0xff);
		return ret;
	}
}

void macmidi_stage_selection(UINT8 midiMode, const char *deviceName) {

	s_pendingMidiMode = midiMode;
	if (deviceName != NULL) {
		milstr_ncpy(s_pendingMidiOut, deviceName, sizeof(s_pendingMidiOut));
	} else {
		s_pendingMidiOut[0] = '\0';
	}
	s_hasPendingSelection = TRUE;
}

void macmidi_apply_pending(void) {

	if (!s_hasPendingSelection) {
		return;
	}
	np2oscfg.MIDIMODE = s_pendingMidiMode;
	milstr_ncpy(np2oscfg.MIDIOUT, s_pendingMidiOut, sizeof(np2oscfg.MIDIOUT));
	s_hasPendingSelection = FALSE;

	reconnectMidiPort(&cm_mpu98, COMCREATE_MPU98II);
#if defined(SUPPORT_SMPU98)
	reconnectMidiPort(&cm_smpu98[0], COMCREATE_SMPU98_A);
#endif
	if (np2oscfg.MIDIMODE != NP2_MIDI_APPLE_DLS) {
		releaseSharedDlsBackend();
	}
	if (np2oscfg.MIDIMODE != NP2_MIDI_SC55) {
		releaseSharedSc55Backend();
	}
}

BOOL macmidi_consume_disconnect(void) {

	if (!atomic_exchange(&s_midiTopologyChanged, false)) {
		return FALSE;
	}
	if (np2oscfg.MIDIMODE != NP2_MIDI_COREMIDI) {
		return FALSE;
	}
	@autoreleasepool {
		MIDIEndpointRef endpoint = findDestinationByName(np2oscfg.MIDIOUT);
		if (endpoint == 0) {
			macmidi_stage_selection(NP2_MIDI_OFF, "");
			return TRUE;
		}
		COMMNG activeMidi = NULL;
		if ((cm_mpu98 != NULL) && (cm_mpu98->release == midirelease)) {
			activeMidi = cm_mpu98;
		}
#if defined(SUPPORT_SMPU98)
		else if ((cm_smpu98[0] != NULL) && (cm_smpu98[0]->release == midirelease)) {
			activeMidi = cm_smpu98[0];
		}
#endif
		if (activeMidi != NULL) {
			MACMIDI midi = (MACMIDI)(activeMidi + 1);
			NP2MacMidiBackend *backend = (__bridge NP2MacMidiBackend *)midi->backendRef;
			if ((backend != nil) && (backend.destinationEndpoint != endpoint)) {
				macmidi_stage_selection(NP2_MIDI_COREMIDI, np2oscfg.MIDIOUT);
				return TRUE;
			}
		}
	}
	return FALSE;
}

NSArray<NSString *> *macmidi_copy_destination_names(void) {

	NSMutableArray<NSString *> *names = [NSMutableArray array];
	ItemCount count = MIDIGetNumberOfDestinations();

	for (ItemCount index = 0; index < count; index++) {
		MIDIEndpointRef endpoint = MIDIGetDestination(index);
		if (!isEndpointOnline(endpoint)) {
			continue;
		}
		NSString *displayName = copyEndpointDisplayName(endpoint);
		if (displayName != nil) {
			[names addObject:displayName];
		}
	}
	return names;
}
