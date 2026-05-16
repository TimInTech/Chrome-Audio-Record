# Chrome Audio Record

`chrome-audio-record.sh` records only the audio from a separate Chrome
instance. It creates a virtual PulseAudio/PipeWire sink, records that sink
with `ffmpeg`, and loops the sound back to the default speakers/headphones.

## Requirements

- Linux with PulseAudio or PipeWire Pulse compatibility
- `pactl`
- `ffmpeg`
- `google-chrome`, `google-chrome-stable`, `chromium`, or `chromium-browser`

## Usage

```bash
chmod +x chrome-audio-record.sh
./chrome-audio-record.sh start https://www.youtube.com
./chrome-audio-record.sh status
./chrome-audio-record.sh stop
```

By default, recordings are written to:

```text
~/Music/chrome-recordings/chrome-audio-YYYYmmdd-HHMMSS.mp3
```

You can override the output path or MP3 bitrate:

```bash
./chrome-audio-record.sh start https://example.com --output ~/Music/example.mp3 --bitrate 192k
```
