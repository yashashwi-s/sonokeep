# SonoKeep 1.1.0 — App Store Connect, Universal Purchase & Accessibility Checklist

**Target Release:** `1.1.0` (macOS 14.0+ Universal, iOS 17.0+, iPadOS 17.0+ shipped together)
**Universal Bundle ID:** `audio.sonokeep.mac` (shared across Mac, iPhone, and iPad for Apple Universal Purchase)
**App Group:** `group.audio.sonokeep.shared` (enabled in `SonoKeepMobile`, `SonoKeepWidgets`, and `SonoKeepShareExtension`)

---

## 1. Universal Purchase & Studio Pass IAP Setup (App Store Connect)

Configure **one** non-consumable In-App Purchase attached to the Universal Purchase app record (`audio.sonokeep.mac`):

| Field | Exact Value |
|---|---|
| **Product ID** | `audio.sonokeep.supporter` |
| **Type** | Non-Consumable |
| **Reference Name** | `SonoKeep Studio Pass` |
| **Display Name (en-US)** | `SonoKeep Studio Pass` |
| **Price Tier** | **$19.99 USD** (one-time purchase, no subscription) |
| **Family Sharing** | **Enabled** (`familyShareable: true`) |
| **Description** | Optional one-time cosmetic upgrade unlocking Studio skins, custom accents, typography, Theater Mode, Now Playing stages, and alternate app icons across Mac, iPhone, and iPad — synced over Wi-Fi. Every playback, library, navigation, and sync feature stays free. |

> **Submission rule:** Submit the `audio.sonokeep.supporter` IAP alongside (or ahead of) the `1.1.0` binary so `Product.products(for: ["audio.sonokeep.supporter"])` resolves live during App Review. Never refer to it as a "lifetime" subscription; state **"One-time purchase · Cosmetics only · No subscription."**

---

## 2. App Store Accessibility Nutrition Labels (Verified in Code)

None of the profiled indie Mac local music players currently declare App Store Accessibility Nutrition Labels. SonoKeep already ships the underlying implementation across macOS, iPhone, and iPad — declare all five supported labels in App Store Connect under **App Information -> Accessibility**:

| Accessibility Nutrition Label | Supported? | Verified Code Evidence |
|---|---|---|
| **VoiceOver** | **Yes** | 495 `.accessibilityLabel` + 138 `.accessibilityValue`/`.accessibilityHint` modifiers across macOS & iOS controls, custom sliders, spectral analysis, settings, and queue actions; explicit VoiceOver toast announcements (`NSAccessibility.post` / `UIAccessibility.post`). |
| **Larger Text** | **Yes** | macOS `SKTextSize` scaling across chrome/tables/settings + iOS Dynamic Type (`@Environment(\.dynamicTypeSize)` adaptive `ViewThatFits` / `AnyLayout` stacks). |
| **Dark Interface** | **Yes** | Native macOS & iOS Dark appearance support across Studio Automatic, Graphite Dark, Midnight OLED, Vinyl Dark, and Studio Mono Dark skins. |
| **Sufficient Contrast** | **Yes** | Deterministic WCAG 2.2 AA sRGB/OKLCH contrast solver (`StudioDesignSystem.swift`) + `accessibilityContrast == .increased` hairline and surface elevation boosts verified by unit tests (`testWave1HostileMixedOverridesMaintainContrastUnderNormalAndIncreasedContrast`). |
| **Reduced Motion** | **Yes** | Explicit `@Environment(\.accessibilityReduceMotion)` guards disabling non-essential motion, animations, and haptics on macOS and iOS. |

---

## 3. Entitlements & Pre-Archive Verification

1. **Signing Team:** Set your Apple Developer `DEVELOPMENT_TEAM` in Xcode / signing config before archiving `SonoKeepMobile` and `SonoKeep.app` (kept blank in git `iOS/project.yml` so open-source builds stay team-agnostic).
2. **App Group (`group.audio.sonokeep.shared`):** Configured in `iOS/Sources/App/SonoKeepMobile.entitlements`, `iOS/Widgets/SonoKeepWidgets.entitlements`, and `iOS/ShareExtension/SonoKeepShareExtension.entitlements`. Register `group.audio.sonokeep.shared` in Apple Developer Portal and attach to all three App IDs.
3. **CarPlay Audio Entitlement:** Request `com.apple.developer.carplay-audio` in Apple Developer Portal for `audio.sonokeep.mac`. Once approved, enable the key in `iOS/Sources/App/SonoKeepMobile.entitlements` (keeping `CPTemplateApplicationScene` wired in `Info.plist`).
4. **Localization:** `Sources/SonoKeepApp/Resources/Localizable.xcstrings` (compiled into `Contents/Resources/*.lproj/Localizable.strings` by `scripts/package-app.sh`) and `iOS/Sources/Resources/Localizable.xcstrings` provide `en`, `de`, and `ja` String Catalog infrastructure ready for expansion.
