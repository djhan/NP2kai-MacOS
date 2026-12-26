/**
 * @file	compiler.h
 * @brief	macOS 네이티브 빌드용 공통 시스템 헤더 및 매크로 정의
 */

#ifndef NP2_MACOS_COMPILER_H
#define NP2_MACOS_COMPILER_H

#ifdef __OBJC__
#import <Cocoa/Cocoa.h>
#endif

#include <time.h>
#include <pthread.h>
#include <unistd.h>

#include "compiler_base.h"

#define msgbox(title, msg)

#define __ASSERT(s)

#define RESOURCE_US

#define NP2_SIZE_VGA

/// 출력 블록을 넘긴 샘플을 다음 블록으로 이어 붙이기 위한 여유(ms). VM 한 프레임(약 17.7ms)보다 커야 한다.
#define	SOUNDRESERVE	20

/// 시스템 부팅 후 경과한 단조 증가 시간(밀리초)을 반환한다.
///
/// - Returns: 부팅 시점 기준 경과 시간(ms). 시스템 슬립 시간은 포함하지 않는다.
///
/// # 예제
/// ```c
/// UINT32 currentTick = mac_gettick();
/// ```
static inline UINT32 mac_gettick(void) {
	return (UINT32)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ULL);
}

#define GETTICK()	mac_gettick()

#include <common/milstr.h>
#include <trace.h>

#endif /* NP2_MACOS_COMPILER_H */
