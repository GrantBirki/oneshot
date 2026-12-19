# OneShot Usage

This guide explains how to use OneShot day to day. For every setting and toggle, see
[`docs/settings.md`](settings.md).

## Quick Start

1) Install via Homebrew: `brew install --cask grantbirki/tap/oneshot`
2) Launch OneShot from Applications (it runs as a menu bar app).
3) When prompted, grant Screen Recording permission in System Settings.

Official releases are Developer ID-signed and Apple-notarized. If Gatekeeper blocks an official release, do not disable Gatekeeper or clear quarantine; verify the release checksum and provenance, then report the failure.

## Permissions

OneShot needs Screen Recording permission to capture screenshots:

- System Settings → Privacy & Security → Screen Recording (or Screen & System Audio Recording)
- Toggle OneShot on, then quit and relaunch the app

macOS may ask for permission when you press Record. For system audio, check System Settings → Privacy & Security → Screen & System Audio Recording. For microphone access, check Privacy & Security → Microphone. OneShot only requests microphone access when you record with a mic.

## Capture Modes

Use the menu bar icon (camera) or hotkeys to capture:

- Selection: click and drag to choose an area; press Esc to cancel
- Window: point to a window and click or press Return to capture it. Press Esc to cancel. If a floating panel covers the pointer or the highlighted window changes before you confirm, OneShot cancels the capture. Try again over an uncovered part of the window.
- Full screen: capture all screens
- Scrolling: select an area contained by one display, start near the top of the content, then scroll downward. Use the floating Stop control, the menu item, or the configured scrolling hotkey to finish.
- [Capture Audio](#capture-audio) opens the recorder. Recording starts when you press the red button.

Default hotkeys: none. Set them in Settings > Hotkeys.

Selection overlay:

- The size label next to the cursor can be toggled in Settings.

Scroll slowly enough that consecutive views overlap. OneShot matches the moving content and ignores upward scrolling. Fixed toolbars and footers can stay in the selection. OneShot can match scrolling beside a fixed sidebar, though the sidebar may repeat in the image. If the page is animated or repetitive, try selecting just the scrolling text.

Stop takes one last frame. Quitting finishes the capture using your output settings. If OneShot loses its place, the display layout changes, or the capture hits a size limit, OneShot keeps the content it could match and explains why it stopped.

On mixed-resolution displays, the screenshot uses the highest pixel density and repeats pixels from lower-density screens to preserve sharp edges. If the combined image exceeds 100 megapixels, capture one display at a time or select a smaller area.

## Capture Audio

1. Choose **Capture Audio** from the OneShot menu or use the shortcut you set in Settings → Hotkeys → Audio. Using either again brings the same panel forward.
2. Choose **System Audio**, **Microphone**, or **System + Mic**. OneShot starts with **System Audio** and remembers your last choice. Open the menu again to pick a specific mic for this take or keep **System Default**.
3. Press the red **Record** button. Use the button beside it to **Pause** or **Resume** the same take. Press the red button again, now marked with a white square, to stop and review the recording.
4. Drag either yellow handle to trim. **Play** previews the selection and changes to **Pause** during playback. Drag inside the selection to scrub. If the clip was playing, playback resumes when you let go inside the selection. Trimming or reaching the end returns you to the start of the selection.
5. Click the checkmark to save the selection as a WAV in your save location, or click Trash to discard the recording.

While OneShot waits for microphone permission, close the panel, press Esc or quit to cancel the pending recording. Granting permission later won't start that take.

Space pauses or resumes recording or playback while the panel has focus. If you use keyboard navigation to focus a button, Space activates that button.

For precise cuts, hold still on a handle or the waveform. The view zooms in 5× around the pointer and the timer shows milliseconds. Release to see the whole clip again. You can also click a handle and press ← or → to move it by 10 milliseconds. Hold Option to move one sample frame at a time.

System audio includes notifications routed to your current output and excludes OneShot's own sounds. On audio interfaces with multiple output streams, OneShot records only the first stream. When recording both sources, use headphones to keep the mic from picking up your speakers.

OneShot saves a 32-bit float WAV. A single source keeps the sample rate, channels and levels delivered by Core Audio. **System + Mic** syncs the microphone to the system audio and mixes both at half gain into one file. Use a mono mic or one with the same channel count as your output. Trimming copies the selected samples without resampling.

OneShot keeps recording through audio clock resets. During review, it warns only when two timestamps agree that at least 50 milliseconds may be missing and the selection includes sound on both sides. Orange triangles mark likely gaps on the waveform. VoiceOver help gives their positions from the start of the selection. Trimming out a break removes its marker. Short or quiet gaps can go undetected. OneShot saves the samples it receives in order without adding silence.

If the active device or audio format changes during a recording, OneShot stops and lets you review the audio it captured.

If OneShot can't open a recording after you stop, click **Retry** to reopen it or Trash to discard it. OneShot keeps the full take in a private temporary folder until you save or discard it. If deletion fails, click **Retry** to remove the temporary recording. OneShot checks again before quitting. If it still cannot delete the original, choose **Retry**, **Cancel** to stay in OneShot, or **Quit Anyway** to accept that the full take may remain on disk.

After an unexpected exit, OneShot offers **Review** or Trash for unfinished recordings that remain on disk. Review opens the full recording, including anything you trimmed out. Check your selection again before saving.

## Screenshot Preview

When enabled, a floating preview appears after capture:

- Checkmark button saves immediately
- Trash button discards the pending file; an existing clipboard copy is retained
- Click the preview image to save (if needed) and open in your default image app (typically Preview)
- Drag the preview into other apps to drop the image. If the destination filename is taken, OneShot leaves the existing file alone.
- After clicking or keyboard-focusing the preview, Esc saves and Command+Delete discards. These shortcuts do not react to keys typed in another app.

If saving fails, the preview stays open and offers Retry, Save As, Copy, and Don't Save/Delete File. After a successful copy, the save and discard controls stay available. If the file saved but could not be opened, it remains on disk and the preview offers Retry Open or Reveal in Finder.

With Auto-dismiss on, the preview saves or discards the screenshot after the Save delay. If automatic copying fails, OneShot keeps the preview open before discarding the only copy. With Auto-dismiss off, the preview stays open and the file saves after the delay.

Quitting with a discard timer leaves any clipboard copy intact and skips saving to disk. If OneShot has neither copied nor saved the screenshot, it asks before quitting. Cancel to keep the preview open. Each quit attempt checks the current screenshot.

## Screenshot Output

- Toggle automatic copying in Settings → Output. If you copy something else while OneShot prepares your screenshot, the newer copy stays on the clipboard. In clipboard-only mode, choose **Copy Screenshot** to replace it or **Discard Screenshot** to leave it alone.
- Saved files are PNGs.
- Save location and filename prefix are configurable in Settings.
- When previews are disabled, use Default output to choose Save to disk or Clipboard only.

## Settings

All preferences and defaults live in [`docs/settings.md`](settings.md).

## Update

```bash
brew update
brew upgrade --cask oneshot
```

If OneShot is running, quit and relaunch it after upgrading so the new version loads.

## Uninstall

```bash
brew uninstall --cask oneshot
```

To remove settings and state:

```bash
brew uninstall --zap oneshot
```

## Menu Bar Icon

Opening OneShot from Spotlight shows the Settings window. This is useful if you hide the menu bar icon in Settings; just search for OneShot and turn the icon back on. A background launch at login stays hidden when the menu bar icon is disabled.
