#!/bin/zsh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="$("$root/scripts/build-app.sh")"
open "$app"
