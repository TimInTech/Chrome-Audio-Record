#!/usr/bin/env bash
set -Eeuo pipefail

APP_NAME="browser-audio-record"
DEFAULT_OUTPUT_DIR="${HOME}/Music/browser-recordings"
DEFAULT_BITRATE="192k"
DEFAULT_BROWSER_MATCH='(chrome|chromium|firefox|brave|edge|msedge|vivaldi|opera|librewolf|floorp)'
STATE_ROOT="${XDG_RUNTIME_DIR:-/tmp}/${APP_NAME}"
LOCK_DIR="${STATE_ROOT}/lock"

usage() {
  cat <<'EOF'
Usage:
  browser-audio-record start [--output FILE] [--bitrate RATE] [--match REGEX]
  browser-audio-record stop
  browser-audio-record status

Examples:
  browser-audio-record start
  browser-audio-record start --output ~/Music/browser.mp3
  browser-audio-record start --match 'firefox|chrome|brave'
  browser-audio-record stop

Start your normal browser first, then start playback, then run this tool.
It records matching browser audio streams and keeps the sound audible through
your default speakers/headphones.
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
  printf '%s/browser-audio-%s.mp3\n' "$DEFAULT_OUTPUT_DIR" "$timestamp"
}

sanitize() {
  tr '[:upper:]' '[:lower:]'
}

