#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/tools.sh
mkdir -p .build/ModuleCache
# The same target as build.sh: it decides how macOS draws the controls, so the renders
# are what the app shows.
"$compiler" -swift-version 5 -parse-as-library -sdk "$sdk" -target "$target" \
  -module-cache-path .build/ModuleCache $(ls Sources/*.swift | grep -v /main.swift) Tests/WorkerTests.swift \
  -o .build/worker-tests
# A home folder of their own: the tests never read or write your settings, saves or
# projects, and don't depend on them.
home="$(mktemp -d)"
trap 'rm -rf "$home"' EXIT
mkdir -p "$home/Library/Application Support/Intermission" "$home/code" \
  "$home/work/"{api,mobile} "$home/projects/"{billing,docs,editor,intermission,ops}
echo '{"version": 1, "providers": {}, "rejoinCommands": ["hop"]}' > "$home/Library/Application Support/Intermission/settings.json"
CFFIXED_USER_HOME="$home" .build/worker-tests "$@"
python3 -m unittest Tests/test_session_control.py Tests/test_setup.py
