/*
 * Copyright (c) 2001-2003, 2015 NONAKA Kimihiro
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
 * IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
 * OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
 * IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT, INDIRECT,
 * INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
 * NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
 * THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#include <soundmng.h>
#include <generic/cmver.h>

#if defined(_MSC_VER)
#define strcasecmp _stricmp
#define strncasecmp _strnicmp
#endif

UINT8
snddrv_drv2num(const char* cfgstr)
{

	if (strcasecmp(cfgstr, "SDL") == 0)
		return SNDDRV_SDL;
#if defined(NP2_MACOS_NATIVE)
	if (strcasecmp(cfgstr, "macos") == 0)
		return SNDDRV_MACOS;
#endif
	return SNDDRV_NODRV;
}

const char *
snddrv_num2drv(UINT8 num)
{

	switch (num) {
	case SNDDRV_SDL:
		return "SDL";
#if defined(NP2_MACOS_NATIVE)
	case SNDDRV_MACOS:
		return "macos";
#endif
	}
	return "nosound";
}

#if !defined(NOSOUND)

#include <np2.h>
#include <pccore.h>
#include <ini.h>
#include <dosio.h>
#include <common/parts.h>

#include <sysmng.h>
#include <sound/sound.h>

#if defined(VERMOUTH_LIB)
#include "sound/vermouth/vermouth.h"

MIDIMOD vermouth_module = NULL;
#endif

#if defined(__LIBRETRO__)
#include "libretro_exports.h"
#include "libretro_params.h"
extern signed short soundbuf[SNDSZ*2];
#include "libretro.h"
extern retro_audio_sample_batch_t audio_batch_cb;
#endif	/* __LIBRETRO__ */

#define g_printerr (void)

/*
 * driver
 */
static struct {
	BRESULT (*drvinit)(UINT rate, UINT samples);
	BRESULT (*drvterm)(void);
	void (*drvlock)(void);
	void (*drvunlock)(void);

	void (*sndplay)(void);
	void (*sndstop)(void);

	void *(*pcmload)(UINT num, const char *path);
	void (*pcmdestroy)(void *cookie, UINT num);
	void (*pcmplay)(void *cookie, UINT num, BOOL loop);
	void (*pcmstop)(void *cookie, UINT num);
	void (*pcmvolume)(void *cookie, UINT num, int volume);
} snddrv;
#if defined(SUPPORT_SDL_AUDIO)
#if USE_SDL >= 3
static SDL_AudioStream* audio_st = NULL;
#else
static int audio_fd = -1;
#endif
#endif
static BOOL opened = FALSE;
static UINT opna_frame;

static BRESULT nosound_setup(void);
#if defined(SUPPORT_SDL_AUDIO)
static BRESULT sdlaudio_setup(void);
#endif
#if defined(NP2_MACOS_NATIVE)
static BRESULT macaudio_setup(void);
#endif

static void PARTSCALL (*fnmix)(SINT16* dst, const SINT32* src, UINT size);

#if defined(GCC_CPU_ARCH_IA32)
void PARTSCALL _saturation_s16(SINT16 *dst, const SINT32 *src, UINT size);
void PARTSCALL _saturation_s16x(SINT16 *dst, const SINT32 *src, UINT size);
void PARTSCALL saturation_s16mmx(SINT16 *dst, const SINT32 *src, UINT size);
#endif

/*
 * PCM
 */
typedef struct {
	void *cookie;
	char *path;
	int volume;
} pcm_channel_t;
static pcm_channel_t *pcm_channel[SOUND_MAXPCM];

static void soundmng_pcminit(void);
static void soundmng_pcmdestroy(void);

#ifndef	PCM_VOULE_DEFAULT
#define	PCM_VOULE_DEFAULT	25
#endif
int pcm_volume_default = PCM_VOULE_DEFAULT;

/*
 * buffer
 */
#ifndef	NSOUNDBUFFER
#if defined(NP2_MACOS_NATIVE)
#define	NSOUNDBUFFER	256
#else
#define	NSOUNDBUFFER	4
#endif
#endif
static struct sndbuf {
	struct sndbuf *next;
	char *buf;
	UINT size;
	UINT remain;
} sound_buffer[NSOUNDBUFFER];

/* 실제로 쓰는 버퍼 수 */
static UINT sndbuf_count = NSOUNDBUFFER;

static struct sndbuf *sndbuf_freelist;
#define	SNDBUF_FREELIST_FIRST()		(sndbuf_freelist)
#define	SNDBUF_FREELIST_INIT()						\
do {									\
	sndbuf_freelist = NULL;						\
} while (/*CONSTCOND*/0)
#define	SNDBUF_FREELIST_INSERT_HEAD(sndbuf)				\
do {									\
	(sndbuf)->next = sndbuf_freelist;				\
	sndbuf_freelist = (sndbuf);					\
} while (/*CONSTCOND*/0)
#define	SNDBUF_FREELIST_REMOVE_HEAD()					\
do {									\
	sndbuf_freelist = sndbuf_freelist->next;			\
} while (/*CONSTCOND*/0)

static struct {
	struct sndbuf *first;
	struct sndbuf **last;
} sndbuf_filled;
#define	SNDBUF_FILLED_QUEUE_FIRST()	(sndbuf_filled.first)
#define	SNDBUF_FILLED_QUEUE_INIT()					\
do {									\
	sndbuf_filled.first = NULL;					\
	sndbuf_filled.last = &sndbuf_filled.first;			\
} while (/*CONSTCOND*/0)
#define	SNDBUF_FILLED_QUEUE_INSERT_HEAD(sndbuf)				\
do {									\
	if (((sndbuf)->next = sndbuf_filled.first) == NULL)		\
		sndbuf_filled.last = &(sndbuf)->next;			\
	sndbuf_filled.first = (sndbuf);					\
} while (/*CONSTCOND*/0)
#define	SNDBUF_FILLED_QUEUE_INSERT_TAIL(sndbuf)				\
do {									\
	(sndbuf)->next = NULL;						\
	*sndbuf_filled.last = (sndbuf);					\
	sndbuf_filled.last = &(sndbuf)->next;				\
} while (/*CONSTCOND*/0)
#define	SNDBUF_FILLED_QUEUE_REMOVE_HEAD()				\
do {									\
	sndbuf_filled.first = sndbuf_filled.first->next;		\
	if (sndbuf_filled.first == NULL)				\
		sndbuf_filled.last = &sndbuf_filled.first;		\
} while (/*CONSTCOND*/0)

