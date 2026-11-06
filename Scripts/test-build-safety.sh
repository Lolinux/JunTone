#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT
fixture_project="$fixture_root/project with spaces"
mkdir -p "$fixture_project/Scripts" "$fixture_root/bin"
cp "$project_root/Scripts/build.sh" "$project_root/Scripts/test.sh" "$fixture_project/Scripts/"
export JUNTONE_TEST_CALLS="$fixture_root/xcode-arguments"
fixture_contents="$fixture_project/.build/Build/Products/Debug/JunTone.app/Contents"
mkdir -p "$fixture_contents/MacOS" "$fixture_contents/_CodeSignature"
printf 'executable' > "$fixture_contents/MacOS/JunTone"
printf 'signature' > "$fixture_contents/_CodeSignature/CodeResources"
printf 'info' > "$fixture_contents/Info.plist"
cat > "$fixture_root/bin/ps" <<'SH'
#!/bin/bash
printf '%s\n' "${JUNTONE_TEST_RUNNING:-}"
SH
cat > "$fixture_root/bin/xcodebuild" <<'SH'
#!/bin/bash
printf '%s\n' "$@" > "$JUNTONE_TEST_CALLS"
if [[ -n "${JUNTONE_TEST_MUTATE:-}" ]]; then
    printf 'changed by test' >> "$JUNTONE_TEST_MUTATE"
fi
SH
cat > "$fixture_root/bin/codesign" <<'SH'
#!/bin/bash
if [[ "$1" == '-d' ]]; then
    if [[ "${JUNTONE_TEST_BAD_ENTITLEMENTS:-}" == 1 ]]; then
        printf '<plist><dict><key>com.apple.security.temporary-exception.files.absolute-path.read-only</key><array><string>/</string></array></dict></plist>'
    else
        printf '<plist><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>'
    fi
fi
exit 0
SH
chmod +x "$fixture_root/bin/ps" "$fixture_root/bin/xcodebuild" "$fixture_root/bin/codesign"
export PATH="$fixture_root/bin:$PATH"
export JUNTONE_TEST_RUNNING="$fixture_contents/MacOS/JunTone"

if bash "$fixture_project/Scripts/build.sh" > "$fixture_root/blocked.log" 2>&1; then
    echo 'FAIL: running Debug app was not protected' >&2; exit 1
fi
[[ ! -e "$JUNTONE_TEST_CALLS" ]]
[[ "$(cat "$fixture_contents/MacOS/JunTone")" == executable ]]
echo 'PASS: refuses to overwrite a running app before invoking Xcode'

bash "$fixture_project/Scripts/build.sh" Release > "$fixture_root/release.log" 2>&1
grep -Fxq Release "$JUNTONE_TEST_CALLS"
echo 'PASS: a running Debug app does not block a separate Release build'

export JUNTONE_TEST_BAD_ENTITLEMENTS=1
if bash "$fixture_project/Scripts/build.sh" Release > "$fixture_root/entitlements.log" 2>&1; then
    echo 'FAIL: test-only entitlements passed the app build check' >&2; exit 1
fi
unset JUNTONE_TEST_BAD_ENTITLEMENTS
echo 'PASS: rejects app artifacts with test-only temporary permissions'

bash "$fixture_project/Scripts/test.sh" > "$fixture_root/isolated.log" 2>&1
grep -Fxq .build/tests "$JUNTONE_TEST_CALLS"
grep -Fxq JUNTONE_APP_BUNDLE_IDENTIFIER=com.juntone.app.testhost "$JUNTONE_TEST_CALLS"
[[ "$(cat "$fixture_contents/MacOS/JunTone")" == executable ]]
echo 'PASS: tests use a separate build directory and app identity, retaining the daily app'

export JUNTONE_TEST_MUTATE="$fixture_contents/MacOS/JunTone"
if bash "$fixture_project/Scripts/test.sh" > "$fixture_root/mutation.log" 2>&1; then
    echo 'FAIL: accidental host mutation was not detected' >&2; exit 1
fi
echo 'PASS: detects accidental modification of the daily app during tests'
echo '5 build-safety regression checks passed.'
