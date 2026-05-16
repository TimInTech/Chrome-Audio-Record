# Browser Audio Record

`browser-audio-record` records audio from your normal, already logged-in
browser. It works by moving matching browser audio streams into a virtual
PulseAudio/PipeWire sink, recording that sink with `ffmpeg`, and looping the
sound back to your default speakers/headphones.

It does not open a fresh Chrome profile. Use the browser you already use.

## One-Click Install

```bash
curl -fsSL https://raw.githubusercontent.com/TimInTech/Chrome-Audio-Record/main/install.sh | bash
```

The installer downloads the script to `~/.local/bin/browser-audio-record`,
makes it executable, and opens this README in your browser.

If `~/.local/bin` is not in your `PATH`, add this to your shell profile:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

## Requirements

- Linux with PulseAudio or PipeWire Pulse compatibility
- `pactl`
- `ffmpeg`
- `curl` or `wget` for the installer

## Usage

1. Open your normal browser.
2. Log in where needed.
3. Start the video/audio playback.
4. Start recording:

```bash
browser-audio-record start
```

Check status:

```bash
browser-audio-record status
```

Stop recording:

```bash
browser-audio-record stop
```

By default, recordings are written to:

```text
~/Music/browser-recordings/browser-audio-YYYYmmdd-HHMMSS.mp3
```

Override the output path or MP3 bitrate:

```bash
browser-audio-record start --output ~/Music/browser.mp3 --bitrate 192k
```

## Supported Browsers

The default matcher records audio streams from common browsers:

- Chrome / Chromium
- Firefox / LibreWolf / Floorp
- Brave
- Edge
- Vivaldi
- Opera

For a custom browser or Electron app, pass a process/name matcher:

```bash
browser-audio-record start --match 'firefox|chrome|brave|my-browser'
```

Only matching browser streams are moved into the recorder. Other system audio
should stay on the normal output.
