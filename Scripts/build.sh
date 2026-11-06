#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
configuration="${1:-Debug}"
if [[ "$configuration" != Debug && "$configuration" != Release ]]; then
    echo 'Usage: ./Scripts/build.sh [Debug|Release]' >&2
    exit 2
fi
cd "$project_root"
app_path="$project_root/.build/Build/Products/$configuration/JunTone.app"
app_executable="$app_path/Contents/MacOS/JunTone"
# Replacing/re-signing a running sandbox app can invalidate its file grants.
while IFS= read -r process_path; do
    if [[ "$process_path" == "$app_executable" ]]; then
        echo '请先完全退出正在运行的钧天，再构建或运行新版本；避免覆盖运行中应用的签名和目录授权。' >&2
        exit 1
    fi
done < <(ps -axo comm=)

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
codesign --verify --deep --strict "$app_path"
signed_entitlements="$(codesign -d --entitlements :- "$app_path" 2>/dev/null)"
if [[ "$signed_entitlements" == *com.apple.security.temporary-exception.* ]]; then
    echo '构建产物含测试临时权限，请退出应用并清理该配置的构建产物后重新构建；不可用于日常运行或沙盒验收。' >&2
    exit 1
fi
echo "Application: .build/Build/Products/$configuration/JunTone.app"
