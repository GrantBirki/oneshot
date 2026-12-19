# Settings

This document describes the settings available in OneShot.

For settings with a fixed list of choices, an unrecognized saved value falls back to the default listed below.

The settings window is organized into General, Capture, Output, Preview, Hotkeys, and About tabs. The Capture tab contains the selection, shutter sound, and audio panel controls.

## General

- `Launch at login` (default: off): Start OneShot automatically when you sign in. If macOS requires approval, OneShot reports that state and links to Login Items; a registration failure reverts the toggle.
- `Show menu bar icon` (default: on): Show the OneShot icon in the menu bar. If you turn this off, open OneShot from Spotlight to bring the settings window back.

## Selection

- `Show selection size` (default: on): Show the output width and height in pixels next to the cursor. Selections spanning displays use the highest pixel density among them.
- `Selection dimming` (default: `Full screen`): Choose how the overlay dims the screen (`Full screen` or `Selection only`).
- `Selection color` (default: `#5151513F`): Selection-only fill color as RGBA hex (example: `#5151513F`). Used when `Selection dimming` is `Selection only`; the control is disabled for full-screen dimming. Six-digit values are treated as fully opaque.
- `Selection visual cue` (default: `Disabled`): Visual cue shown when selection mode starts (`Red pulse` or `Disabled`).

## Output

- `Filename prefix` (default: `screenshot`): Prefix used when naming saved screenshots. Invalid filename characters are stripped, empty results fall back to `screenshot`, and long Unicode prefixes are shortened at a valid character boundary so the complete filename stays within the filesystem limit. Settings shows an example of the effective filename.
- `Copy to clipboard automatically` (on by default) copies screenshots as soon as they are ready. If you copy something else during capture, OneShot keeps the newer clipboard contents. If copying fails and a timeout or a new capture would discard the only copy, the preview stays open so you can copy, save or discard it. Discarding a preview or deleting the saved file leaves the clipboard alone. Clipboard-only output disables this toggle.
- `Save location` (default: `Downloads`) sets the folder for screenshots and audio clips. Choose `Downloads`, `Desktop`, `Documents`, or `Custom`.
- `Custom folder` chooses a writable folder when `Save location` is set to `Custom`. OneShot expands `~` to your home folder and preserves spaces at the end of folder names. If you set a custom folder in an older version, confirm it once with `Choose…` or press Return in the folder field.
- If OneShot rejects a custom folder when you press Return or leave the field, it stops saving new screenshots and recordings to the previous folder. Confirm a writable folder or change the save location. Use Save As for a screenshot taken while the folder was invalid. Screenshots already waiting to save keep their original destination.
- If the folder moves or another folder takes its place, OneShot keeps the screenshot in the preview. Restore the original folder and click Retry, or use Save As for this screenshot. Choose a new folder in Settings for future screenshots.
- `Default output` (previews disabled) (default: `Save to disk`): Choose whether screenshots save to disk or only copy to the clipboard.

Notes:

- Screenshots use Display P3 when any selected display supports it and sRGB otherwise. Saved PNGs and clipboard copies include the color profile.
- Clipboard copies preserve the screenshot's full pixel resolution and display size in both PNG and TIFF formats, including Retina captures.
- When `Copy to clipboard automatically` is off, only the `Default output` option `Copy to clipboard` will place images on the clipboard.
- When `Default output` is `Copy to clipboard`, OneShot skips saving screenshots to disk and disables the screenshot filename prefix. If the clipboard changes during capture or the copy fails, you can retry the copy or discard the screenshot. You can still choose a save location for audio clips.
- If a generated filename already exists, OneShot keeps the timestamped name and appends a numbered suffix such as `-2` or `-3` instead of overwriting the existing file.

## Capture Audio

OneShot starts with `System Audio` and remembers the last mode you choose in the panel, including `Microphone` and `System + Mic`. Each new panel uses your Mac's default microphone. Open the source menu again to pick a different input for this recording.

In Settings → Capture → Capture Audio, drag `Panel transparency` to adjust the background in 1% increments. The default is 55%. OneShot remembers your choice and keeps it when you switch to another app. At 0% the background is solid. At 100% clear glass lets more of the desktop show through, with a light tint to keep the waveform and controls readable. Turning on Reduce Transparency in macOS keeps the panel solid without changing your saved setting.

