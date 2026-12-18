# Kadambari

**An offline, air-gapped, native-canvas book and document reader built with Flutter and Rust.**

Kadambari transforms static PDFs and documents into crisp, reflowable typography with **zero network permissions**, **zero analytics**, and **zero cloud dependencies**. Every byte — extraction, reflow, full-text search, OCR, and annotations — runs locally on your device.

- **Releases (Direct APK):** [GitHub Releases](https://github.com/VirajRaundal/kadambari/releases)
- **Website Repository:** [VirajRaundal/kadambari-web](https://github.com/VirajRaundal/kadambari-web)
- **License:** [MIT License](LICENSE)

---

## Key Capabilities

- **6 Offline Document Formats:** `PDF` (pure-Rust `lopdf` + geometric reflow), `EPUB` (EPUB 2/3), `DOCX` (OOXML), `DOC` (OLE2 MS-DOC + RTF + Word XML), `TXT` (UTF-8 / UTF-16 / CP1252 with auto-chapter detection), and `MOBI` (`.mobi`, `.prc`, non-DRM `.azw` via PalmDOC LZ77 & HUFF/CDIC).
- **Native Canvas (Zero WebViews):** Chapters render directly on Flutter Impeller (`TextPainter` + `CustomPainter` with a 5-page LRU pool, high-refresh-rate ProMotion / LTPO ready), supporting **Slide**, **Page Curl**, **Instant**, and **Continuous Scroll** reading modes.
- **Reflow Studio:** Crop PDF margins interactively, strip running headers and page numbers, dehyphenate line wraps offline, and pick between `Novel`, `Academic`, `Technical`, or `Auto Detect` profiles.
- **Two-Finger X-Ray Source Peek:** Tap anywhere with two fingers to view the exact origin PDF page rendered via zero-bloat OS APIs (`PdfRenderer` on Android, `PDFKit` on iOS) with an inverted spotlight.
- **On-Device OCR:** Scanned PDFs automatically run offline two-speed OCR via bundled **Google ML Kit** (Android, including Devanagari) or **Apple Vision** (iOS).
- **10 Bundled Fonts & Theme Studio:** `Literata`, `Bitter`, `Noto Serif`, `Lora`, `Crimson Pro`, `EB Garamond`, `Inter`, `Atkinson Hyperlegible`, `OpenDyslexic`, and `JetBrains Mono` — plus system RTL/Indic script support (`Arabic`, `Urdu`, `Devanagari`, etc.), preset themes, and a live Background/Ink/Accent hex customizer.
- **Highlights, Per-Book Notes Folders & Search:** 5 highlight swatches (`Amber`, `Sage`, `Sky`, `Rose`, `Violet`), Markdown notes organized by book, SQLite WAL + contentless FTS5 search, offline dictionary lookup, drag-reorderable shelves, `View & Sort` filters, post-import PDF compaction, and clean EPUB 3 / Markdown exports.

---

## Zero-Network Guarantee

Kadambari cannot connect to the internet. On Android, [android/app/src/main/AndroidManifest.xml](android/app/src/main/AndroidManifest.xml) explicitly strips both `android.permission.INTERNET` and `android.permission.ACCESS_NETWORK_STATE`:

```xml
<uses-permission android:name="android.permission.INTERNET" tools:node="remove" />
<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" tools:node="remove" />
```

You can verify any compiled APK yourself before installing:

```bash
aapt2 dump permissions kadambari-arm64-v8a.apk
```

---

## Install Without an App Store

### Android
1. Download `kadambari-arm64-v8a.apk` (or `kadambari-universal.apk`) from [GitHub Releases](https://github.com/VirajRaundal/kadambari/releases/latest).
2. Open the `.apk` on your device and allow **Install unknown apps** once when prompted.
3. Or install over USB via ADB without losing existing books (`-r` upgrades in place):
   ```bash
   adb install -r kadambari-arm64-v8a.apk
   ```

### iOS (Free Sideload via Xcode)
Because Kadambari has no paid developer entitlement requirements, you can install it onto your own iPhone for free using Xcode Personal Team signing:
1. Run `cd ios && pod install && cd ..`.
2. Open `ios/Runner.xcworkspace` in Xcode.
3. Select the `Runner` target → **Signing & Capabilities**, choose your personal Apple ID Team, set a unique Bundle Identifier, plug in your iPhone, and press **Run**.

---

## Build & Modify From Source

Anyone can download, inspect, customize, and recompile Kadambari.

### Prerequisites
- **Flutter:** `>= 3.27.0` (built & tested on `3.44.1`)
- **Rust:** `stable` (`rustup target add aarch64-linux-android` for Android ARM64)
- **Android Toolchain:** Android SDK API 36, NDK `28.2.13676358`, Java 17
- **iOS Toolchain (macOS only):** Xcode + CocoaPods

### 1. Clone & Test
```bash
git clone https://github.com/VirajRaundal/kadambari.git
cd kadambari

# Run Rust tests & lints
cd rust && cargo test --all-targets && cargo clippy --all-targets -- -D warnings && cd ..

# Run Flutter static analysis & widget tests
flutter pub get
flutter analyze
flutter test -j 1
```

### 2. Where to Customize
| Component | Path | What you can change |
| :--- | :--- | :--- |
| **Themes & Typography** | `lib/src/core/theme/reader_theme.dart` | Theme presets, custom hex studio defaults, RTL/Indic fallback lists, font options |
| **Bundled Fonts** | `assets/fonts/` & `pubspec.yaml` | Add `.ttf` / `.otf` fonts and register them under `flutter.fonts` |
| **Reader UI & Gestures** | `lib/src/features/reader/` | Pagination, two-finger X-Ray Peek, page curl physics, edge brightness, selection toolbar |
| **Library & Notes UI** | `lib/src/features/library/` | Shelves grid, `View & Sort` menu, global FTS5 search, notes folders |
| **Rust Core & Parsers** | `rust/src/ingest/` & `rust/src/pipeline/` | PDF/EPUB/DOCX/DOC/TXT/MOBI parsers, reflow heuristics, SQLite storage |

> **Note:** If you modify Rust functions annotated with `#[frb]`, regenerate the Dart/Rust bindings before building:
> ```bash
> flutter_rust_bridge_codegen generate
> ```

### 3. Build Release APK
```bash
flutter build apk --release --target-platform android-arm64 --split-per-abi
```
Output APK: `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`
