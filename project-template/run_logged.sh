#!/usr/bin/env bash
# Run one long job with a timestamped log in logs/, and exit with the job's status. Shared by
# the index-wise, spict-wise and gadget-wise project templates; made to run detached:
#   RENDER_LD_LIBRARY_PATH="$LD_LIBRARY_PATH" screen -dmS <name> ./run_logged.sh <label> <command> [args]
# Examples:
#   ./run_logged.sh <stock>-validate quarto render docs/sdmtmb/validation/<stock>-5-validate.qmd
#   ./run_logged.sh render Rscript docs/render.R
#   ./run_logged.sh M03 Rscript run_scripts/_RUN_WITH.R 'base_dir <- "20261030_model_M03"'
# Without screen: nohup ./run_logged.sh <label> <command> [args] < /dev/null > /dev/null 2>&1 &
# <label> names the log file: letters, digits, '_', '-' and '.' only.
set -u
if [ "$#" -lt 2 ]; then
  echo "Usage: $0 <label> <command> [args]" >&2
  exit 2
fi
label="$1"; shift
case "$label" in
  *[!A-Za-z0-9_.-]*|'') echo "run_logged.sh: label may contain only letters, digits, '_', '-' and '.'" >&2; exit 2 ;;
esac
cd "$(dirname "$0")" || exit 1
mkdir -p logs
log="logs/$label-$(date +%Y%m%d-%H%M%S).log"

# A UTF-8 locale is required: without it Norwegian letters, Greek table headers and em dashes
# in captions are written as <U+00E5>-style escapes.
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
# Servers that keep Quarto in a user-local folder or R in an environment module: adjust here.
export PATH="$HOME/local/bin:$PATH"

# screen is setgid on many servers, so the dynamic loader drops LD_LIBRARY_PATH inside it and
# sf cannot load libgdal ("Required R package(s) are missing: sf, ..."). Carry the value in
# RENDER_LD_LIBRARY_PATH, which screen keeps. Without it, the value seen by the last run outside
# screen (logs/.ld_library_path) is used.
if [ -n "${RENDER_LD_LIBRARY_PATH:-}" ]; then
  export LD_LIBRARY_PATH="$RENDER_LD_LIBRARY_PATH"
elif [ -z "${LD_LIBRARY_PATH:-}" ] && [ -s logs/.ld_library_path ]; then
  export LD_LIBRARY_PATH="$(cat logs/.ld_library_path)"
fi
[ -n "${LD_LIBRARY_PATH:-}" ] && printf '%s' "$LD_LIBRARY_PATH" > logs/.ld_library_path

echo "Running $* -> $log"
{
  echo "host: $(hostname)  start: $(date)  commit: $(git rev-parse --short HEAD 2>/dev/null)"
  echo "R: $(command -v R)  quarto: $(command -v quarto)"
  echo "command: $*"
  "$@"
  status=$?
  echo "end: $(date)  exit: $status"
} > "$log" 2>&1  # a { } group runs in this shell, so $status is still set below
exit "$status"