#define	sndbuf_lock()
#define	sndbuf_unlock()

static BRESULT buffer_init(void);
static void buffer_destroy(void);
static void buffer_clear(void);

#if defined(NP2_MACOS_NATIVE)
#define	MACAUDIO_BLOCK_MSEC			5		/* 2의 거듭제곱으로 올림한다 (44.1/48kHz 에서 256프레임) */
#define	MACAUDIO_EXTRA_BLOCKS		3.5		/* 512프레임 장치와 VM 의 프레임 단위 생성에 더 걸리는 평균 블록 수 */
#define	MACAUDIO_MIN_LOW_BLOCKS		2
#define	MACAUDIO_BURST_BLOCKS		6		/* VM 이 한 프레임을 몰아서 만드는 동안 더 쌓일 수 있는 블록 수 */
#define	MACAUDIO_TRIM_INTERVAL_NSEC	1000000000ull
#define	MACAUDIO_LOG_INTERVAL_NSEC	1000000000ull

/* 아래 값은 드라이버 락으로 보호한다 */
static UINT		s_macFilledBlocks = 0;
static UINT		s_macUnderrunCount = 0;
static UINT		s_macMissingFrames = 0;
static BOOL		s_macPrimed = FALSE;	/* 첫 블록을 넘기기 전의 무음은 고갈로 세지 않는다 */
/* 아래 값은 에뮬레이션 스레드에서만 쓴다 */
static UINT		s_macLowBlocks = MACAUDIO_MIN_LOW_BLOCKS;
static UINT		s_macMinFilledBlocks = NSOUNDBUFFER;
static UINT64	s_macTrimTime = 0;
static UINT64	s_macLogTime = 0;
static UINT64	s_macSyncTime = 0;
static UINT64	s_macMaxSyncInterval = 0;
static BOOL		s_macSyncing = FALSE;

static UINT macaudio_configure_latency(UINT rate, UINT latencyMsec);
static void macaudio_sync(void);
#endif


static UINT
calc_blocksize(UINT size)
{
	UINT s = size;

	if (size & (size - 1))
		for (s = 32; s < size; s <<= 1)
			continue;
	return s;
}

static void
snddrv_setup(void)
{

	if (np2oscfg.snddrv < SNDDRV_DRVMAX) {
		switch (np2oscfg.snddrv) {
#if defined(SUPPORT_SDL_AUDIO)
		case SNDDRV_SDL:
			sdlaudio_setup();
			return;
#endif
#if defined(NP2_MACOS_NATIVE)
		case SNDDRV_MACOS:
			macaudio_setup();
			return;
#endif
		}
	} else {
#if defined(SUPPORT_SDL_AUDIO)
		if (sdlaudio_setup() == SUCCESS) {
			np2oscfg.snddrv = SNDDRV_SDL;
			sysmng_update(SYS_UPDATEOSCFG);
			return;
		} else
#endif
#if defined(NP2_MACOS_NATIVE)
		if (macaudio_setup() == SUCCESS) {
			np2oscfg.snddrv = SNDDRV_MACOS;
			sysmng_update(SYS_UPDATEOSCFG);
			return;
		} else
#endif
		{
			/* Nothing to do */
			/* fall thourgh "no match" */
		}
	}

	/* no match */
	nosound_setup();
	np2oscfg.snddrv = SNDDRV_NODRV;
	sysmng_update(SYS_UPDATEOSCFG);
}

static void
sounddrv_lock(void)
{

	(*snddrv.drvlock)();
}

static void
sounddrv_unlock(void)
{

	(*snddrv.drvunlock)();
}

UINT
soundmng_create(UINT rate, UINT bufmsec)
{
#if defined(__LIBRETRO__)
	UINT	s;
	UINT	samples;

	if (opened) {
		goto smcre_err1;
	}
	samples = SNDSZ;

	opened = TRUE;
   
   printf("Samples:%d\n", samples);
   
#if defined(VERMOUTH_LIB)
   cmvermouth_load(rate);
#endif

	return(samples);
#else	/* __LIBRETRO__ */
	pcm_channel_t *chan;
	UINT samples;
	int i;

	if (opened) {
		return 0;
	}
	switch(rate) {
		case 11025:
		case 22050:
		case 44100:
		case 48000:
		case 88200:
		case 96000:
		case 176400:
		case 192000:
			break;

		default:
		return 0;
	}


	if (bufmsec < 20)
		bufmsec = 20;
	else if (bufmsec > 1000)
		bufmsec = 1000;

	for (i = 0; i < SOUND_MAXPCM; i++) {
		chan = pcm_channel[i];
		if (chan != NULL && chan->cookie != NULL) {
			soundmng_pcmstop(i);
			(*snddrv.pcmdestroy)(chan->cookie, i);
			chan->cookie = NULL;
		}
	}

	snddrv_setup();

#if defined(NP2_MACOS_NATIVE)
	samples = macaudio_configure_latency(rate, bufmsec);
#else
	samples = (rate * bufmsec) / 1000 / 2;
	samples = calc_blocksize(samples);
#endif
	opna_frame = samples * 2 * sizeof(SINT16);

	if ((*snddrv.drvinit)(rate, samples) != SUCCESS) {
#if defined(SUPPORT_SDL_AUDIO)
#if USE_SDL >= 3
		audio_st = NULL;
#else
		audio_fd = -1;
#endif
#endif
		nosound_setup();
		np2oscfg.snddrv = SNDDRV_NODRV;
		sysmng_update(SYS_UPDATEOSCFG);
		return 0;
	}

#if defined(VERMOUTH_LIB)
	vermouth_module = midimod_create(rate);
	midimod_loadall(vermouth_module);
#endif

	soundmng_setreverse(FALSE);
	buffer_init();

	for (i = 0; i < SOUND_MAXPCM; i++) {
		chan = pcm_channel[i];
		if (chan != NULL && chan->path != NULL) {
			chan->cookie = (*snddrv.pcmload)(i, chan->path);
			if (chan->cookie != NULL)
				(*snddrv.pcmvolume)(chan->cookie, i, chan->volume);
		}
	}

	opened = TRUE;

#endif	/* __LIBRETRO__ */

smcre_err1:
	return samples;
}

void
soundmng_reset(void)
{

	sounddrv_lock();
	buffer_clear();
	sounddrv_unlock();
}

