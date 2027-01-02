<div align="center">

<img src="web/icons/Icon-192.png" alt="Mathani (مَثاني) Logo" width="108" height="108" />

# مَثاني — Mathani

> **«كِتَٰبٗا مُّتَشَٰبِهٗا مَّثَانِيَ»** — سورة الزمر (39:23)

**An offline-first, Arabic-first RTL Flutter app for visual Quran memorization, structural understanding, on-device recitation checking, and calm spaced revision.**

<p>
  <img src="https://img.shields.io/badge/Flutter-3.50.4-02569B?logo=flutter&logoColor=white" alt="Flutter 3.50.4" />
  <img src="https://img.shields.io/badge/Dart-3.14.4-0175C2?logo=dart&logoColor=white" alt="Dart 3.14.4" />
  <img src="https://img.shields.io/badge/Surahs-114%20Complete-6B3E26" alt="114 Surahs" />
  <img src="https://img.shields.io/badge/Riwayat-Hafs%20%E2%80%A2%20Warsh%20%E2%80%A2%20Qalun-B58430" alt="3 Riwayat" />
  <img src="https://img.shields.io/badge/Timed%20Reciters-73%20Verified-4A6B53" alt="73 Verified Reciters" />
  <img src="https://img.shields.io/badge/Tests-147%20Passing-2E7D32" alt="147 Tests Passing" />
  <img src="https://img.shields.io/badge/Universal%20APK-32.1%20MB-3E281C" alt="32.1 MB Universal APK" />
</p>

<p>
  <a href="#screenshots">Screenshots</a> •
  <a href="#features">Features</a> •
  <a href="#tasmeea">Tasmee'a Engine</a> •
  <a href="#getting-started">Getting Started</a> •
  <a href="#integrity--privacy">Integrity & Privacy</a> •
  <a href="#sources--attribution">Sources</a>
</p>

</div>

---

## Screenshots

<table align="center">
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/01_home_light.png" width="240" alt="Mathani Home Dashboard (Light)" />
      <br /><strong>Home — Kairouan Light</strong>
      <br /><sub>Resume folio, daily goal & recent Surahs</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/02_surah_tree.png" width="240" alt="Surah Mind-Map Tree with Muqatta'at" />
      <br /><strong>Mind-Map Tree & Muqatta'at</strong>
      <br /><sub>Al-Baqarah V12 branches & illuminated opening</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/03_tasmee_focus.png" width="240" alt="Tasmee'a Focused Ayah Mode" />
      <br /><strong>Tasmee'a — Ayah Focus</strong>
      <br /><sub>Default calm single-ayah stage (تركيز آية)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/04_tasmee_mushaf.png" width="240" alt="Tasmee'a Centered Connected Mushaf" />
      <br /><strong>Tasmee'a — Connected Mushaf</strong>
      <br /><sub>Centered double-framed page (مصحف متصل)</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/05_home_dark.png" width="240" alt="Mathani Home Dashboard (Dark)" />
      <br /><strong>Home — Obsidian Gold Dark</strong>
      <br /><sub>Low-glare evening reading palette</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/06_quiz_center.png" width="240" alt="Quiz Academy" />
      <br /><strong>Quiz Academy</strong>
      <br /><sub>6 modes × 3 difficulty levels for 114 Surahs</sub>
    </td>
  </tr>
</table>

---

## Overview

**Mathani (مَثاني)** turns every Surah of the Holy Quran into an **interactive, branching mind-map tree** so learners grasp architecture, rhetorical flow, and thematic links — not just isolated lines.

Built with a calm **Kairouan Manuscript** light theme and a **Royal Obsidian Gold** dark theme, it combines canonical KFGQPC typography, multi-riwaya rigor, word-synced audio playback, on-device recitation checking powered by **Quran Lab's TajweedFormer V4**, authentic Tafsir, adaptive quizzes, and gentle spaced-repetition scheduling — with **zero ads and zero silent riwaya fallbacks**.

---

## Features

