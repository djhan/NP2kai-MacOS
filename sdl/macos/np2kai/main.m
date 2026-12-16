/**
 * @file	main.m
 * @brief	macOS 네이티브 `NSApplication` 엔트리 포인트 및 앱 수명주기 델리게이트
 */

#include "compiler.h"
#include "np2.h"
#include "dosio.h"
#include "soundmng.h"
#import "macsc55.h"
#include <pccore.h>
#include <io/iocore.h>
#include <io/serial.h>
#include <cbus/pc9861k.h>
#include <cbus/mpu98ii.h>
#if defined(SUPPORT_SMPU98)
#include <cbus/smpu98.h>
#endif

/// 시스템 종료 요청(로그아웃, 재시동, Dock 종료 등)을 안전하게 처리하는 앱 델리게이트.
@interface NP2AppDelegate : NSObject <NSApplicationDelegate>
@end

@implementation NP2AppDelegate

/// Resume 상태와 설정을 저장한 뒤 즉시 종료를 승인한다.
///
/// - Parameters:
///   - sender: 종료를 요청한 `NSApplication`.
/// - Returns: 항상 `NSTerminateNow`.
/// - Note: `taskmng_rol()`의 이벤트 처리 중(프레임 경계)에서만 호출되므로 안전하게 상태를 저장할 수 있다.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {

	(void)sender;
	soundmng_stop();
	/* 이 경로는 pccore_term() 을 거치지 않으므로 외부 MIDI 노트가 남지 않도록 All Notes Off 를 보낸다 */
	rs232c_midipanic();
	mpu98ii_midipanic();
#if defined(SUPPORT_SMPU98)
	smpu98_midipanic();
#endif
	pc9861k_midipanic();
	macsc55_stop();
	np2_exitsave();
	return NSTerminateNow;
}

@end

/// `NSApp.delegate` 는 약한 참조이므로 프로세스 종료 시까지 강참조로 유지한다.
static NP2AppDelegate *s_appDelegate = nil;

/// 애플리케이션 진입점. LaunchServices 인수를 정리한 뒤 Cocoa 앱을 초기화하고 `np2_main` 을 실행한다.
///
/// - Parameters:
///   - argc: 명령행 인수 개수.
///   - argv: 명령행 인수 문자열 배열.
/// - Returns: 에뮬레이터 종료 코드 (`SUCCESS` 또는 `FAILURE`).
int main(int argc, char *argv[]) {

	NSString	*bundlePath;
	char		**filteredArgs;

	bundlePath = [[NSBundle mainBundle] bundlePath];
	file_setcd([bundlePath UTF8String]);

	filteredArgs = &argv[1];
	for (int index = 1; index < argc; index++) {
		if (strncmp(argv[index], "-psn_", 5) == 0) {
			/* Process Serial Number 인수는 건너뛴다 */
		} else if (strcasecmp(argv[index], "-NSDocumentRevisionsDebugMode") == 0) {
			index++;
		} else {
			*filteredArgs++ = argv[index];
		}
	}
	*filteredArgs = NULL;

	s_appDelegate = [[NP2AppDelegate alloc] init];
	[NSApplication sharedApplication];
	[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
	[NSApp setDelegate:s_appDelegate];
	[NSApp finishLaunching];

	return np2_main((int)(filteredArgs - argv), argv);
}
