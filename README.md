# micbridge

Use the microphone of one Mac as the microphone of another Mac, over any IP
link (LAN, Tailscale, SSH tunnel). Built for the case: a MacBook with a good
mic, a Mac mini on the desk, and apps on the mini that want an input.

    MacBook mic -> miccap -> micserver (TCP) -> micplay -> virtual device -> apps

No cloud, no account, ~100 lines of Swift and Python.

## Why this exists

Sharing keyboard and mouse between Macs is solved (Deskflow, Synergy).
Sharing audio is not: macOS gives no built-in way to expose another Mac's
microphone as an input device.

The hard part is not transport, it is permission. A process without
microphone permission does not get an error, it gets pure digital silence.
Every capture API (AVAudioEngine tap, AVAudioRecorder, AVCaptureSession)
returns zeros, and processes started over SSH get no permission prompt at
all. The capture side therefore has to run inside an app the user has
already allowed to use the microphone (a terminal app works, Ghostty was
tested; Terminal.app was not granted).

## Requirements

- macOS on both Macs, Swift toolchain (Xcode Command Line Tools)
- `python3` (ships with the Command Line Tools)
- A loopback audio driver on the receiving Mac, so the stream becomes a
  device other apps can select: BlackHole 2ch is the tested one

## Install

### Capturing Mac

    git clone <this repo> ~/micbridge
    cd ~/micbridge
    make

Grant microphone access to the terminal app you will use, then start the
server from inside that app:

    scripts/start-server.sh

To run it at login, edit `launchd/com.micbridge.server.plist` (replace
`__HOME__`) and load it.

### Receiving Mac

Install BlackHole (needs admin rights, the installer asks for the password):

    brew install --cask blackhole-2ch
    sudo killall coreaudiod      # makes the new device appear

Then pull the stream into it:

    MIC_HOST=<capturing-mac-ip> scripts/start-client.sh

Pick `BlackHole 2ch` as the microphone in Zoom, Meet, or any other app.

## Verify

Play something on the capturing Mac, then record from the device on the
receiving one:

    make
    build/miccheck "BlackHole 2ch" 3

A real voice prints a peak around 0.2 to 0.4. `peak: 0.0` means silence,
which almost always means the capture side lacks microphone permission.

## Wire format

Raw PCM, signed 16-bit little endian, 48 kHz, mono, no header, TCP port 8765.
One connection per listener, the server fans out to all of them and drops
oldest audio for clients that fall behind, so latency stays bounded.

## Files

    capture/miccap.swift    default input -> PCM on stdout
    capture/micserver.py    runs miccap, fans chunks out to TCP clients
    player/micplay.swift    PCM on stdin -> named output device (AUHAL, bounded ring buffer)
    tools/miccheck.swift    records N seconds from a named device, prints peak
    scripts/                start helpers
    launchd/                LaunchAgent templates

## Notes

- The receiving Mac sees the stream as a normal input device, so any app
  works, but audio playing on the receiving Mac does not leak into it.
- The capture is resampled to 48 kHz mono, which is what every conferencing
  app wants anyway.
- One-way only. Two-way would need a second stream in the other direction.

## Player design

`micplay` talks to the output device through AUHAL directly and moves audio
through a fixed-size planar ring buffer (one second, `channels * sampleRate`
floats) shared between the stdin thread and the realtime render callback.
Memory is a few MB and stays flat for as long as the stream runs; the ring
drops the oldest audio when the writer outruns the device, and logs a line
every 30 s with buffered frames, drops and underruns.

The earlier AVAudioEngine + AVAudioPlayerNode version allocated two new
`AVAudioPCMBuffer`s per 20 ms chunk and kept every scheduled buffer alive,
so a long-running bridge grew past 5 GB of RAM. Do not go back to
AVAudioPlayerNode for a never-ending stream.

## License

MIT
