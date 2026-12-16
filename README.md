# OneShot 📸

[![build](https://github.com/GrantBirki/oneshot/actions/workflows/build.yml/badge.svg)](https://github.com/GrantBirki/oneshot/actions/workflows/build.yml)
[![test](https://github.com/GrantBirki/oneshot/actions/workflows/test.yml/badge.svg)](https://github.com/GrantBirki/oneshot/actions/workflows/test.yml)
[![lint](https://github.com/GrantBirki/oneshot/actions/workflows/lint.yml/badge.svg)](https://github.com/GrantBirki/oneshot/actions/workflows/lint.yml)
[![release](https://github.com/GrantBirki/oneshot/actions/workflows/release.yml/badge.svg)](https://github.com/GrantBirki/oneshot/actions/workflows/release.yml)

Open source macOS utility for taking screenshots and recording audio.

Requires macOS Tahoe 26 or later on Apple silicon.

<img src="docs/assets/oneshot.png" alt="OneShot app icon" width="192">

## 🎯 Goals

- Keep the capture flow simple and familiar.
- Add control over preview behavior, save timing, location, clipboard operations, and naming.
- Stay lightweight and focused.
- Add features I’ve always wished the native utility had.

## ✨ Features

- Selection, window, and full-screen capture.
- Scrolling screenshots.
- [Capture Audio](docs/usage.md#capture-audio) lets you record system audio, a microphone, or both. Scrub and trim the waveform, then save the selection as a 32-bit float WAV.
- Floating screenshot preview with save/discard actions and drag-and-drop.
- Optional clipboard copy + configurable save location and filename prefix.
- Customizable hotkeys.
- Optional auto-dismiss preview with save delay control.
- Optional menu bar icon hiding (restore via Spotlight).
- The ability to customize screenshot selection windows.

## 🚀 Installation

Homebrew (recommended):

```bash
brew install --cask grantbirki/tap/oneshot
```

## 📹 Demos

### Area Selection

<https://github.com/user-attachments/assets/4690d728-9f7f-42df-897e-9499c429ee84>

### Scrolling Selection

<https://github.com/user-attachments/assets/13024d4d-faf4-4778-ab92-02847ba71e52>

### Settings

<https://github.com/user-attachments/assets/4e60b74c-bfa0-4008-b46a-47f4dc1aba42>

## 📖 Usage

- End-user guide: [docs/usage.md](docs/usage.md)
- Settings reference: [docs/settings.md](docs/settings.md)

## 🔐 Verify Releases

Release artifacts are published with SLSA provenance. After downloading `OneShot.zip`:

```bash
gh attestation verify OneShot.zip \
  --repo grantbirki/oneshot \
  --signer-workflow grantbirki/oneshot/.github/workflows/release.yml \
  --source-ref refs/heads/main \
  --deny-self-hosted-runners
```

Minimal verification by owner:

```bash
gh attestation verify OneShot.zip --owner grantbirki
```

You can also verify the checksum:

```bash
shasum -a 256 OneShot.zip
```

## Signing and Gatekeeper

Official GitHub release archives contain a Developer ID-signed and Apple-notarized application with a stapled notarization ticket. The protected release job verifies the unsigned build artifact before it receives signing credentials, performs signing and notarization without checking out repository code, and publishes only the finalized archive.

Local builds created without maintainer credentials use an ad-hoc signature, which verifies bundle integrity but is not trusted by Gatekeeper. If Gatekeeper blocks an official release, do not disable Gatekeeper or clear quarantine; verify the release checksum and provenance, then report the failure.

## 👩‍💻 Contributing

See the [CONTRIBUTING.md](CONTRIBUTING.md) for details on how to contribute to this project.