void
soundmng_destroy(void)
{
#if defined(__LIBRETRO__)
   if (opened) {
      opened = FALSE;
   }
#else	/* __LIBRETRO__ */
	UINT i;

	if (opened) {
#if defined(VERMOUTH_LIB)
		midimod_destroy(vermouth_module);
		vermouth_module = NULL;
#endif
		for (i = 0; i < SOUND_MAXPCM; i++) {
			soundmng_pcmstop(i);
		}
		(*snddrv.sndstop)();
		(*snddrv.drvterm)();
		nosound_setup();
#if defined(SUPPORT_SDL_AUDIO)
#if USE_SDL >= 3
		audio_st = NULL;
#else
		audio_fd = -1;
#endif
#endif
		opened = FALSE;
	}
#endif	/* __LIBRETRO__ */
}

void
soundmng_play(void)
{

#if !defined(__LIBRETRO__)
	(*snddrv.sndplay)();
#endif	/* __LIBRETRO__ */
}

void
soundmng_stop(void)
{

#if !defined(__LIBRETRO__)
	(*snddrv.sndstop)();
#endif	/* __LIBRETRO__ */
}

BRESULT
soundmng_initialize(void)
{

	snddrv_setup();
	soundmng_pcminit();

	return SUCCESS;
}

void
soundmng_deinitialize(void)
{

	soundmng_pcmdestroy();
	soundmng_destroy();
	buffer_destroy();
}

void
soundmng_sync(void)
{
#if defined(NP2_MACOS_NATIVE)
	if (opened) {
		macaudio_sync();
	}
#else
	struct sndbuf *sndbuf;
	const SINT32 *pcm;

	if (opened) {
		sounddrv_lock();
		sndbuf = SNDBUF_FREELIST_FIRST();
		if (sndbuf != NULL) {
			SNDBUF_FREELIST_REMOVE_HEAD();
			sounddrv_unlock();

			pcm = sound_pcmlock();
			if(pcm) {
				(*fnmix)((SINT16 *)sndbuf->buf, pcm, opna_frame);
			}
			sound_pcmunlock(pcm);
			sndbuf->remain = sndbuf->size;

			sounddrv_lock();
			SNDBUF_FILLED_QUEUE_INSERT_TAIL(sndbuf);
		}
		sounddrv_unlock();
	}
#endif
}

void
soundmng_setreverse(BOOL reverse)
{

#if defined(GCC_CPU_ARCH_AMD64)
	if (!reverse) {
		if (mmxflag & (MMXFLAG_NOTSUPPORT|MMXFLAG_DISABLE)) {
			fnmix = satuation_s16;
		} else {
			fnmix = saturation_s16mmx;
		}
	} else {
		fnmix = satuation_s16x;
	}
#elif defined(GCC_CPU_ARCH_IA32)
	if (!reverse) {
		if (mmxflag & (MMXFLAG_NOTSUPPORT|MMXFLAG_DISABLE)) {
			fnmix = _saturation_s16;
		} else {
			fnmix = saturation_s16mmx;
		}
	} else {
		fnmix = _saturation_s16x;
	}
#else
	if (!reverse) {
		fnmix = satuation_s16;
	} else {
		fnmix = satuation_s16x;
	}
#endif
}

/*
 * PCM function
 */
static void
soundmng_pcminit(void)
{
	int i;

	for (i = 0; i < SOUND_MAXPCM; i++) {
		pcm_channel[i] = NULL;
	}
}

static void
soundmng_pcmdestroy(void)
{
	pcm_channel_t *chan;
	int i;

	for (i = 0; i < SOUND_MAXPCM; i++) {
		chan = pcm_channel[i];
		if (chan != NULL) {
			pcm_channel[i] = NULL;
			if (chan->cookie != NULL) {
				(*snddrv.pcmdestroy)(chan->cookie, i);
				chan->cookie = NULL;
			}
			if (chan->path != NULL) {
				_MFREE(chan->path);
				chan->path = NULL;
			}
		}
	}
}

#if 0
BRESULT
soundmng_pcmload(UINT num, const char *filename)
{
	pcm_channel_t *chan;
	struct stat sb;
	int rv;

	if (num < SOUND_MAXPCM) {
		rv = stat(filename, &sb);
		if (rv < 0)
			return FAILURE;

		chan = pcm_channel[num];
		if (chan != NULL) {
			if (strcmp(filename, chan->path)) {
				_MFREE(chan->path);
				chan->path = strdup(filename);
			}
		} else {
			chan = _MALLOC(sizeof(*chan), "pcm channel");
			if (chan == NULL)
				return FAILURE;
			chan->cookie = NULL;
			chan->path = strdup(filename);
			chan->volume = pcm_volume_default;
			pcm_channel[num] = chan;
		}
		return SUCCESS;
	}
	return FAILURE;
}
#endif

void
soundmng_pcmvolume(UINT num, int volume)
{
	pcm_channel_t *chan;

	if (num < SOUND_MAXPCM) {
		chan = pcm_channel[num];
		if (chan != NULL) {
			chan->volume = volume;
			if (chan->cookie != NULL)
				(*snddrv.pcmvolume)(chan->cookie, num, volume);
		}
	}
}

BRESULT
soundmng_pcmplay(UINT num, BOOL loop)
{
#if !defined(NP2_SDL)
	pcm_channel_t *chan;

	if (num < SOUND_MAXPCM) {
		chan = pcm_channel[num];
		if (chan != NULL && chan->cookie != NULL) {
			(*snddrv.pcmplay)(chan->cookie, num, loop);
		}
		return SUCCESS;
	}
	return FAILURE;
#endif
}

void
soundmng_pcmstop(UINT num)
{
#if !defined(NP2_SDL)
	pcm_channel_t *chan;

	if (num < SOUND_MAXPCM) {
		chan = pcm_channel[num];
		if (chan != NULL && chan->cookie != NULL) {
			(*snddrv.pcmstop)(chan->cookie, num);
		}
	}
#endif
}

/*
 * sound buffer
 */
static BRESULT
buffer_init(void)
{
	BRESULT result = SUCCESS;
	int i;

	sounddrv_lock();
	for (i = 0; i < NSOUNDBUFFER; i++) {
		if (sound_buffer[i].buf != NULL) {
			_MFREE(sound_buffer[i].buf);
			sound_buffer[i].buf = NULL;
		}
	}
	for (i = 0; i < (int)sndbuf_count; i++) {
		sound_buffer[i].buf = _MALLOC(opna_frame, "sound buffer");
		if (sound_buffer[i].buf == NULL) {
			g_printerr("buffer_init: can't alloc memory\n");
			while (--i >= 0) {
				_MFREE(sound_buffer[i].buf);
				sound_buffer[i].buf = NULL;
			}
			result = FAILURE;
			goto out;
		}
	}
	buffer_clear();
 out:
	sounddrv_unlock();
	return result;
}