### Interactive V12 Mind-Map Trees (All 114 Surahs)
- **3 study modes:** `tree`, `canvas`, and `overview`, covering all 114 Surahs.
- **Byte-exact long-ayah cards:** `343` split ayahs (`1,176` clause cards) with dual-riwaya boundaries (`clauses` + `warshClauses`).
- **4-type connector pills:** `حكم` (rule), `عبرة` (insight), `ربط` (link), and `آية` (sign), plus **100 Quranic motif cues** and live bookmark badges.
- **Muqatta'at live audio parity:** illuminated opening cartouches across all 29 Muqatta'at Surahs (single-word Hafs, multi-word Warsh/Qalun/Hafs, and split Surah 42 `حم` / `عسق`) with live `WordSyncText` word-highlight boxes.

### Three Canonical Riwayat (Zero Silent Fallback)
| Riwaya | Counting System | Canonical Verses | KFGQPC Font | Timed Reciters |
| :--- | :--- | :---: | :--- | :---: |
| **Hafs 'an 'Asim** (حفص) | Kufi | `6,236` | `hafs.18.ttf` | `47` |
| **Warsh 'an Nafi'** (ورش) | Madani II | `6,214` | `warsh.10.ttf` | `14` |
| **Qalun 'an Nafi'** (قالون) | Madani II | `6,214` | `qaloon.10.ttf` | `12` |
| **Total** | | **`18,664`** | | **`73`** |

> If text, numbering, font, timing, audio, or recitation calibration is unavailable for the selected riwaya, Mathani **never** silently substitutes another riwaya.

<a id="tasmeea"></a>
### On-Device Recitation Check (`تسميع`) — TajweedFormer V4
Powered by Quran Lab's **`quranlab_tajweedformer` (`^4.2.2`)** SDK running offline on-device (`c24_l256` context, zero cloud audio inference):

- **Two polished layouts:** defaults to calm **«تركيز آية» (`singleFocus`)**, with a centered double-framed **«مصحف متصل» (`mushafFlow`)** mode and smooth viewport-aware auto-scroll.
- **Full-Surah default & fine-grained checkpoints:** opens on `السورة كاملة` (including Surah switches); short-phrase & word-level pauses (`phCount >= 3`) lock verified prefixes in green and stop mid-ayah on mistakes so learners never repeat 10+ words.
- **Clear «المطلوب» vs «ما التقطه الميكروفون» feedback:** canonical Uthmani target paired with plain Arabic descriptions (never ugly raw phoneme soup), plus **1-tap «اسمع الكلمة»** pinpoint own-voice replay and side-by-side Qari playback.
- **Tuned acoustic pipeline & zero-FAR hardware audit:** `30 Hz` DC-only high-pass filter (preserves `120 Hz` bilabial nasal `م`/`ن` murmur), `560 ms` pre-roll gate, clipping warning (`320 ms`), broadened Legal-Wajh search (`24` variants / `8` per word), and speech-aware evaluation handoff filtering.
- **Calibrated engine compliance:** runs `TajweedFeedbackEngine` on a persistent background worker isolate using `model.calibration` (`strict` = fewest false alarms, default), passing **29/29 official v4.0 engine vectors** plus empirically measured `TajweedMultiHeadAudit` checks (`wrong_ayah`, `word_sub`, `word_del`).
- **All 10 settings persisted:** canvas style, font scale (`85%–135%`), visibility policy, sensitivity preset, post-pause speed, auto-detect, haptic alerts, pause checkpoints, continuous mic after error, and optional Tajweed guide persist across restarts.
- **Hafs-only judgement:** Warsh and Qalun use an instant zero-download Self-Recite mode — zero silent Hafs fallback.

> *Automatic recitation feedback can make mistakes and does not replace a qualified teacher.*

### Synchronized Audio, Tafsir & Memorization Tools
- **73 live-verified continuous reciters** (`mp3quran.net` + millisecond `ayat_timing`, Basmalah `ayah == 0` safe) with word-by-word highlighting, lock-screen controls (`MathaniMediaService`), wake lock, and offline Surah downloads.
- **8 classical & contemporary Tafsir sources** cached locally on demand with automatic **59-Surah** boundary alignment between Hafs and Warsh/Qalun, plus Hafs-only CC0 Mutashabihat lookup.
- **Daily Plan & smart reminders:** reading goal ring, streak tracker, 3-tier Hifz review queues, and opt-in OS-level alarms (`07:15` motivation, `19:30` staggered due-Surah review, `20:30` evening nudge).
- **Quiz Academy & Thematic Nida' Atlas:** 6 quiz modes × 3 difficulty levels for all 114 Surahs, plus **21 audited Nida'at** and **6 thematic sections** with instant search across all three riwayat.

