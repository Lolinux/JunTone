#!/bin/bash
# Generated silent FLAC hard links for interaction checks, not a real music library.
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture_count="${1:-10000}"
if [[ ! "$fixture_count" =~ ^[0-9]+$ ]] || ((fixture_count < 1 || fixture_count > 50000)); then
    echo 'Usage: ./Scripts/make-import-fixtures.sh [count: 1-50000]' >&2
    exit 2
fi
scratch="$project_root/.build/import-interaction"
mkdir -p "$scratch"
python3 - "$scratch" <<'PY'
import sys, wave
from pathlib import Path
with wave.open(str(Path(sys.argv[1]) / 'generated.wav'), 'wb') as output:
    output.setnchannels(2)
    output.setsampwidth(2)
    output.setframerate(44100)
    output.writeframes(bytes(44100))
PY
afconvert -f flac -d flac "$scratch/generated.wav" "$scratch/generated.flac"
python3 - "$scratch" "$fixture_count" <<'PY'
import os, sys
from pathlib import Path
scratch = Path(sys.argv[1])
count = int(sys.argv[2])
destination = scratch / f'生成样本-{count}'
destination.mkdir(exist_ok=True)
for index in range(count):
    target = destination / f'交互验证样本 {index + 1:05}.flac'
    if not target.exists():
        os.link(scratch / 'generated.flac', target)
print(f'Generated {count} silent FLAC paths for interaction validation: {destination}')
PY