static void
buffer_clear(void)
{
	int i;

	SNDBUF_FREELIST_INIT();
	SNDBUF_FILLED_QUEUE_INIT();
#if defined(NP2_MACOS_NATIVE)
	s_macFilledBlocks = 0;
	s_macPrimed = FALSE;
#endif

	for (i = 0; i < (int)sndbuf_count; i++) {
		sound_buffer[i].next = &sound_buffer[i + 1];
		if (sound_buffer[i].buf != NULL)
			memset(sound_buffer[i].buf, 0, opna_frame);
		sound_buffer[i].size = sound_buffer[i].remain = opna_frame;
	}
	sound_buffer[sndbuf_count - 1].next = NULL;

	sndbuf_freelist = sound_buffer;
}

static void
buffer_destroy(void)
{
	int i;

	sounddrv_lock();

	SNDBUF_FREELIST_INIT();
	SNDBUF_FILLED_QUEUE_INIT();

	for (i = 0; i < NSOUNDBUFFER; i++) {
		sound_buffer[i].next = NULL;
		if (sound_buffer[i].buf != NULL) {
			_MFREE(sound_buffer[i].buf);
			sound_buffer[i].buf = NULL;
		}
	}

	sounddrv_unlock();
}

/*
 * No sound support
 */
static BRESULT
nosound_drvinit(UINT rate, UINT bufmsec)
{

	return SUCCESS;
}

static BRESULT
nosound_drvterm(void)
{

	return SUCCESS;
}

static void
nosound_drvlock(void)
{

	/* Nothing to do */
}

static void
nosound_drvunlock(void)
{

	/* Nothing to do */
}

static void
nosound_sndplay(void)
{

	/* Nothing to do */
}

static void
nosound_sndstop(void)
{

	/* Nothing to do */
}

static void *
nosound_pcmload(UINT num, const char *path)
{

	return NULL;
}

static void
nosound_pcmdestroy(void *cookie, UINT num)
{

	/* Nothing to do */
}

static void
nosound_pcmplay(void *cookie, UINT num, BOOL loop)
{

	/* Nothing to do */
}

static void
nosound_pcmstop(void *cookie, UINT num)
{

	/* Nothing to do */
}

static void
nosound_pcmvolume(void *cookie, UINT num, int volume)
{

	/* Nothing to do */
}

static BRESULT
nosound_setup(void)
{

	snddrv.drvinit = nosound_drvinit;
	snddrv.drvterm = nosound_drvterm;
	snddrv.drvlock = nosound_drvlock;
	snddrv.drvunlock = nosound_drvunlock;
	snddrv.sndplay = nosound_sndplay;
	snddrv.sndstop = nosound_sndstop;
	snddrv.pcmload = nosound_pcmload;
	snddrv.pcmdestroy = nosound_pcmdestroy;
	snddrv.pcmplay = nosound_pcmplay;
	snddrv.pcmstop = nosound_pcmstop;
	snddrv.pcmvolume = nosound_pcmvolume;

	return SUCCESS;
}

#if defined(GCC_CPU_ARCH_AMD64)
void PARTSCALL
_saturation_s16(SINT16 *dst, const SINT32 *src, UINT size)
{
	asm volatile (
		"movq	%0, %%rcx;"
		"movq	%1, %%rdx;"
		"movl	%2, %%ebx;"
		"shrl	$1, %%ebx;"
		"je	.ss16_ed;"
	".ss16_lp:"
		"movl	(%%rdx), %%eax;"
		"cmpl	$0x000008000, %%eax;"
		"jl	.ss16_min;"
		"movw	$0x7fff, %%ax;"
		"jmp	.ss16_set;"
	".ss16_min:"
		"cmpl	$0x0ffff8000, %%eax;"
		"jg	.ss16_set;"
		"movw	$0x8001, %%ax;"
	".ss16_set:"
		"leal	4(%%rdx), %%edx;"
		"movw	%%ax, (%%rcx);"
		"decl	%%ebx;"
		"leal	2(%%rcx), %%ecx;"
		"jne	.ss16_lp;"
	".ss16_ed:"
		: /* output */
		: "m" (dst), "m" (src), "m" (size)
		: "ebx");
}

void PARTSCALL
_saturation_s16x(SINT16 *dst, const SINT32 *src, UINT size)
{

	asm volatile (
		"movq	%0, %%rcx;"
		"movq	%1, %%rdx;"
		"movl	%2, %%ebx;"
		"shrl	$2, %%ebx;"
		"je	.ss16x_ed;"
	".ss16x_lp:"
		"movl	(%%rdx), %%eax;"
		"cmpl	$0x000008000, %%eax;"
		"jl	.ss16xl_min;"
		"movw	$0x7fff, %%ax;"
		"jmp	.ss16xl_set;"
	".ss16xl_min:"
		"cmpl	$0x0ffff8000, %%eax;"
		"jg	.ss16xl_set;"
		"movw	$0x8001, %%ax;"
	".ss16xl_set:"
		"movw	%%ax, 2(%%rcx);"
		"movl	4(%%rdx), %%eax;"
		"cmpl	$0x000008000, %%eax;"
		"jl	.ss16xr_min;"
		"movw	$0x7fff, %%ax;"
		"jmp	.ss16xr_set;"
	".ss16xr_min:"
		"cmpl	$0x0ffff8000, %%eax;"
		"jg	.ss16xr_set;"
		"mov	$0x8001, %%ax;"
	".ss16xr_set:"
		"movw	%%ax, (%%rcx);"
		"leal	8(%%rdx), %%edx;"
		"decl	%%ebx;"
		"leal	4(%%rcx), %%ecx;"
		"jne	.ss16x_lp;"
	".ss16x_ed:"
		: /* output */
		: "m" (dst), "m" (src), "m" (size)
		: "ebx");
}