System Audio includes notification sounds played through the selected output. A clock reset alone does not trigger a warning. Orange triangles on the review waveform mark likely gaps in the selected audio. Trimming out a gap clears its marker.

The checkmark saves the selected audio as `audio_<timestamp>.wav` in your save location. If saving fails, the panel keeps your selection and offers Retry and Save As.

The [audio panel](usage.md#capture-audio) stays open until you save or discard the clip. If OneShot closes unexpectedly and the temporary recording is still available, you can review the full take or discard it at the next launch. Trim the recording again before saving. If OneShot cannot delete the full take during a normal quit, it warns you before leaving the original on disk. Screenshot naming, clipboard, and preview settings don't apply to audio.

## Sound

- `Play shutter sound` (default: on): Play a sound when a screenshot is captured.
- `Shutter sound` (default: `Default shutter`): Choose the capture sound (`Default shutter`, `Grant's camera`, `Leah's camera`, or `Norm's camera`).
- `Volume` (default: `100%`): Set the shutter sound volume between 0% and 100%. Invalid numeric values such as NaN or infinity reset to 100%. Use the play button next to the slider to preview the selected sound at the current volume.

## Preview

- `Show floating preview` (default: on): Show the thumbnail preview after capture.
- `Auto-dismiss preview` (default: on): Automatically dismiss the preview after the save delay. Hovering, dragging, or an ongoing preview action pauses the dismissal until the interaction finishes. Returning to the preview during the short dismissal grace period pauses it again.
- `Save delay (seconds)` (default: `7`): Time to wait before the preview timeout or background save when previews are enabled. Finite values are limited to `0...3600` seconds; invalid stored values migrate to `7`.
- `On preview timeout` (default: `Save to disk`): Choose whether the capture saves to disk or is discarded when the preview timer ends. Only applies when `Auto-dismiss preview` is on, and the control is disabled otherwise.
- `On new screenshot` defaults to `Save previous capture`, which saves the visible preview when you start another capture. With `Discard previous capture`, the preview hides during capture and returns if you cancel or the capture fails. A successful capture replaces the preview and leaves any previously saved file on disk.

Click the checkmark to save immediately or the trash icon to discard the pending file. OneShot leaves a saved file alone if its identity, size or modification time has changed. Save As checks the destination again after preparing the file. Discarding does not clear a clipboard copy.
Quitting with Discard selected for the preview timer skips saving to disk. If the image has not been copied or saved, OneShot asks before quitting.

Clicking the preview thumbnail saves (if needed) and opens the saved file in your default image app (typically Preview).
When Auto-dismiss is off, the preview stays visible until you act; if you do nothing, the file still saves after the delay.

If saving fails, the preview stays open with Retry, Save As, Copy, and Don't Save/Delete File actions. If opening fails after a successful save, the file remains on disk and can be retried or revealed in Finder.

When previews are disabled, screenshots follow the `Default output` setting and the save delay is ignored.

## Hotkeys

- `Selection`: Hotkey for selection capture (default: none).
- `Scrolling`: Hotkey for scrolling capture (default: none).
- `Full screen`: Hotkey for full screen capture (default: none).
- `Window`: Hotkey for window capture (no default).
- `Audio` opens the floating recorder or brings it forward. The shortcut is unassigned by default. Press the red Record button to start.

Notes:

- Click a field and press the shortcut you want to record.
- Shortcuts must include at least one modifier key, so combinations like `Ctrl+D` are supported but plain letter keys are rejected.
- Press `Esc` to cancel recording and keep the previous shortcut.
- Use the clear button (or Delete while recording) to set the shortcut to `None`.
- OneShot rejects a duplicate shortcut assigned to another capture mode and restores the previous value.
- A shortcut that conflicts with macOS or another app remains visible but is marked inactive with an explanation.
- Hotkey changes take effect immediately.

## About

The menu bar's `About OneShot` command opens this tab.

- `Check for Updates`: Manually check GitHub Releases for a newer stable OneShot release. This only runs when clicked, downloads or installs nothing, and opens the GitHub release page only when you choose `Open Release`.