sink_input_rows() {
  pactl list sink-inputs | awk '
    /^Sink Input #/ {
      if (index != "") print index "\t" sink "\t" binary "\t" app
      index=$3
      sub(/^#/, "", index)
      sink=""
      binary=""
      app=""
      next
    }
    /^[[:space:]]*Sink:/ {
      sink=$2
      next
    }
    /application.process.binary =/ {
      value=$0
      sub(/^.*application.process.binary = "/, "", value)
      sub(/"$/, "", value)
      binary=value
      next
    }
    /application.name =/ {
      value=$0
      sub(/^.*application.name = "/, "", value)
      sub(/"$/, "", value)
      app=value
      next
    }
    END {
      if (index != "") print index "\t" sink "\t" binary "\t" app
    }
  '
}

sink_index_by_name() {
  local sink_name="$1"
  pactl list short sinks | awk -v name="$sink_name" '$2 == name { print $1; exit }'
}

remember_original_sink() {
  local input_id="$1"
  local original_sink="$2"
  local moved_file
  moved_file="$(state_file moved-inputs.tsv)"
  touch "$moved_file"

  if ! awk -F '\t' -v id="$input_id" '$1 == id { found=1 } END { exit found ? 0 : 1 }' "$moved_file"; then
    printf '%s\t%s\n' "$input_id" "$original_sink" >>"$moved_file"
  fi
}

route_matching_inputs_once() {
  local sink_name="$1"
  local target_sink_id="$2"
  local match_regex="$3"
  local moved=0
  local input_id input_sink binary app haystack

  while IFS=$'\t' read -r input_id input_sink binary app; do
    [[ -n "$input_id" ]] || continue
    [[ "$input_sink" != "$target_sink_id" ]] || continue

    haystack="$(printf '%s %s\n' "$binary" "$app" | sanitize)"
    if [[ "$haystack" =~ $match_regex ]]; then
      remember_original_sink "$input_id" "$input_sink"
      if pactl move-sink-input "$input_id" "$sink_name" >/dev/null 2>&1; then
        moved=$((moved + 1))
      fi
    fi
  done < <(sink_input_rows)

  return 0
}

router_loop() {
  local sink_name="$1"
  local target_sink_id="$2"
  local match_regex="$3"

  while true; do
    route_matching_inputs_once "$sink_name" "$target_sink_id" "$match_regex" || true
    sleep 1
  done
}

restore_inputs() {
  local moved_file input_id original_sink
  moved_file="$(state_file moved-inputs.tsv)"
  [[ -r "$moved_file" ]] || return 0

  while IFS=$'\t' read -r input_id original_sink; do
    [[ -n "$input_id" && -n "$original_sink" ]] || continue
    pactl move-sink-input "$input_id" "$original_sink" >/dev/null 2>&1 || true
  done <"$moved_file"
}

count_moved_inputs() {
  local moved_file
  moved_file="$(state_file moved-inputs.tsv)"
  if [[ -r "$moved_file" ]]; then
    wc -l <"$moved_file"
  else
    printf '0\n'
  fi
}

cleanup_start_failure() {
  local ffmpeg_pid router_pid null_module loopback_module

  ffmpeg_pid="$(read_state ffmpeg.pid 2>/dev/null || true)"
  router_pid="$(read_state router.pid 2>/dev/null || true)"
  loopback_module="$(read_state loopback.module 2>/dev/null || true)"
  null_module="$(read_state null.module 2>/dev/null || true)"

  if pid_is_running "$router_pid"; then
    kill -TERM "$router_pid" >/dev/null 2>&1 || true
  fi
  if pid_is_running "$ffmpeg_pid"; then
    kill -INT "$ffmpeg_pid" >/dev/null 2>&1 || true
  fi
  restore_inputs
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
  local output_file=""
  local bitrate="$DEFAULT_BITRATE"
  local match_regex="$DEFAULT_BROWSER_MATCH"
  local sink_name target_sink_id monitor_source null_module loopback_module
  local ffmpeg_pid router_pid initial_matches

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
      --match|-m)
        [[ $# -ge 2 ]] || die "--match requires a regular expression"
        match_regex="$(printf '%s\n' "$2" | sanitize)"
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
        die "Unexpected argument: $1"
        ;;
    esac
  done

  require_cmd pactl
  require_cmd ffmpeg
  require_cmd awk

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

  null_module="$(
    pactl load-module module-null-sink \
      "sink_name=${sink_name}" \
      "sink_properties=device.description=${APP_NAME}"
  )"
  write_state null.module "$null_module"
  write_state sink.name "$sink_name"
  target_sink_id="$(sink_index_by_name "$sink_name")"
  [[ -n "$target_sink_id" ]] || die "Could not resolve virtual sink index"
  write_state sink.index "$target_sink_id"
  write_state monitor.source "$monitor_source"
  write_state match.regex "$match_regex"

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

  route_matching_inputs_once "$sink_name" "$target_sink_id" "$match_regex" || true
  initial_matches="$(count_moved_inputs)"

  router_loop "$sink_name" "$target_sink_id" "$match_regex" &
  router_pid="$!"
  write_state router.pid "$router_pid"
  write_state started.at "$(date --iso-8601=seconds)"

  trap - ERR INT TERM

  info "Recording started."
  info "Output: $output_file"
  info "Match regex: $match_regex"
  info "Moved browser streams: $initial_matches"
  info "ffmpeg PID: $ffmpeg_pid"
  info "Router PID: $router_pid"
  if [[ "$initial_matches" == "0" ]]; then
    info "No browser stream was active yet. Start playback in your browser; it will be picked up automatically."
  fi
}

cmd_stop() {
  local ffmpeg_pid router_pid null_module loopback_module output_file

  ffmpeg_pid="$(read_state ffmpeg.pid 2>/dev/null || true)"
  router_pid="$(read_state router.pid 2>/dev/null || true)"
  loopback_module="$(read_state loopback.module 2>/dev/null || true)"
  null_module="$(read_state null.module 2>/dev/null || true)"
  output_file="$(read_state output.file 2>/dev/null || true)"

  if pid_is_running "$router_pid"; then
    kill -TERM "$router_pid" >/dev/null 2>&1 || true
    wait_for_pid_exit "$router_pid" 3 || kill -KILL "$router_pid" >/dev/null 2>&1 || true
  fi

  restore_inputs

  if pid_is_running "$ffmpeg_pid"; then
    kill -INT "$ffmpeg_pid" >/dev/null 2>&1 || true
    wait_for_pid_exit "$ffmpeg_pid" 10 || kill -TERM "$ffmpeg_pid" >/dev/null 2>&1 || true
  fi

  if [[ -n "$loopback_module" ]]; then
    pactl unload-module "$loopback_module" >/dev/null 2>&1 || true
  fi
  if [[ -n "$null_module" ]]; then
    pactl unload-module "$null_module" >/dev/null 2>&1 || true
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
  local ffmpeg_pid router_pid output_file started_at sink_name monitor_source bitrate match_regex moved_count

  ffmpeg_pid="$(read_state ffmpeg.pid 2>/dev/null || true)"
  router_pid="$(read_state router.pid 2>/dev/null || true)"
  output_file="$(read_state output.file 2>/dev/null || true)"
  started_at="$(read_state started.at 2>/dev/null || true)"
  sink_name="$(read_state sink.name 2>/dev/null || true)"
  monitor_source="$(read_state monitor.source 2>/dev/null || true)"
  bitrate="$(read_state bitrate 2>/dev/null || true)"
  match_regex="$(read_state match.regex 2>/dev/null || true)"
  moved_count="$(count_moved_inputs)"

  if is_running; then
    info "Status: running"
    info "Started: ${started_at:-unknown}"
    info "Output: ${output_file:-unknown}"
    info "Bitrate: ${bitrate:-unknown}"
    info "Match regex: ${match_regex:-unknown}"
    info "Moved browser streams: ${moved_count:-0}"
    info "Sink: ${sink_name:-unknown}"
    info "Monitor: ${monitor_source:-unknown}"
    info "ffmpeg PID: ${ffmpeg_pid:-unknown}"
    info "Router PID: ${router_pid:-unknown}"
  else
    info "Status: not running"
    if [[ -n "$ffmpeg_pid" || -n "$router_pid" ]]; then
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