void PARTSCALL
saturation_s16mmx(SINT16 *dst, const SINT32 *src, UINT size)
{

	asm volatile (
		"movq	%0, %%rcx;"
		"movq	%1, %%rdx;"
		"movl	%2, %%eax;"
		"shrl	$3, %%eax;"
		"je	.ss16m_ed;"
		"pxor	%%mm0, %%mm0;"
	".ss16m_lp:"
		"movq	(%%rdx), %%mm1;"
		"movq	8(%%rdx), %%mm2;"
		"packssdw %%mm2, %%mm1;"
		"leaq	16(%%rdx), %%rdx;"
		"movq	%%mm1, (%%rcx);"
		"leaq	8(%%rcx), %%rcx;"
		"dec	%%eax;"
		"jne	.ss16m_lp;"
		"emms;"
	".ss16m_ed:"
		: /* output */
		: "m" (dst), "m" (src), "m" (size));
}
#elif defined(GCC_CPU_ARCH_IA32)
void PARTSCALL
_saturation_s16(SINT16 *dst, const SINT32 *src, UINT size)
{
	asm volatile (
		"movl	%0, %%ecx;"
		"movl	%1, %%edx;"
		"movl	%2, %%ebx;"
		"shrl	$1, %%ebx;"
		"je	.ss16_ed;"
	".ss16_lp:"
		"movl	(%%edx), %%eax;"
		"cmpl	$0x000008000, %%eax;"
		"jl	.ss16_min;"
		"movw	$0x7fff, %%ax;"
		"jmp	.ss16_set;"
	".ss16_min:"
		"cmpl	$0x0ffff8000, %%eax;"
		"jg	.ss16_set;"
		"movw	$0x8001, %%ax;"
	".ss16_set:"
		"leal	4(%%edx), %%edx;"
		"movw	%%ax, (%%ecx);"
		"decl	%%ebx;"
		"leal	2(%%ecx), %%ecx;"
		"jne	.ss16_lp;"
	".ss16_ed:"
		: /* output */
		: "m" (dst), "m" (src), "m" (size)
		: "ebx");
}

void PARTSCALL
_saturation_s16x(SINT16 *dst, const SINT32 *src, UINT size)
{

	asm volatile (
		"movl	%0, %%ecx;"
		"movl	%1, %%edx;"
		"movl	%2, %%ebx;"
		"shrl	$2, %%ebx;"
		"je	.ss16x_ed;"
	".ss16x_lp:"
		"movl	(%%edx), %%eax;"
		"cmpl	$0x000008000, %%eax;"
		"jl	.ss16xl_min;"
		"movw	$0x7fff, %%ax;"
		"jmp	.ss16xl_set;"
	".ss16xl_min:"
		"cmpl	$0x0ffff8000, %%eax;"
		"jg	.ss16xl_set;"
		"movw	$0x8001, %%ax;"
	".ss16xl_set:"
		"movw	%%ax, 2(%%ecx);"
		"movl	4(%%edx), %%eax;"
		"cmpl	$0x000008000, %%eax;"
		"jl	.ss16xr_min;"
		"movw	$0x7fff, %%ax;"
		"jmp	.ss16xr_set;"
	".ss16xr_min:"
		"cmpl	$0x0ffff8000, %%eax;"
		"jg	.ss16xr_set;"
		"mov	$0x8001, %%ax;"
	".ss16xr_set:"
		"movw	%%ax, (%%ecx);"
		"leal	8(%%edx), %%edx;"
		"decl	%%ebx;"
		"leal	4(%%ecx), %%ecx;"
		"jne	.ss16x_lp;"
	".ss16x_ed:"
		: /* output */
		: "m" (dst), "m" (src), "m" (size)
		: "ebx");
}

void PARTSCALL
saturation_s16mmx(SINT16 *dst, const SINT32 *src, UINT size)
{

	asm volatile (
		"movl	%0, %%ecx;"
		"movl	%1, %%edx;"
		"movl	%2, %%eax;"
		"shrl	$3, %%eax;"
		"je	.ss16m_ed;"
		"pxor	%%mm0, %%mm0;"
	".ss16m_lp:"
		"movq	(%%edx), %%mm1;"
		"movq	8(%%edx), %%mm2;"
		"packssdw %%mm2, %%mm1;"
		"leal	16(%%edx), %%edx;"
		"movq	%%mm1, (%%ecx);"
		"leal	8(%%ecx), %%ecx;"
		"dec	%%eax;"
		"jne	.ss16m_lp;"
		"emms;"
	".ss16m_ed:"
		: /* output */
		: "m" (dst), "m" (src), "m" (size));
}
#endif	/* GCC_CPU_ARCH_AMD64 */

#if defined(SUPPORT_SDL_AUDIO)

#if USE_SDL >= 3
static void sdlaudio_callback(void *userdata, SDL_AudioStream *stream, int additional_amount, int total_amount);
#else
static void sdlaudio_callback(void *, unsigned char *, int);
#endif

#if USE_SDL == 2
static UINT8 sound_silence;
#endif

static BRESULT
sdlaudio_init(UINT rate, UINT samples)
{
	int rv;

	static SDL_AudioSpec fmt;
#if USE_SDL >= 3
	fmt.format = SDL_AUDIO_S16;
	fmt.channels = 2;
	fmt.freq = rate;
#else
	fmt.freq = rate;
	fmt.format = AUDIO_S16SYS;
	fmt.channels = 2;
	fmt.samples = samples;
	fmt.callback = sdlaudio_callback;
	fmt.userdata = (void *)(samples * 2 * sizeof(SINT16));
#endif

	rv = SDL_InitSubSystem(SDL_INIT_AUDIO);
	if (rv < 0) {
		g_printerr("sdlaudio_init: SDL_InitSubSystem(): %s\n",
		    SDL_GetError());
		return FAILURE;
	}

#if USE_SDL >= 3
	audio_st = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &fmt, sdlaudio_callback, NULL);
	if (audio_st == NULL) {
		SDL_QuitSubSystem(SDL_INIT_AUDIO);
		return FAILURE;
	}
#else
	audio_fd = SDL_OpenAudio(&fmt, NULL);
	if (audio_fd < 0) {
		g_printerr("sdlaudio_init: SDL_OpenAudio(): %s\n",
		    SDL_GetError());
		SDL_QuitSubSystem(SDL_INIT_AUDIO);
		return FAILURE;
	}
#endif
#if USE_SDL >= 3
	SDL_ResumeAudioStreamDevice(audio_st);
#endif

#if USE_SDL == 2
	sound_silence = fmt.silence;
#endif
	return SUCCESS;
}

static BRESULT
sdlaudio_term(void)
{

#if USE_SDL >= 3
	SDL_PauseAudioStreamDevice(audio_st);
	SDL_DestroyAudioStream(audio_st);
#else
	SDL_PauseAudio(1);
	SDL_CloseAudio();
#endif

	return SUCCESS;
}

