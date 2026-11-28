#!/usr/bin/env bash
# Render one Quarto document with a timestamped log in logs/ (see run_logged.sh). Detached:
#   RENDER_LD_LIBRARY_PATH="$LD_LIBRARY_PATH" screen -dmS <stock>-validate ./render.sh docs/sdmtmb/validation/<stock>-5-validate.qmd -P key:value
# (with DOCS_DIR "docs/benchmark" the path starts docs/benchmark/)
# Usage: ./render.sh <document.qmd> [extra quarto args]
set -u
if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <document.qmd> [extra quarto args]" >&2
  exit 2
fi
qmd="$1"; shift
label="$(basename "$qmd" .qmd | tr -c 'A-Za-z0-9_.\n-' '_')"
exec "$(dirname "$0")/run_logged.sh" "$label" quarto render "$qmd" "$@"
