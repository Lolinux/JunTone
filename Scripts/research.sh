#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
scratch=.build/research
fixtures="$scratch/audio-fixtures"
mkdir -p "$fixtures"

# All generated media and databases stay in ignored scratch space.
python3 - "$fixtures" <<'PY'
import math
import struct
import sys
import wave
from pathlib import Path

directory = Path(sys.argv[1])
for bits in (16, 24):
    samples = bytearray()
    for index in range(44100 * 3):
        amplitude = int(math.sin(2 * math.pi * 440 * index / 44100) * ((1 << (bits - 1)) - 1) * 0.1)
        encoded = struct.pack('<h', amplitude) if bits == 16 else amplitude.to_bytes(3, 'little', signed=True)
        samples.extend(encoded * 2)
    with wave.open(str(directory / f'中文 测试 & PCM{bits}.wav'), 'wb') as output:
        output.setnchannels(2)
        output.setsampwidth(bits // 8)
        output.setframerate(44100)
        output.writeframes(samples)
PY

for bits in 16 24; do
    afconvert -f flac -d flac "$fixtures/中文 测试 & PCM$bits.wav" "$fixtures/FLAC$bits.flac"
done
afconvert -f m4af -d aac -b 256000 "$fixtures/中文 测试 & PCM16.wav" "$fixtures/AAC.m4a"
afconvert -f m4af -d alac "$fixtures/中文 测试 & PCM24.wav" "$fixtures/ALAC.m4a"

xcrun swiftc -swift-version 6 -target arm64-apple-macos26.0 -parse-as-library Research/AudioProbe.swift -o "$scratch/audio-probe"
audio_paths=("$fixtures/中文 测试 & PCM16.wav" "$fixtures/中文 测试 & PCM24.wav" "$fixtures/FLAC16.flac" "$fixtures/FLAC24.flac" "$fixtures/AAC.m4a" "$fixtures/ALAC.m4a")
if [[ $# -eq 1 ]]; then
    if [[ "${1##*.}" != mp3 && "${1##*.}" != MP3 ]]; then
        echo 'Optional argument must be an MP3 file' >&2
        exit 2
    fi
    audio_paths+=("$1")
elif [[ $# -gt 1 ]]; then
    echo 'Usage: ./Scripts/research.sh [optional-local.mp3]' >&2
    exit 2
else
    echo 'SKIP MP3: supply a local MP3 path to verify it; no automatic music downloads'
fi
"$scratch/audio-probe" "${audio_paths[@]}"

xcrun swiftc -swift-version 6 -target arm64-apple-macos26.0 -parse-as-library Research/StorageProbe.swift -o "$scratch/storage-probe"
"$scratch/storage-probe" "$scratch"
