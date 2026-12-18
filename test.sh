#!/bin/zsh
# Runs the unit tests with build files outside OneDrive.
set -euo pipefail
cd "$(dirname "$0")"
swift test --scratch-path "$HOME/Library/Caches/RipRenamer-build" "$@"
