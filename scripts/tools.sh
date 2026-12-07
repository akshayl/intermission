# Finds the Swift compiler and macOS SDK: Apple's Command Line Tools, else Xcode.
# INTERMISSION_SWIFTC and INTERMISSION_SDK choose others. Changes no system setting.
tools=/Library/Developer/CommandLineTools
compiler="${INTERMISSION_SWIFTC:-}" sdk="${INTERMISSION_SDK:-}"
if [ -z "$compiler" ]; then
  if [ -x "$tools/usr/bin/swiftc" ] && [ -d "$tools/SDKs/MacOSX.sdk" ]; then
    compiler="$tools/usr/bin/swiftc"; sdk="${sdk:-$tools/SDKs/MacOSX.sdk}"
  else
    compiler="$(xcrun --find swiftc 2>/dev/null || true)"
  fi
fi
[ -n "$sdk" ] || sdk="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
if [ ! -x "$compiler" ] || [ ! -d "$sdk" ]; then
  echo "Apple's Command Line Tools are needed. Install them with: xcode-select --install" >&2
  exit 1
fi
target="$(uname -m)-apple-macosx13.0"
