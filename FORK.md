# About this fork

A fork of [mobile-next/mobile-mcp](https://github.com/mobile-next/mobile-mcp) that records real iPhones from the Mac side. The changes live on `fork-main`, the default branch, rebased on upstream `main`. `main` stays an unchanged copy of upstream.

## What's different

- `mobile_start_screen_recording` / `mobile_stop_screen_recording` use [ios-screen-record](ios-screen-record/README.md) for real iPhones on macOS, so no prompt has to be accepted on the phone. Android devices and simulators still record through mobilecli.
- On an iPhone, start returns only after the first frame has arrived. A sleeping iPhone fails after about 20 s with a clear error instead of producing an empty recording.
- `mobile_swipe_on_screen` without a start point keeps an iOS swipe within 60% of the screen. The upstream 400-point swipe starts at x = -5 on a 390-point-wide iPhone, which mobilecli reads as a flag.

## Set up

```bash
npm ci
npm run build
npm run build:ios-screen-record
```

Register it as an MCP server with `node <repo>/lib/index.js` as the command.

## Update to the latest upstream

```bash
git fetch upstream
git push origin upstream/main:main
git rebase upstream/main fork-main
git push --force-with-lease origin fork-main
npm ci && npm run build && npm run build:ios-screen-record
```
