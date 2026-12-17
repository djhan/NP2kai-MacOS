//	$Id: file.cpp,v 1.6 1999/12/28 11:14:05 cisc Exp $

#if defined(SUPPORT_FMGEN)

#ifdef __cplusplus
extern "C" {
#endif

#include <stdio.h>
#include <limits.h>

#ifdef __cplusplus
}
#endif

#include "fmgen_types.h"
#include "fmgen_headers.h"
#include "fmgen_file.h"

// ---------------------------------------------------------------------------
//	構築/消滅
// ---------------------------------------------------------------------------

FileIO::FileIO()
{
	pfile = NULL;
	flags = 0;
}

FileIO::FileIO(const char* filename, uint flg)
{
	pfile = NULL;
	flags = 0;
	Open(filename, flg);
}

FileIO::~FileIO()
{
	Close();
}

// ---------------------------------------------------------------------------
//	ファイルを開く
// ---------------------------------------------------------------------------

bool FileIO::Open(const char* filename, uint flg)
{
	char mode[5] = "rwb";
	Close();

	strncpy(path, filename, MAX_PATH);

	if(flg & readonly)
		strcpy(mode, "rb");
	else {
		if(flg & create)
			strcpy(mode, "rwb+");
		else
			strcpy(mode, "rwb");
	}

	pfile = fopen(filename, mode);

	flags = (flg & readonly) | (pfile == NULL ? 0 : open);

	if (pfile == NULL)
		error = file_not_found;

	SetLogicalOrigin(0);

	return !(pfile == NULL);
}

// ---------------------------------------------------------------------------
//	ファイルがない場合は作成
// ---------------------------------------------------------------------------

bool FileIO::CreateNew(const char* filename)
{
	uint flg = create;

	return Open(filename, flg);
}

// ---------------------------------------------------------------------------
//	ファイルを作り直す
// ---------------------------------------------------------------------------

bool FileIO::Reopen(uint flg)
{
	if (!(flags & open)) return false;
	if ((flags & readonly) && (flg & create)) return false;

	if (flags & readonly) flg |= readonly;

	return Open(path, flg);
}

// ---------------------------------------------------------------------------
//	ファイルを閉じる
// ---------------------------------------------------------------------------

void FileIO::Close()
{
	if (GetFlags() & open)
	{
		if(pfile) {
			fclose(pfile);
			pfile = NULL;
		}
		flags = 0;
	}
}

// ---------------------------------------------------------------------------
//	ファイル殻の読み出し
// ---------------------------------------------------------------------------

/// 파일에서 지정한 크기만큼 데이터를 읽습니다.
///
/// - Parameters:
///   - dest: 읽은 데이터를 저장할 버퍼 포인터
///   - size: 읽을 최대 바이트 수
/// - Returns: 실제로 읽은 바이트 수. 실패하거나 읽은 바이트가 없으면 `-1`
int32 FileIO::Read(void* dest, int32 size)
{
	if (!(GetFlags() & open) || !pfile || !dest || size <= 0) {
		return -1;
	}

	size_t readsize = fread(dest, 1, static_cast<size_t>(size), pfile);
	if (!readsize) {
		return -1;
	}
	return static_cast<int32>(readsize);
}

// ---------------------------------------------------------------------------
//	ファイルへの書き出し
// ---------------------------------------------------------------------------

/// 파일에 지정한 크기만큼 데이터를 기록합니다.
///
/// - Parameters:
///   - dest: 기록할 원본 데이터 버퍼 포인터
///   - size: 기록할 바이트 수
/// - Returns: 실제로 기록한 바이트 수. 실패하거나 기록된 바이트가 없으면 `-1`
int32 FileIO::Write(const void* dest, int32 size)
{
	if (!(GetFlags() & open) || (GetFlags() & readonly) || !pfile || !dest || size <= 0) {
		return -1;
	}

	size_t writtensize = fwrite(dest, 1, static_cast<size_t>(size), pfile);
	if (!writtensize) {
		return -1;
	}
	return static_cast<int32>(writtensize);
}

// ---------------------------------------------------------------------------
//	ファイルをシーク
// ---------------------------------------------------------------------------

bool FileIO::Seek(int32 pos, SeekMethod method)
{
	if (!(GetFlags() & open))
		return false;
	
	int origin;
	switch (method)
	{
	case begin:	
		origin = SEEK_SET; 
		break;
	case current:	
		origin = SEEK_CUR; 
		break;
	case end:		
		origin = SEEK_END; 
		break;
	default:
		return false;
	}

	return fseek(pfile, pos, origin);
}

// ---------------------------------------------------------------------------
//	ファイルの位置を得る
// ---------------------------------------------------------------------------

/// 현재 파일 오프셋 위치를 반환합니다.
///
/// - Returns: 현재 파일 위치(바이트). 닫혀 있으면 `0`, 오류 또는 `int32` 범위 초과 시 `-1`
int32 FileIO::Tellp()
{
	if (!(GetFlags() & open) || !pfile) {
		return 0;
	}

	long pos = ftell(pfile);
	if (pos < 0) {
		return -1;
	}
#if LONG_MAX > 0x7fffffffL
	if (pos > 0x7fffffffL) {
		return -1;
	}
#endif
	return static_cast<int32>(pos);
}

// ---------------------------------------------------------------------------
//	現在の位置をファイルの終端とする
// ---------------------------------------------------------------------------

bool FileIO::SetEndOfFile()
{
	if (!(GetFlags() & open))
		return false;
	return Seek(0, end);
}

#endif	/* SUPPORT_FMGEN */