# Desktop Enhancement Suite (StageManagerForWindows Custom Fork)

This repository is a fork of [e1roy/stage-manager-for-windows](https://github.com/e1roy/stage-manager-for-windows) (MIT License, Copyright (c) 2026 Renkai). It adds live card previews, a hover live-preview panel, an edge-triggered floating strip, and portable desktop widgets for battery, lyrics and z-order guarding.

## Contents

- `stage_mgr_go/`: customized StageManagerForWindows Go source.
- `widgets/`: portable PowerShell + VBS widgets with no hard-coded drive paths.
  - `BatteryBar.vbs` + `battery-v3.ps1`: mouse, keyboard, headset receiver and speaker status bar.
  - `LyricsBar.vbs` / `LyricsBar-qq.vbs` + `lyrics-bar.ps1`: two-line lyrics with fade transition for NetEase Cloud Music and QQ Music.
  - `ZOrderWatcher.vbs` + `zorder-watcher.ps1`: keeps widgets above normal windows but below the taskbar or a fullscreen app.
  - `widget-cfg.ps1` + `widget-settings.json`: shared appearance settings (opacity, font size, radius, colors, gap).

## Card Preview vs. Hover Live Preview

Both previews are included on purpose: one is for scanning every parked window at a glance, the other for inspecting one window in detail.

### 1. Live card previews (always on, drawn on the cards)

**Benefits:**

- **See everything without hovering**: every background window already shows its current picture on its card, so a glance at the strip tells you what each app is doing.
- **Keeps the Stage Manager look**: live pictures stay inside the tilted, stacked, rounded cards, preserving the original visual design instead of flat screenshots.
- **Broad coverage**: uses `PrintWindow` to capture window bitmaps, so apps that do not support DWM thumbnails still show content.
- **Tunable cost**: 33 ms refresh interval, 320 px capture height and 8 concurrent captures; pauses during stage switches, the overview, when the strip is hidden, or when a fullscreen app (such as a game) is in front.
- **Stack-aware**: a card showing several windows follows the frontmost one.

**Trade-offs:**

- Capturing costs more CPU than static thumbnails; frame rate is bounded by the slowest app's capture time.
- Some apps respond poorly to `PrintWindow` and may flicker or show a stale frame.

### 2. Hover live preview (1.5x floating panel beside the strip)

**Benefits:**

- **Sharper and smoother**: a DWM thumbnail composited by the system at native presentation rate, including video and animations, not limited by `PrintWindow` capture rate.
- **1.5x larger**: 750x525 panel (806x581 window), up from the earlier 500x350 panel, making text and details easier to read.
- **No black bars**: center-crops to fill the well instead of letterboxing.
- **Richer header**: app icon, app name, window title and LIVE badge; falls back to the latest still or app icon when DWM cannot provide a thumbnail.
- **Non-intrusive**: click-through, never activates, absent from taskbar/Alt+Tab/Stage Manager; a 120 ms dwell avoids flashing while moving across cards.
- **No extra capture load**: DWM renders the picture; the app does not redraw.

**Trade-off:**

- Shows only the front window of the single hovered card; comparing windows still requires moving the pointer.

### Recommended workflow

Scan all parked windows with **live card previews**, then rest the pointer on the card of interest for about 0.12 s and inspect it in the **1.5x hover live preview**.

## Other customizations

- The floating strip appears only when the pointer reaches within 8 px of the screen edge or rests on the strip, and hides about 0.7 s after leaving.
- Live card captures pause while a fullscreen window (e.g. VALORANT) is in front to avoid competing with games for GPU/compositor time, preventing crashes and pointer lag.
- Battery and lyrics widgets stack at the bottom-right (lyrics above battery), opacity 0.75, and use `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` so Stage Manager does not pick them up as cards.

## Build

Requires Go (tested with Go 1.27.3) and MyGo v0.7.4:

```powershell
cd stage_mgr_go
$env:GOFLAGS = '-mod=mod'
go tool mygo build
```

Artifacts land in `stage_mgr_go/build/windows-amd64/`.

## Run the widgets

With .NET Framework 4.x installed, double-click:

- `widgets/BatteryBar.vbs`
- `widgets/LyricsBar.vbs` (NetEase Cloud Music)
- `widgets/LyricsBar-qq.vbs` (QQ Music)
- `widgets/ZOrderWatcher.vbs`

Edit `widgets/widget-settings.json` to tune appearance; changes reload automatically.

## Measured resource usage (3440x1440, 16 logical cores)

| State | CPU (total) | Working set | Private bytes |
| --- | --- | --- | --- |
| Strip shown + hover preview | 4.4% (~70.8% of one core) | 231.2 MB | 315.0 MB |
| Strip hidden, idle | 0.22% (~3.5% of one core) | 269.9 MB | 348.9 MB |
| Full suite shown | 5.3% total | ≈691.8 MB | — |
| Full suite idle | ~0.6% | ≈726 MB | — |

Individual widget working sets for reference: battery 100.6 MB, lyrics 95.2 MB + 191.4 MB (fade layer), z-order watcher 73.3 MB.

## License

MIT License. Original project Copyright (c) 2026 Renkai; modifications in this fork are released under the same MIT License.
