# ios-screen-record

Records the screen of a USB-connected iPhone from the Mac side (like QuickTime), at full resolution with every animation. Nothing has to be tapped on the phone. mobilecli can't record a real iPhone without an on-device broadcast prompt, so mobile-mcp's `mobile_start_screen_recording` / `mobile_stop_screen_recording` use this tool for real iPhones on macOS. Android devices and simulators still record through mobilecli.

## Build

```bash
npm run build:ios-screen-record   # from the repository root
# or: swift build -c release      # from this folder; binary: .build/release/ios-screen-record
```

mobile-mcp looks for the binary at `ios-screen-record/.build/release/ios-screen-record` and asks for this build when it's missing.

## Use on its own

```bash
ios-screen-record --list
ios-screen-record --udid <udid or device name> --duration 10 -o ~/Desktop/flow.mp4
ios-screen-record --udid <udid> -o flow.mp4 &   # record until stopped
kill -INT $!                                     # stop and save
```

- `recording started (WxH)` goes to stderr when the first frame arrives; start the interaction after it.
- The saved path goes to stdout. `.mp4` (default) or `.mov`, H.264.

## Things to know

- **The iPhone screen must be awake.** A sleeping iPhone sends no video and the tool fails after 15 s. Wake it first: press HOME, then swipe up from the bottom edge (on a 390×844 pt iPhone, `mobile_swipe_on_screen` up from 195,835 with distance 585) to get past the lock screen.
- **Starting the capture and ending the process briefly reconnect the iPhone's USB link.** A mobilecli daemon running across the reconnect keeps a dead tunnel and its commands hang. mobile-mcp handles this: after the first frame and after the recorder exits it force-kills the daemon and waits until a fresh one answers, which adds a few seconds to start and stop. Used on its own, kill it yourself after starting and after stopping: `pkill -9 -f 'mobilecli-darwin-[a-z0-9]+ daemon'`.
- **iPhones send frames only when the screen changes**, so the video has a variable frame rate. On stop the last frame is repeated, so the length is right.
- **Camera permission:** macOS treats iPhone screen capture as camera use. The app that runs mobile-mcp (the terminal, or the app hosting Claude Code) needs Camera access in System Settings › Privacy & Security › Camera.
- **Sandboxes:** it needs camera access and the iPhone's screen device, so it can't run inside a sandbox that blocks them (like Claude Code's Bash sandbox). MCP servers run outside that sandbox.
- The status bar shows 9:41 with full battery while capturing; that's iOS's capture mode.
