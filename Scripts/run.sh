#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$project_root/Scripts/build.sh" Debug
open "$project_root/.build/Build/Products/Debug/JunTone.app"
