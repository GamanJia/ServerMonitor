#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_APPS=1
LAUNCH_AFTER=1

for arg in "$@"; do
  case "$arg" in
    --local-only)
      INSTALL_APPS=0
      ;;
    --no-launch)
      LAUNCH_AFTER=0
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./install.sh [options]

Builds ServerMonitor.app natively with zero third-party dependencies,
copies it to /Applications (unless --local-only), and launches it.

Options:
  --local-only   Build ./ServerMonitor.app without copying to /Applications
  --no-launch    Do not launch ServerMonitor.app after building
  -h, --help     Show this help message
EOF
      exit 0
      ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "Error: ServerMonitor is a native macOS application." >&2
  exit 1
fi

if ! command -v swift >/dev/null 2>&1; then
  echo "Error: Swift toolchain not found." >&2
  echo "Please install Xcode Command Line Tools first:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

"$ROOT_DIR/build_app.sh"

TARGET_APP="$ROOT_DIR/ServerMonitor.app"

if [ "$INSTALL_APPS" -eq 1 ]; then
  if [ -w "/Applications" ]; then
    echo "Installing to /Applications/ServerMonitor.app..."
    rm -rf "/Applications/ServerMonitor.app"
    cp -R "$ROOT_DIR/ServerMonitor.app" "/Applications/ServerMonitor.app"
    TARGET_APP="/Applications/ServerMonitor.app"
  else
    echo "Note: /Applications is not writable; keeping app at $TARGET_APP"
  fi
fi

echo ""
echo "ServerMonitor is ready: $TARGET_APP"

if [ "$LAUNCH_AFTER" -eq 1 ]; then
  echo "Launching ServerMonitor..."
  open "$TARGET_APP"
fi
