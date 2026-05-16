#!/usr/bin/env bash
set -Eeuo pipefail

APP_NAME="chrome-audio-record"
DEFAULT_OUTPUT_DIR="${HOME}/Music/chrome-recordings"
DEFAULT_BITRATE="192k"
STATE_ROOT="${XDG_RUNTIME_DIR:-/tmp}/${APP_NAME}"
LOCK_DIR="${STATE_ROOT}/lock"

usage() {
  cat <<'EOF'
Usage:
  chrome-audio-record.sh start [URL] [--output FILE] [--bitrate RATE]
  chrome-audio-record.sh stop
  chrome-audio-record.sh status

Examples:
  chrome-audio-record.sh start https://www.youtube.com
  chrome-audio-record.sh start --output ~/Music/chrome.mp3
  chrome-audio-record.sh stop

The script starts a separate Chrome profile, routes only that Chrome
instance to a virtual PulseAudio/PipeWire sink, records it with ffmpeg,
and loops the audio back to your default speakers/headphones.
EOF
}

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '%s\n' "$*"
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

state_file() {
  printf '%s/%s\n' "$STATE_ROOT" "$1"
}

read_state() {
  local name="$1"
  local path
  path="$(state_file "$name")"
  [[ -r "$path" ]] || return 1
  cat "$path"
}

write_state() {
  local name="$1"
  local value="$2"
  mkdir -p "$STATE_ROOT"
  printf '%s\n' "$value" >"$(state_file "$name")"
}

pid_is_running() {
  local pid="$1"
  [[ -n "$pid" ]] && kill -0 "$pid" >/dev/null 2>&1
}

chrome_profile_pids() {
  local profile_dir="$1"
  [[ -n "$profile_dir" ]] || return 0
  pgrep -f -- "--user-data-dir=${profile_dir}" 2>/dev/null || true
}

kill_chrome_profile() {
  local profile_dir="$1"
  local pid
  [[ -n "$profile_dir" ]] || return 0

  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    kill -TERM "$pid" >/dev/null 2>&1 || true
  done < <(chrome_profile_pids "$profile_dir")

  sleep 1

  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    kill -KILL "$pid" >/dev/null 2>&1 || true
  done < <(chrome_profile_pids "$profile_dir")
}

find_chrome() {
  local candidate
  for candidate in google-chrome google-chrome-stable chromium chromium-browser; do
    if command -v "$candidate" >/dev/null 2>&1; then
      command -v "$candidate"
      return 0
    fi
  done
  return 1
}

is_running() {
  local ffmpeg_pid
  ffmpeg_pid="$(read_state ffmpeg.pid 2>/dev/null || true)"
  pid_is_running "$ffmpeg_pid"
}

