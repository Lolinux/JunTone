#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
configuration="${1:-Debug}"
if [[ "$configuration" != Debug && "$configuration" != Release ]]; then
    echo 'Usage: ./Scripts/build.sh [Debug|Release]' >&2
    exit 2
fi
cd "$project_root"
xcodebuild \
    -project JunTone.xcodeproj \
    -scheme JunTone \
    -configuration "$configuration" \
    -destination 'generic/platform=macOS' \
    -derivedDataPath .build \
    ARCHS=arm64 \
    CODE_SIGN_IDENTITY=- \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGNING_REQUIRED=YES \
    build
echo "Application: .build/Build/Products/$configuration/JunTone.app"
