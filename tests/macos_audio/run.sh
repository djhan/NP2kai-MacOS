#!/bin/sh
# macOS 오디오 출력 검사. 출력 장치가 필요하지만 소리는 나지 않는다.
# 사용법: sh tests/macos_audio/run.sh [thread|address]
set -e
cd "$(dirname "$0")/../.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
sanitize=${1:+-fsanitize=$1}
include="-DNP2_MACOS_NATIVE=1 -DOSLANG_UTF8 -DOSLINEBREAK_LF -DSUPPORT_SMPU98 -I. -Isdl/macos/np2kai -Isdl -Icommon -Ii386c -Ii386c/ia32 -Iio -Isound -Imem -Icbus -Ithird_party/nuked-sc55"
clang $sanitize -g -O1 -w $include tests/macos_audio/test_soundmng.c -framework AudioToolbox -o "$output/test_soundmng" &
soundmng=$!
for source in third_party/nuked-sc55/core/*.cpp; do
	clang++ $sanitize -g -O2 -w -std=c++17 -Ithird_party/nuked-sc55/core -c "$source" -o "$output/$(basename "$source").o"
done
clang $sanitize -g -O1 -w -fobjc-arc $include tests/macos_audio/test_sc55.m "$output"/*.o -lc++ \
	-framework Cocoa -framework AVFoundation -o "$output/test_sc55"
wait $soundmng
"$output/test_soundmng"
"$output/test_sc55"
