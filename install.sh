#!/usr/bin/env bash
set -Eeuo pipefail

REPO_URL="https://github.com/TimInTech/Chrome-Audio-Record"
RAW_URL="https://raw.githubusercontent.com/TimInTech/Chrome-Audio-Record/main/chrome-audio-record.sh"
INSTALL_DIR="${HOME}/.local/bin"
INSTALL_PATH="${INSTALL_DIR}/browser-audio-record"

need_cmd() {
  command -v "$1" >/dev/null 2>&1
}

download() {
  if need_cmd curl; then
    curl -fsSL "$RAW_URL"
  elif need_cmd wget; then
    wget -qO- "$RAW_URL"
  else
    printf 'Error: curl or wget is required for installation.\n' >&2
    exit 1
  fi
}

mkdir -p "$INSTALL_DIR"
download >"$INSTALL_PATH"
chmod +x "$INSTALL_PATH"

case ":${PATH}:" in
  *":${INSTALL_DIR}:"*) ;;
  *)
    printf 'Note: %s is not in PATH. Add this to your shell profile:\n' "$INSTALL_DIR"
    # shellcheck disable=SC2016
    printf '  export PATH="$HOME/.local/bin:$PATH"\n'
    ;;
esac

printf 'Installed: %s\n' "$INSTALL_PATH"
printf 'Command: browser-audio-record\n'

if need_cmd xdg-open; then
  xdg-open "${REPO_URL}#readme" >/dev/null 2>&1 || true
elif need_cmd sensible-browser; then
  sensible-browser "${REPO_URL}#readme" >/dev/null 2>&1 || true
else
  printf 'Readme: %s#readme\n' "$REPO_URL"
fi
