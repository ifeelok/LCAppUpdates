# LCAppUpdates

[中文](README.md) | [English](README.en.md)

A LiveContainer UIAddOn that does one thing: check installed guest apps for updates.

It reads the AltStore sources you already added in LiveContainer, compares them against installed app versions, and lists apps with newer versions in an "Updates" tab with a badge count. Tapping Update downloads the IPA and hands it to LiveContainer's official install flow. Supports queued update-all, ignoring a specific version, and pull-to-refresh. Checks run on launch and when returning to the foreground (sources are not refetched within 30 minutes).

No source browsing, no silent overwrite installs — that is a full source manager's job. This add-on only handles updates.

## Installation

Requires a LiveContainer nightly with Add-on / plugin management support.

1. Download `LCAppUpdates.dylib` from [Releases](https://github.com/ifeelok/LCAppUpdates/releases)
2. Place it in LiveContainer's `Documents/Tweaks/UIAddOns/`
3. Sign it in LiveContainer and enable it under Settings → Plugin Management
4. Fully quit and reopen LiveContainer; an "Updates" tab should appear

## Notes

- Update sources are the ones you already added in LC (`LCAltStoreSourceURLs`); the add-on does not manage its own source list.
- The installed list uses the official Add-on channel (`LCUITweakHelper.apps()`), falling back to scanning `Documents/Applications` on older builds.
- If several sources offer a newer version of the same app, the highest version wins.
- Swipe left to ignore a version; higher versions will still be offered.

## Building

```sh
make
```

Produces `LCAppUpdates.dylib` (arm64, iOS 16+). Pushing a `v*` tag builds and publishes a Release via GitHub Actions.

## License

MIT