static void
sdlaudio_lock(void)
{

#if USE_SDL >= 3
	SDL_LockAudioStream(audio_st);
#else
	SDL_LockAudio();
#endif
}

static void
sdlaudio_unlock(void)
{

#if USE_SDL >= 3
	SDL_UnlockAudioStream(audio_st);
#else
	SDL_UnlockAudio();
#endif
}

static void
sdlaudio_play(void)
{

#if USE_SDL >= 3
	SDL_ResumeAudioStreamDevice(audio_st);
#else
	SDL_PauseAudio(0);
#endif
}

static void
sdlaudio_stop(void)
{

#if USE_SDL >= 3
	SDL_PauseAudioStreamDevice(audio_st);
#else
	SDL_PauseAudio(1);
#endif
}

static BRESULT
sdlaudio_setup(void)
{

	snddrv.drvinit = sdlaudio_init;
	snddrv.drvterm = sdlaudio_term;
	snddrv.drvlock = sdlaudio_lock;
	snddrv.drvunlock = sdlaudio_unlock;
	snddrv.sndplay = sdlaudio_play;
	snddrv.sndstop = sdlaudio_stop;
	snddrv.pcmload = nosound_pcmload;
	snddrv.pcmdestroy = nosound_pcmdestroy;
	snddrv.pcmplay = nosound_pcmplay;
	snddrv.pcmstop = nosound_pcmstop;
	snddrv.pcmvolume = nosound_pcmvolume;

	return SUCCESS;
}


#endif	/* __LIBRETRO__ */