expand_path() {
  local path="$1"
  case "$path" in
    \~) printf '%s\n' "$HOME" ;;
    \~/*) printf '%s/%s\n' "$HOME" "${path#~/}" ;;
    *) printf '%s\n' "$path" ;;
  esac
}

default_output_file() {
  local timestamp
  timestamp="$(date +%Y%m%d-%H%M%S)"
  printf '%s/chrome-audio-%s.mp3\n' "$DEFAULT_OUTPUT_DIR" "$timestamp"
}

cleanup_start_failure() {
  local ffmpeg_pid chrome_pid null_module loopback_module profile_dir

  ffmpeg_pid="$(read_state ffmpeg.pid 2>/dev/null || true)"
  chrome_pid="$(read_state chrome.pid 2>/dev/null || true)"
  loopback_module="$(read_state loopback.module 2>/dev/null || true)"
  null_module="$(read_state null.module 2>/dev/null || true)"
  profile_dir="$(read_state chrome.profile 2>/dev/null || true)"

  if pid_is_running "$ffmpeg_pid"; then
    kill -INT "$ffmpeg_pid" >/dev/null 2>&1 || true
  fi
  if pid_is_running "$chrome_pid"; then
    kill -TERM "$chrome_pid" >/dev/null 2>&1 || true
  fi
  kill_chrome_profile "$profile_dir"
  if [[ -n "$loopback_module" ]]; then
    pactl unload-module "$loopback_module" >/dev/null 2>&1 || true
  fi
  if [[ -n "$null_module" ]]; then
    pactl unload-module "$null_module" >/dev/null 2>&1 || true
  fi

  rm -rf "$STATE_ROOT"
}

wait_for_pid_exit() {
  local pid="$1"
  local seconds="${2:-8}"
  local i

  for ((i = 0; i < seconds * 10; i++)); do
    if ! pid_is_running "$pid"; then
      return 0
    fi
    sleep 0.1
  done

  return 1
}

cmd_start() {
  local url="about:blank"
  local output_file=""
  local bitrate="$DEFAULT_BITRATE"
  local chrome_bin sink_name monitor_source profile_dir null_module loopback_module
  local ffmpeg_pid chrome_pid

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --output|-o)
        [[ $# -ge 2 ]] || die "--output requires a file path"
        output_file="$(expand_path "$2")"
        shift 2
        ;;
      --bitrate|-b)
        [[ $# -ge 2 ]] || die "--bitrate requires a value, for example 192k"
        bitrate="$2"
        shift 2
        ;;
      --help|-h)
        usage
        exit 0
        ;;
      --*)
        die "Unknown option: $1"
        ;;
      *)
        url="$1"
        shift
        ;;
    esac
  done

  require_cmd pactl
  require_cmd ffmpeg
  chrome_bin="$(find_chrome)" || die "Chrome/Chromium binary not found"

  mkdir -p "$STATE_ROOT"
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    if is_running; then
      die "A recording is already running. Use: $0 status"
    fi
    rm -rf "$LOCK_DIR"
    mkdir "$LOCK_DIR" || die "Could not create lock directory: $LOCK_DIR"
  fi

  trap cleanup_start_failure ERR INT TERM

  if [[ -z "$output_file" ]]; then
    output_file="$(default_output_file)"
  fi
  mkdir -p "$(dirname "$output_file")"

  sink_name="${APP_NAME//-/_}_$$_sink"
  monitor_source="${sink_name}.monitor"
  profile_dir="/tmp/${APP_NAME}-profile-${USER:-user}"
  write_state chrome.profile "$profile_dir"

  null_module="$(
    pactl load-module module-null-sink \
      "sink_name=${sink_name}" \
      "sink_properties=device.description=${APP_NAME}"
  )"
  write_state null.module "$null_module"
  write_state sink.name "$sink_name"
  write_state monitor.source "$monitor_source"

  loopback_module="$(
    pactl load-module module-loopback \
      "source=${monitor_source}" \
      "sink=@DEFAULT_SINK@" \
      "latency_msec=50"
  )"
  write_state loopback.module "$loopback_module"

  ffmpeg \
    -hide_banner \
    -loglevel warning \
    -y \
    -f pulse \
    -i "$monitor_source" \
    -vn \
    -codec:a libmp3lame \
    -b:a "$bitrate" \
    "$output_file" &
  ffmpeg_pid="$!"
  write_state ffmpeg.pid "$ffmpeg_pid"
  write_state output.file "$output_file"
  write_state bitrate "$bitrate"

  sleep 0.5
  if ! pid_is_running "$ffmpeg_pid"; then
    die "ffmpeg exited before recording started"
  fi

  rm -rf "$profile_dir"
  mkdir -p "$profile_dir"
  PULSE_SINK="$sink_name" "$chrome_bin" \
    --user-data-dir="$profile_dir" \
    --no-first-run \
    --new-window \
    "$url" >/dev/null 2>&1 &
  chrome_pid="$!"
  write_state chrome.pid "$chrome_pid"
  write_state chrome.binary "$chrome_bin"
  write_state started.at "$(date --iso-8601=seconds)"

  trap - ERR INT TERM

  info "Recording started."
  info "Output: $output_file"
  info "Chrome PID: $chrome_pid"
  info "ffmpeg PID: $ffmpeg_pid"
}

cmd_stop() {
  local ffmpeg_pid chrome_pid null_module loopback_module profile_dir output_file

  ffmpeg_pid="$(read_state ffmpeg.pid 2>/dev/null || true)"
  chrome_pid="$(read_state chrome.pid 2>/dev/null || true)"
  loopback_module="$(read_state loopback.module 2>/dev/null || true)"
  null_module="$(read_state null.module 2>/dev/null || true)"
  profile_dir="$(read_state chrome.profile 2>/dev/null || true)"
  output_file="$(read_state output.file 2>/dev/null || true)"

  if pid_is_running "$ffmpeg_pid"; then
    kill -INT "$ffmpeg_pid" >/dev/null 2>&1 || true
    wait_for_pid_exit "$ffmpeg_pid" 10 || kill -TERM "$ffmpeg_pid" >/dev/null 2>&1 || true
  fi

  if pid_is_running "$chrome_pid"; then
    kill -TERM "$chrome_pid" >/dev/null 2>&1 || true
    wait_for_pid_exit "$chrome_pid" 5 || kill -KILL "$chrome_pid" >/dev/null 2>&1 || true
  fi
  kill_chrome_profile "$profile_dir"

  if [[ -n "$loopback_module" ]]; then
    pactl unload-module "$loopback_module" >/dev/null 2>&1 || true
  fi
  if [[ -n "$null_module" ]]; then
    pactl unload-module "$null_module" >/dev/null 2>&1 || true
  fi
  if [[ -n "$profile_dir" && "$profile_dir" == /tmp/${APP_NAME}-profile-* ]]; then
    rm -rf "$profile_dir"
  fi

  rm -rf "$STATE_ROOT"

  if [[ -n "$output_file" ]]; then
    info "Recording stopped."
    info "Output: $output_file"
  else
    info "No active recording state found."
  fi
}

cmd_status() {
  local ffmpeg_pid chrome_pid output_file started_at sink_name monitor_source bitrate
  local profile_dir chrome_pids

  ffmpeg_pid="$(read_state ffmpeg.pid 2>/dev/null || true)"
  chrome_pid="$(read_state chrome.pid 2>/dev/null || true)"
  output_file="$(read_state output.file 2>/dev/null || true)"
  started_at="$(read_state started.at 2>/dev/null || true)"
  sink_name="$(read_state sink.name 2>/dev/null || true)"
  monitor_source="$(read_state monitor.source 2>/dev/null || true)"
  bitrate="$(read_state bitrate 2>/dev/null || true)"
  profile_dir="$(read_state chrome.profile 2>/dev/null || true)"
  chrome_pids="$(chrome_profile_pids "$profile_dir" | paste -sd ' ' - 2>/dev/null || true)"

  if is_running; then
    info "Status: running"
    info "Started: ${started_at:-unknown}"
    info "Output: ${output_file:-unknown}"
    info "Bitrate: ${bitrate:-unknown}"
    info "Sink: ${sink_name:-unknown}"
    info "Monitor: ${monitor_source:-unknown}"
    info "Chrome launcher PID: ${chrome_pid:-unknown}"
    info "Chrome profile PIDs: ${chrome_pids:-unknown}"
    info "ffmpeg PID: ${ffmpeg_pid:-unknown}"
  else
    info "Status: not running"
    if [[ -n "$ffmpeg_pid" || -n "$chrome_pid" ]]; then
      info "Stale state exists. Run '$0 stop' to clean it up."
    fi
  fi
}

main() {
  local command="${1:-}"
  if [[ $# -gt 0 ]]; then
    shift
  fi

  case "$command" in
    start) cmd_start "$@" ;;
    stop) cmd_stop "$@" ;;
    status) cmd_status "$@" ;;
    --help|-h|"")
      usage
      ;;
    *)
      die "Unknown command: $command"
      ;;
  esac
}

main "$@"
