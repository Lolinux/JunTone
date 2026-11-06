#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
# XCTest re-signs its host with test-only entitlements. Never use the daily app's
# build directory, even when the source and configuration are otherwise identical.
app_contents="$project_root/.build/Build/Products/Debug/JunTone.app/Contents"
app_stamp=""
if [[ -f "$app_contents/MacOS/JunTone" ]]; then
    app_stamp="$(shasum -a 256 "$app_contents/MacOS/JunTone" "$app_contents/_CodeSignature/CodeResources" "$app_contents/Info.plist")"
fi
xcodebuild \
    -project JunTone.xcodeproj \
    -scheme JunTone \
    -configuration Debug \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath .build/tests \
    ARCHS=arm64 \
    JUNTONE_APP_BUNDLE_IDENTIFIER=com.juntone.app.testhost \
    CODE_SIGN_IDENTITY=- \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGNING_REQUIRED=YES \
    test
if [[ -n "$app_stamp" ]]; then
    after_stamp="$(shasum -a 256 "$app_contents/MacOS/JunTone" "$app_contents/_CodeSignature/CodeResources" "$app_contents/Info.plist")"
    if [[ "$app_stamp" != "$after_stamp" ]]; then
        echo '测试修改了日常应用的可执行文件或签名，请检查测试构建目录隔离。' >&2
        exit 1
    fi
    echo '日常应用可执行文件、签名与 Info.plist 保持不变。'
fi
