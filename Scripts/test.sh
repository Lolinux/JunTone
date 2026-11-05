#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
xcodebuild \
    -project JunTone.xcodeproj \
    -scheme JunTone \
    -configuration Debug \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath .build \
    ARCHS=arm64 \
    CODE_SIGN_IDENTITY=- \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGNING_REQUIRED=YES \
    test
