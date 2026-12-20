# Quarto

A private, 100% on-device neural reader for macOS. Quarto reads PDF, EPUB, Markdown, and plain text aloud using local Core ML text-to-speech models running on Apple Neural Engine & CPU—with synchronized sentence and word highlighting, offline Apple Vision OCR for scanned PDFs, bookmarks, and a floating Quick Read panel.

Documents and synthesized audio never leave your Mac.

- **Website:** _Coming soon_ (`https://hisokaqq.github.io/Quarto/`)
- **Download (Releases):** _Coming soon_ ([GitHub Releases](https://github.com/Hisokaqq/Quarto/releases))

## Requirements

- **macOS:** macOS 26 or later
- **Hardware:** Apple Silicon (M1 or newer recommended for Apple Neural Engine acceleration)
- **To build from source:** Xcode 26 or later (Swift 6.2)

## Build from Source

1. Clone the repository:
   ```bash
   git clone https://github.com/Hisokaqq/Quarto.git
   cd Quarto
   ```
2. Open `Quarto.xcodeproj` in Xcode.
3. Select the **Quarto** target → **Signing & Capabilities** and set your own **Team** (and adjust the **Bundle Identifier** if desired).
4. Wait for Xcode to resolve the Swift Package dependency (`Packages/FluidAudioTTS` → `FluidAudio`).
5. Build and run with `⌘R`.

### Neural TTS Models

Core ML voice models are **not** bundled in the repository or inside `.app` builds. On first launch, Quarto falls back automatically to macOS system voices until you download local neural models on demand from **Settings → Models** (stored under `~/Library/Application Support/Quarto/Models`).

## Credits & Third-Party Licenses

Quarto builds on the following open-source projects and speech models:

- **[FluidAudio](https://github.com/FluidInference/FluidAudio)** — Swift / Core ML audio and text-to-speech runtime (`Packages/FluidAudioTTS`).
- **Kokoro-82M** — English (US & British) neural TTS model, licensed under the **Apache License 2.0**.
- **Supertonic-3** — Multilingual (German & English) neural TTS model, licensed under the **OpenRAIL-M License**.

Model weights are downloaded on demand by the user and remain subject to their respective upstream licenses.