---

## Getting Started

### Prerequisites
- **Flutter** `3.50.x` / **Dart** `3.14.x` (`Gradle 9.5`, `AGP 9.3.1`, `Kotlin 2.4.20`, Android `minSdk = 26`)
- Licensed canonical DB (`assets/data/quran_canonical_v3.db`) and KFGQPC fonts (`assets/fonts/*.ttf`) in the gitignored `assets/` folders
- Git-ignored `quranlab.json` at the repo root:
  ```json
  {
    "QURANLAB_KEY": "<your-app-key>"
  }
  ```

### Quick Start
```bash
flutter pub get
flutter analyze --no-fatal-infos
flutter test                                    # 147 tests incl. 29/29 v4.0 vectors
flutter run --dart-define-from-file=quranlab.json
```

<details>
<summary><strong>Build, Compact 32 MB Universal APK & Helper Scripts</strong></summary>

```bash
# Sync & SHA-256 verify KFGQPC assets (fresh clone)
dart run tool/sync_quran_assets.dart

# Validate all 114 V12 tree packs (Python 3)
python tool/validate_tree_packs.py

# Regenerate all 44 Kairouan Mihrab & Tree icons (Android, iOS, Web)
python tool/generate_brand_icons.py

# Compact universal release APK (~32.1 MB, arm64-v8a + armeabi-v7a, R8 + compressed jniLibs, full AOT speed)
flutter build apk --release \
  --target-platform android-arm64,android-arm \
  --obfuscate --split-debug-info=build/app/outputs/symbols \
  --dart-define-from-file=quranlab.json
```

> **Windows PowerShell 5.1:** Chain commands with `;` instead of `&&`.
>
> **Google Play Note:** Before store upload, replace the `debug` signing config in `android/app/build.gradle.kts` with your private upload keystore (`key.properties`, gitignored), register its SHA-256 digest in the Quran Lab portal, and build with `flutter build appbundle --release --dart-define-from-file=quranlab.json`.

</details>

<details>
<summary><strong>iOS Support & GitHub Actions CI/CD</strong></summary>

- **iOS requirements:** targets **iOS 15.0+**, excludes `x86_64` on Simulator, enables **App Attest** (`ios/Runner/Runner.entitlements`), background audio (`UIBackgroundModes: [audio]`), and foreground notification delegation in `AppDelegate.swift`.
- **CI (`.github/workflows/ci.yml`):** runs `flutter analyze` and asset-independent tests (including all **29/29** v4.0 engine vectors) on **Flutter `3.50.4`**.
- **iOS IPA Release (`.github/workflows/ios-ipa.yml`):** manual (`workflow_dispatch`) or `v*` tag workflow on `macos-latest` producing a signed IPA (with Apple Developer secrets) or an unsigned IPA (for AltStore / Sideloadly / Feather).
  - Required secrets: `QURANLAB_KEY`, `MATHANI_ASSETS_URL` (optional `MATHANI_ASSETS_AUTH_HEADER`).
  - Optional signing secrets: `IOS_CERT_P12_BASE64`, `IOS_CERT_PASSWORD`, `IOS_PROVISION_PROFILE_BASE64`, `IOS_EXPORT_OPTIONS_PLIST_BASE64`.
  - Confirm iOS bundle ID `app.ayahatlas.ayahAtlas` is registered in the Quran Lab portal alongside Android's `app.ayahatlas.ayah_atlas`.

</details>

<details>
<summary><strong>Repository Structure</strong></summary>