#if defined(__LIBRETRO__) || defined(SUPPORT_SDL_AUDIO)
#if defined(__LIBRETRO__)
void
sdlaudio_callback(void *userdata, unsigned char *stream, int len)
#else	/* __LIBRETRO__ */
#if USE_SDL >= 3
static void
sdlaudio_callback(void *userdata, SDL_AudioStream *stream, int additional_amount, int total_amount)
#else
static void
sdlaudio_callback(void *userdata, unsigned char *stream, int len)
#endif
#endif	/* __LIBRETRO__ */
{
	const UINTPTR frame_size = (UINTPTR)(userdata);
	struct sndbuf *sndbuf;

#if defined(__LIBRETRO__)
	int		length;
	const SINT32	*src;

	length = MIN(len, (int)(SNDSZ * 2 * sizeof(SINT16)));
	src = sound_pcmlock();
	if (src) {
		satuation_s16(soundbuf, src, length);
		sound_pcmunlock(src);
	}
	else {
		ZeroMemory(soundbuf, length);
	}
   	audio_batch_cb(soundbuf,len/4);
#else	/* __LIBRETRO__ */
#if USE_SDL == 2
	/* 無音で初期化 */
	memset(stream, sound_silence, len);
#endif

	sndbuf_lock();

	sndbuf = SNDBUF_FILLED_QUEUE_FIRST();
	if (sndbuf == NULL) {
#if USE_SDL >= 3
		/* SDL3では明示的に無音データを送る */
		static SINT16 silence[4096] = {0};
		int silence_size = MIN(additional_amount, sizeof(silence));
		SDL_PutAudioStreamData(stream, silence, silence_size);
#endif
		goto out;
	}

#if USE_SDL >= 3
	while (sndbuf->remain < additional_amount) {
#else
	while (sndbuf->remain < len) {
#endif
		SNDBUF_FILLED_QUEUE_REMOVE_HEAD();
		sndbuf_unlock();

#if USE_SDL >= 3
		SDL_SetAudioStreamGain(stream, (float)np2cfg.vol_master / 100);
		SDL_PutAudioStreamData(stream,
			sndbuf->buf + (sndbuf->size - sndbuf->remain),
			sndbuf->remain);
#elif USE_SDL == 2
		SDL_MixAudioFormat(stream,
		    sndbuf->buf + (sndbuf->size - sndbuf->remain),
		    AUDIO_S16LSB,
		    sndbuf->remain, SDL_MIX_MAXVOLUME);
#else
		SDL_MixAudio(stream,
		    sndbuf->buf + (sndbuf->size - sndbuf->remain),
		    sndbuf->remain, SDL_MIX_MAXVOLUME);
#endif
#if USE_SDL >= 3
		additional_amount -= sndbuf->remain;
#else
		stream += sndbuf->remain;
		len -= sndbuf->remain;
#endif
		sndbuf->remain = 0;

		sndbuf_lock();
		SNDBUF_FREELIST_INSERT_HEAD(sndbuf);
		sndbuf = SNDBUF_FILLED_QUEUE_FIRST();
		if (sndbuf == NULL)
			goto out;
	}

#if USE_SDL >= 3
	if (sndbuf->remain == additional_amount) {
#else
	if (sndbuf->remain == len) {
#endif
		SNDBUF_FILLED_QUEUE_REMOVE_HEAD();
		sndbuf_unlock();
	}

#if USE_SDL >= 3
	SDL_PutAudioStreamData(stream, sndbuf->buf + (sndbuf->size - sndbuf->remain),
		additional_amount);
	sndbuf->remain -= additional_amount;
#elif USE_SDL == 2
	SDL_MixAudioFormat(stream, sndbuf->buf + (sndbuf->size - sndbuf->remain), AUDIO_S16SYS,
	    len, (int)(((float)SDL_MIX_MAXVOLUME / 100) * np2cfg.vol_master));
	sndbuf->remain -= len;
#elif USE_SDL == 1
	SDL_MixAudio(stream, sndbuf->buf + (sndbuf->size - sndbuf->remain),
	    len, (int)(((float)SDL_MIX_MAXVOLUME / 100) * np2cfg.vol_master));
	sndbuf->remain -= len;
#endif

	if (sndbuf->remain == 0) {
		sndbuf_lock();
		SNDBUF_FREELIST_INSERT_HEAD(sndbuf);
	}
 out:
	sndbuf_unlock();
#endif	/* __LIBRETRO__ */
}
#endif	/* __LIBRETRO__ || SUPPORT_SDL_AUDIO */

#if defined(NP2_MACOS_NATIVE)
#include <AudioToolbox/AudioToolbox.h>
#include <os/lock.h>

static	AudioUnit			s_macAudioUnit = NULL;
static	os_unfair_lock		s_macAudioLock = OS_UNFAIR_LOCK_INIT;

/// 사운드 버퍼 큐 접근 락을 잠근다. 실시간 콜백이 기다리면 잠근 스레드의 우선순위가 올라간다.
static void
macaudio_lock(void)
{
	os_unfair_lock_lock(&s_macAudioLock);
}

/// 사운드 버퍼 큐 접근 락을 해제한다.
static void
macaudio_unlock(void)
{
	os_unfair_lock_unlock(&s_macAudioLock);
}

/// 출력 장치가 요청한 만큼 대기열에서 바로 꺼내 채운다. 모자라면 나머지는 무음이다.
///
/// 중간 버퍼가 없으므로 장치가 한 번에 가져가는 양이 커도 대기열만 충분하면 끊기지 않는다.
static OSStatus
macaudio_callback(void *userdata, AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timeStamp,
				  UInt32 busNumber, UInt32 frameCount, AudioBufferList *output)
{
	UINT8	*dst = (UINT8 *)output->mBuffers[0].mData;
	UINT	remain = output->mBuffers[0].mDataByteSize;
	struct sndbuf *sndbuf;

	(void)userdata;
	(void)actionFlags;
	(void)timeStamp;
	(void)busNumber;
	(void)frameCount;
	memset(dst, 0, remain);

	macaudio_lock();
	while (remain > 0) {
		UINT copyBytes;
		UINT masterVolume;
		const SINT16 *srcSamples;

		sndbuf = SNDBUF_FILLED_QUEUE_FIRST();
		if (sndbuf == NULL) {
			if (s_macPrimed) {
				s_macUnderrunCount++;
				s_macMissingFrames += remain / (2 * sizeof(SINT16));
			}
			break;
		}
		copyBytes = (sndbuf->remain < remain) ? sndbuf->remain : remain;
		srcSamples = (const SINT16 *)(sndbuf->buf + (sndbuf->size - sndbuf->remain));
		masterVolume = np2cfg.vol_master;
		if (masterVolume >= 100) {
			memcpy(dst, srcSamples, copyBytes);
		} else if (masterVolume > 0) {
			UINT sampleCount = copyBytes / sizeof(SINT16);
			SINT16 *dstSamples = (SINT16 *)dst;
			for (UINT sampleIndex = 0; sampleIndex < sampleCount; sampleIndex++) {
				dstSamples[sampleIndex] = (SINT16)(((SINT32)srcSamples[sampleIndex] * (SINT32)masterVolume) / 100);
			}
		}
		dst += copyBytes;
		remain -= copyBytes;
		sndbuf->remain -= copyBytes;
		if (sndbuf->remain == 0) {
			SNDBUF_FILLED_QUEUE_REMOVE_HEAD();
			SNDBUF_FREELIST_INSERT_HEAD(sndbuf);
			s_macFilledBlocks--;
		}
	}
	macaudio_unlock();
	return noErr;
}

/// 목표 지연에 맞춰 출력 블록 크기와 대기 블록 수를 정한다.
///
/// - Parameters:
///   - rate: 샘플링 레이트(Hz).
///   - latencyMsec: 장치 지연을 뺀 목표 지연(ms).
/// - Returns: 1 블록당 스테레오 프레임 수.
/// - Note: 하한은 44.1kHz 에서 약 35ms 이다. 장치가 한 번에 가져가는 양이 512프레임보다 크면 지연도 그만큼 늘어난다.
static UINT
macaudio_configure_latency(UINT rate, UINT latencyMsec)
{
	UINT blockFrames = calc_blocksize(rate * MACAUDIO_BLOCK_MSEC / 1000);
	SINT32 lowBlocks = (SINT32)((double)latencyMsec * rate / 1000.0 / blockFrames - MACAUDIO_EXTRA_BLOCKS + 0.5);

	lowBlocks = MAX(lowBlocks, MACAUDIO_MIN_LOW_BLOCKS);
	lowBlocks = MIN(lowBlocks, NSOUNDBUFFER - MACAUDIO_BURST_BLOCKS);
	s_macLowBlocks = (UINT)lowBlocks;
	sndbuf_count = s_macLowBlocks + MACAUDIO_BURST_BLOCKS;
	s_macMinFilledBlocks = NSOUNDBUFFER;
	return blockFrames;
}

/// 버퍼 고갈을 최대 1초에 한 번 콘솔에 기록한다.
///
/// - Parameters:
///   - now: 현재 단조 시각(ns).
/// - Note: `max sync interval` 이 대기량보다 길면 VM 이 늦은 것이고, 짧으면 오디오 출력 쪽 문제이다.
static void
macaudio_log_underrun(UINT64 now)
{
	UINT underrunCount;
	UINT missingFrames;

	if ((now - s_macLogTime) < MACAUDIO_LOG_INTERVAL_NSEC) {
		return;
	}
	s_macLogTime = now;
	macaudio_lock();
	underrunCount = s_macUnderrunCount;
	missingFrames = s_macMissingFrames;
	s_macUnderrunCount = 0;
	s_macMissingFrames = 0;
	macaudio_unlock();
	if (underrunCount > 0) {
		fprintf(stderr, "np2kai: FM/PCM underrun: %u time(s), %.1fms of silence, max sync interval %.1fms\n",
				underrunCount,
				(double)missingFrames * 1000.0 / soundcfg.rate,
				(double)s_macMaxSyncInterval / 1000000.0);
	}
	s_macMaxSyncInterval = 0;
}

/// VM 이 만든 소리를 블록 단위로 재생 대기열에 넘긴다.
///
/// 블록이 다 찼을 때만 넘기고, 대기 블록이 `s_macLowBlocks` 보다 적을 때만 모자란 샘플을 앞당겨 만든다.
/// 빈 버퍼가 보일 때마다 앞당겨 만들면 그만큼 뒤이어 온 VM 의 소리가 버려져 끊겨 들린다.
static void
macaudio_sync(void)
{
	UINT64 now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	UINT filledBlocks;
	struct sndbuf *sndbuf;
	const SINT32 *pcm;

	if (s_macSyncing) {
		return;
	}
	/* `sound_pcmlock()` 은 아직 소리로 만들지 않은 VM 시간을 버리므로 먼저 반영한다. `sound_sync()` 는 이 함수를 다시 부른다 */
	s_macSyncing = TRUE;
	sound_sync();
	s_macSyncing = FALSE;

	if (s_macSyncTime != 0) {
		s_macMaxSyncInterval = MAX(s_macMaxSyncInterval, now - s_macSyncTime);
	}
	s_macSyncTime = now;
	macaudio_log_underrun(now);

	sounddrv_lock();
	filledBlocks = s_macFilledBlocks;
	sounddrv_unlock();
	s_macMinFilledBlocks = MIN(s_macMinFilledBlocks, filledBlocks);
	if ((now - s_macTrimTime) >= MACAUDIO_TRIM_INTERVAL_NSEC) {
		/* VM 이 멈췄다 따라잡으면 대기량이 늘어난 채로 남으므로 한 블록씩 줄인다 */
		if ((s_macTrimTime != 0) && (s_macMinFilledBlocks < NSOUNDBUFFER) &&
			(s_macMinFilledBlocks > (s_macLowBlocks + 1))) {
			sound_skip(opna_frame / (2 * sizeof(SINT16)));
		}
		s_macTrimTime = now;
		s_macMinFilledBlocks = NSOUNDBUFFER;
	}

	for (;;) {
		sounddrv_lock();
		sndbuf = SNDBUF_FREELIST_FIRST();
		if ((sndbuf == NULL) || ((s_macFilledBlocks >= s_macLowBlocks) && (!sound_isblockready()))) {
			sounddrv_unlock();
			break;
		}
		SNDBUF_FREELIST_REMOVE_HEAD();
		sounddrv_unlock();

		pcm = sound_pcmlock();
		if (pcm != NULL) {
			(*fnmix)((SINT16 *)sndbuf->buf, pcm, opna_frame);
		}
		sound_pcmunlock(pcm);
		sndbuf->remain = sndbuf->size;

		sounddrv_lock();
		if (pcm == NULL) {
			SNDBUF_FREELIST_INSERT_HEAD(sndbuf);
			sounddrv_unlock();
			break;
		}
		SNDBUF_FILLED_QUEUE_INSERT_TAIL(sndbuf);
		s_macFilledBlocks++;
		s_macPrimed = TRUE;
		sounddrv_unlock();
	}
}

/// 기본 출력 장치로 재생하는 `AudioUnit` 을 만든다. 기본 장치가 바뀌면 시스템이 따라 옮긴다.
///
/// - Parameters:
///   - rate: 샘플링 레이트(Hz).
///   - samples: 사용하지 않음. 한 번에 꺼내는 양은 장치가 정한다.
/// - Returns: 초기화에 성공하면 `SUCCESS`, 실패 시 `FAILURE`.
static BRESULT
macaudio_init(UINT rate, UINT samples)
{
	AudioComponentDescription	description;
	AudioComponent				component;
	AudioStreamBasicDescription	format;
	AURenderCallbackStruct		callback;

	(void)samples;
	ZeroMemory(&description, sizeof(description));
	description.componentType = kAudioUnitType_Output;
	description.componentSubType = kAudioUnitSubType_DefaultOutput;
	description.componentManufacturer = kAudioUnitManufacturer_Apple;

	ZeroMemory(&format, sizeof(format));
	format.mSampleRate = (Float64)rate;
	format.mFormatID = kAudioFormatLinearPCM;
	format.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
	format.mChannelsPerFrame = 2;
	format.mBitsPerChannel = 16;
	format.mBytesPerFrame = 2 * sizeof(SINT16);
	format.mFramesPerPacket = 1;
	format.mBytesPerPacket = format.mBytesPerFrame;

	callback.inputProc = macaudio_callback;
	callback.inputProcRefCon = NULL;

	component = AudioComponentFindNext(NULL, &description);
	if ((component == NULL) || (AudioComponentInstanceNew(component, &s_macAudioUnit) != noErr)) {
		fprintf(stderr, "Error: AudioComponentInstanceNew failed\n");
		s_macAudioUnit = NULL;
		return FAILURE;
	}
	if ((AudioUnitSetProperty(s_macAudioUnit, kAudioUnitProperty_StreamFormat,
							  kAudioUnitScope_Input, 0, &format, sizeof(format)) != noErr) ||
		(AudioUnitSetProperty(s_macAudioUnit, kAudioUnitProperty_SetRenderCallback,
							  kAudioUnitScope_Input, 0, &callback, sizeof(callback)) != noErr) ||
		(AudioUnitInitialize(s_macAudioUnit) != noErr)) {
		fprintf(stderr, "Error: AudioUnit initialization failed\n");
		AudioComponentInstanceDispose(s_macAudioUnit);
		s_macAudioUnit = NULL;
		return FAILURE;
	}
	return SUCCESS;
}

/// 출력을 멈추고 `AudioUnit` 을 해제한다.
///
/// - Returns: 항상 `SUCCESS`.
/// - Note: 진행 중인 콜백이 끝날 때까지 기다리므로 `macaudio_lock()` 을 잡지 않고 호출한다.
static BRESULT
macaudio_term(void)
{
	if (s_macAudioUnit != NULL) {
		AudioOutputUnitStop(s_macAudioUnit);
		AudioUnitUninitialize(s_macAudioUnit);
		AudioComponentInstanceDispose(s_macAudioUnit);
		s_macAudioUnit = NULL;
	}
	return SUCCESS;
}

/// 오디오 재생을 시작하거나 재개한다.
static void
macaudio_play(void)
{
	if (s_macAudioUnit != NULL) {
		if (s_macSyncTime == 0) {
			s_macSyncTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
		}
		AudioOutputUnitStart(s_macAudioUnit);
	}
}

/// 오디오 재생을 일시 정지한다. 멈춰 있는 시간은 VM 지연으로 세지 않는다.
static void
macaudio_stop(void)
{
	if (s_macAudioUnit != NULL) {
		AudioOutputUnitStop(s_macAudioUnit);
		if (s_macSyncTime != 0) {
			s_macMaxSyncInterval = MAX(s_macMaxSyncInterval, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - s_macSyncTime);
			s_macSyncTime = 0;
		}
	}
}

/// `snddrv` 드라이버 테이블에 AudioToolbox macOS 네이티브 백엔드를 등록한다.
///
/// - Returns: 항상 `SUCCESS`.
static BRESULT
macaudio_setup(void)
{
	snddrv.drvinit = macaudio_init;
	snddrv.drvterm = macaudio_term;
	snddrv.drvlock = macaudio_lock;
	snddrv.drvunlock = macaudio_unlock;
	snddrv.sndplay = macaudio_play;
	snddrv.sndstop = macaudio_stop;
	snddrv.pcmload = nosound_pcmload;
	snddrv.pcmdestroy = nosound_pcmdestroy;
	snddrv.pcmplay = nosound_pcmplay;
	snddrv.pcmstop = nosound_pcmstop;
	snddrv.pcmvolume = nosound_pcmvolume;
	return SUCCESS;
}
#endif	/* NP2_MACOS_NATIVE */

#endif	/* !NOSOUND */
