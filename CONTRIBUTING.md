# Contributing to Hercai

Thank you for your interest in contributing to **Hercai**! Whether you're fixing bugs, improving macOS automation accuracy, adding translations, integrating new AI/STT/TTS providers, or sharing `.hercai` skill packs, we're glad you're here.

---

## Development Setup

### Prerequisites
- **macOS 15.0+** (Apple Silicon recommended)
- **Xcode 16+** or Swift 6.0 Command Line Tools

### Clone, Test & Run Locally
```bash
git clone https://github.com/Bes-js/Hercai.git
cd Hercai

# Run all unit tests
swift test

# Build and locally sign Hercai.app (reuses a local dev cert so macOS permissions persist)
./scripts/build-app.sh debug

# Run the packaged app
open dist/Hercai.app
```

> **Note on macOS Permissions:** `./scripts/build-app.sh` creates a local self-signed code-signing certificate (`Hercai Local Dev`) so Accessibility, Screen Recording, and Microphone permissions stay intact across local debug rebuilds.

---

## Project Structure

- `Sources/HercaiCore/` — Core types, actions, settings, lip-sync viseme analyzer, and `HercaiL10n` localization dictionaries.
- `Sources/HercaiModels/` — Provider configs, cloud/local/CLI AI engines, warm session manager, Dual-Model router, and model hub.
- `Sources/HercaiCapture/` — Screen capture, visual grounding annotator, Apple Vision OCR, streaming speech input, and TTS output.
- `Sources/HercaiActions/` — Accessibility tree reader, browser DOM bridge, mouse/keyboard/scroll executor, macOS tools, and MCP client.
- `Sources/HercaiOverlay/` — Dynamic Island HUD, independent AI cursor, approval popover, and `HercaiMascotView`.
- `Sources/HercaiApp/` — App entry point, `AppController`, Onboarding wizard, Tray popover, and Settings window.
- `Tests/HercaiTests/` — Unit tests covering routing, perception, coordinate mapping, lip-sync, localization, and action execution.

---

## Guidelines

### Code Style & Concurrency
- Follow **Swift 6** strict concurrency (`Sendable`, `@MainActor` for AppKit/SwiftUI state).
- Keep modules cleanly decoupled — shared domain models belong in `HercaiCore`.
- Never commit API keys, personal tokens, `.build/`, or `dist/` artifacts.

### Localization (Required for UI Changes)
Hercai supports **22 languages** through `HercaiL10n` in `Sources/HercaiCore/Localization.swift`:
- Wrap every user-facing UI string in `L("...")` (inside SwiftUI views) or `HercaiL10n.t("...", lang: ...)`.
- Always add an English entry in `enTable` inside `Sources/HercaiCore/Localization.swift` (and native translations in other language tables whenever possible).
- Make sure spoken replies and voice selections respect `preferredLanguage` rather than hardcoding a single language.

### Adding a New Translation
1. Open `Sources/HercaiCore/Localization.swift`.
2. Add or expand the dictionary under `tables["<iso-code>"]` using the keys in `enTable`.
3. Run `swift test` to verify localization tests pass.

### Testing
- Add unit tests in `Tests/HercaiTests/HercaiTests.swift` for bug fixes and new behavior.
- Ensure `swift test` passes with **0 failures** and `./scripts/build-app.sh debug` builds cleanly before opening a pull request.

---

## Pull Request Process

1. Fork the repository and create a descriptive branch (`fix/youtube-scroll`, `feat/spanish-translations`, etc.).
2. Keep pull requests focused on a single bug fix or feature.
3. Include a concise description of **what changed**, **why**, and **how you tested it** (screenshots/GIFs are great for UI changes!).
4. Open a PR against `main`.

---

## Licensing

By contributing to Hercai, you agree that your contributions will be licensed under the **GNU General Public License v3.0 (GPL-3.0)** as specified in [LICENSE](LICENSE).