```text
Mathani/
├── lib/
│   ├── main.dart                                  # RTL MaterialApp shell & 5-tab navigation
│   ├── data/
│   │   └── services/                              # SQLite canonical reader, TajweedFormer V4, audio, Tafsir, reminders
│   ├── domain/
│   │   ├── models/quran_models.dart               # Immutable Quran, riwaya, Tafsir & connector models
│   │   └── use_cases/                             # Calibrated engine, multi-head audit, aligner, daily plan, quizzes
│   └── ui/
│       ├── core/                                  # Kairouan Light / Obsidian Dark themes, tokens, Muqatta'at, tree
│       └── features/                              # home, surahs, tree_study, recite, memorization, revision, quizzes, settings
├── docs/
│   ├── screenshots/                               # Showcase PNG gallery (780×1688, Light & Dark)
│   ├── architecture/  database/  quality/         # Technical specs, governance & QA audits
│   └── cahier-des-charges/                        # French specification
├── test/
│   ├── fixtures/engine_vectors_v4.json            # Official TajweedFormer v4.0 calibration vectors (29/29)
│   └── *_test.dart                                # 147 unit, widget, pipeline & engine vector tests
├── integration_test/                              # On-device TajweedFormer live checks & benchmarks
├── tool/                                          # Asset sync, tree validator & icon generator
├── .github/workflows/                             # ci.yml & ios-ipa.yml
└── android/  ios/  web/                           # Native platform projects & 44 brand icons
```

</details>

---

## Integrity & Privacy

| Rule | Commitment |
| :--- | :--- |
| **CD-01: Quranic Integrity** | Canonical KFGQPC text is never hardcoded, mutated, or LLM-generated. Every split/clause passes byte-exact reassembly. |
| **CD-02: Zero Silent Fallback** | No silent substitution across Hafs, Warsh, or Qalun for text, font, numbering, timing, audio, or calibration. |
| **CD-03: Git & Key Safety** | Raw licensed assets (`/assets/data/`, `/assets/fonts/`, `*.db`, `*.mp3`, `*.apk`, `.env`) and `quranlab.json` stay strictly gitignored. |
| **Quran Lab NPL-1.3** | TajweedFormer V4 runs strictly on-device via the official SDK, never behind a paywall, never framed as a religious ruling, and never used to train another model. |
| **Privacy** | Canonical DB and recitation inference run offline with zero ads and zero tracking SDKs. Optional recording sharing is asked directly by the Quran Lab SDK (`⋮ → إعدادات مشاركة التلاوات`). |

---

## Sources & Attribution

Also accessible in-app under **المزيد → المصادر والتراخيص الرسمية**:

| Domain | Source | License / Notes |
| :--- | :--- | :--- |
| Canonical text & fonts | [King Fahd Glorious Quran Printing Complex (KFGQPC)](https://qurancomplex.gov.sa/) | Official Hafs, Warsh & Qalun editions |
| On-device recitation engine | [Quran Lab — TajweedFormer V4 SDK](https://sdk.quranlab.ai/) | `quranlab_tajweedformer: ^4.2.2` (`NPL-1.3`) |
| Secondary Hafs check | [Tanzil Project](https://tanzil.net/) | `CC BY 3.0` |
| Audio & Ayah timing | [MP3Quran](https://mp3quran.net/) (`api/v3/ayat_timing`) | 73 live-verified continuous reciters |
| Arabic Tafsir (8 sources) | [spa5k/tafsir_api](https://github.com/spa5k/tafsir_api) | Cached locally on demand; 59-Surah aligned |
| Mutashabihat (Hafs only) | [Waqar144/Quran_Mutashabihat_Data](https://github.com/Waqar144/Quran_Mutashabihat_Data) | `CC0 1.0` (Qari Idrees Al Asim) |
| Arabic UI Typography | IBM Plex Sans Arabic | `SIL OFL 1.1` |

## Documentation
- [PROJECT_DECISIONS.md](PROJECT_DECISIONS.md) • [OPEN_QUESTIONS.md](OPEN_QUESTIONS.md) • [RISKS.md](RISKS.md) • [AGENT_RULES.md](AGENT_RULES.md) • [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
- [French Cahier des Charges](docs/cahier-des-charges/CAHIER_DES_CHARGES_AYAHATLAS.md) • [Spike 0 Audit](docs/quality/spike-0-source-and-audio-audit.md)
- [Mind Map Specification](docs/content-governance/mind-map-specification.md) • [Multi-Riwaya Governance](docs/content-governance/quran-content-and-riwayat.md)
- [Technical Architecture](docs/architecture/technical-architecture.md) • [Security & Privacy](docs/architecture/security-and-privacy.md) • [Database Specification](docs/database/database-specification.md)
