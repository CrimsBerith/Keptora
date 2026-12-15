# Keptora — Premium Visual Refresh Plan

**Branch:** `feat/premium-visual-refresh`  
**Base:** `main` at `048d92f32ee054a2b3f7d7c0ed9afbcbcd4f4fef`  
**Date:** 2026-12-15

## Objective

Elevate Keptora's visual quality across iPhone, macOS, onboarding, Pro/paywall, app icon, in-app artwork and App Store presentation without changing safety semantics or implying unsupported photo-cleanup behavior.

The target is a restrained premium Apple-native product: editorial, calm, confident, photography-first, precise typography, intentional whitespace, consistent surfaces and minimal decorative effects.

## Verified baseline

- The product already has a coherent Aurora palette and platform design systems in `Keptora/DesignSystem/DesignTokens.swift` and `KeptoraiOS/UI/MobileDesignSystem.swift`.
- Four 1536×1024 illustrations are already integrated: privacy, proof, restore and paywall hero. See `Docs/Product/ARTWORK.md` and `Docs/Product/ARTWORK_MANIFEST.json`.
- The app icon/logo artwork was regenerated in October 2026. See `Docs/Product/VISUAL_REGENERATION_REVIEW.md` and `AppStore/AppIcon/PRODUCTION_ICON_SOURCE.md`.
- `AppStore/Screenshots/` has native captures for two iPhone sizes/locales and Mac, but these must be regenerated from a current signed build and checked against the current UI before store submission.
- The `visual-assets` and `portable-core` jobs on PR #44 passed; native Mac and iOS jobs were cancelled. Do not describe native build/device QA as passed.

## Visual direction

### Brand and surfaces
- Keep the vivid violet as the primary action color; use cyan/mint as restrained supporting accents, not as competing primary colors.
- Maintain adaptive semantic tokens for light/dark mode. Do not introduce hard-coded white/black text on translucent photo backgrounds.
- Use a compact surface hierarchy: canvas → raised panel → focused/selected surface. Avoid nested glass cards, excessive glow, gradients behind every panel, and a blur layer per button.
- Standardize spacing at 4/8/12/16/24/32 pt; radii at 10/14/18/24 pt; use 44 pt minimum touch targets and a clear 48–52 pt primary action.
- Prefer semantic SF system typography. Keep tabular figures for counts, bytes and durations. Avoid reducing primary explanatory text below platform comfort sizes.
- Respect Reduce Motion, Reduce Transparency, Increased Contrast and Dynamic Type. Selected/error/success states must use more than color alone.

### Photography-first UI
- The user’s photos are the main content. Reduce ornamental chrome and reserve attention for the image, selection state and next action.
- Make keeper/protected states unmistakable and accessible. Never imply that similar-photo candidates are proven duplicates.
- Keep destructive/reversible decision boundaries visually explicit; distinguish Photos Recently Deleted from folder quarantine/recovery.
- Ensure empty, loading, permissions-denied, partial-library, failed-thumbnail, stale-source and offline states are designed—not merely happy-path screens.

### iPhone
- Review Library, filters, collection pages, Swipe Clean, comparison, review confirmation, History, Settings and onboarding.
- Protect the viewport: avoid stacked banners/toolbars reducing the photo area; place secondary actions in sheets/menus where discoverable.
- Make bottom actions safe-area aware and ensure every important state works at the largest Dynamic Type sizes.
- Refresh thumbnail loading, placeholders and failure treatment without adding network dependencies or uploading user photos.

### macOS
- Preserve Keptora's product-specific Archive Review Studio identity; do not turn it into a generic admin dashboard.
- Refine hierarchy across masthead, workspace shelf, review floor and decision shelf.
- Ensure toolbars adapt to narrow windows; move secondary controls into menus rather than allowing crowded HStacks.
- Keep inspector legible over both bright and dark photographs. Prefer one cohesive toolbar material rather than many independent blur capsules.
- Validate keyboard focus, hover, selected states, window resize, multiple displays and compact window widths.

### Onboarding and Pro
- Reuse the accepted artwork, but review crop, focal point, aspect ratio, edge treatment and platform consistency.
- Do not bake localized copy into raster artwork.
- Pro value proposition must match the actual entitlement. Keep manual selection, privacy and recovery benefits clearly available without Pro.
- Purchase/restore pending, cancelled, failed and unavailable product states must remain visible and accessible.

### Icon and App Store assets
- Do not casually replace the October icon without a better, individually reviewed design and all required platform exports.
- Verify icon at 16/32/64/128/256/512/1024 px; inspect small-size silhouette and macOS/iOS mask differences.
- Re-capture current UI screenshots from the same shipping build for all required devices and EN/TR (DE/FR if store metadata is supplied).
- Store images must be real native captures, no fabricated features, no personal photos/paths/metadata, no mockup-only UI and no misleading cleanup or recovery claims.
- Use high-resolution, opaque sRGB exports and confirm Apple’s currently accepted dimensions before publishing.

## Code and asset review checklist

- [ ] Audit every `Assets.xcassets` set and prove every referenced file exists.
- [ ] Inspect all app icon and illustration assets visually and compare against provenance/checksum manifests.
- [ ] Trace all `Image("...")` and `Image(systemName: ...)` references; detect missing names and inconsistent symbols.
- [ ] Review `DesignTokens.swift` and `MobileDesignSystem.swift` for unused/duplicated tokens and semantic drift.
- [ ] Review raw color literals, opacity, shadow, gradient, material and corner-radius usage.
- [ ] Check text/photo contrast over worst-case photos and adaptive surfaces.
- [ ] Check Dynamic Type, VoiceOver labels/values/traits, Increase Contrast, Reduce Transparency and Reduce Motion.
- [ ] Check responsive macOS minimum widths and iPhone safe-area behavior.
- [ ] Review image decode/cache memory, thumbnail cancellation, placeholder/failure paths and scroll performance.
- [ ] Verify no app image processing or visual polish path transmits private photo data.
- [ ] Run `Scripts/validate_photo_cleaner_assets.py`, `Scripts/validate_regenerated_visuals.py`, `Scripts/validate_project_references.py`, `Scripts/validate_mac_localization.py` and full release gate on a Mac.
- [ ] Run full iPhone and Mac unit/UI test suites on Apple CI; inspect screenshots/diagnostics rather than relying on green status alone.

## Prioritised execution

1. P0 — Resolve all native CI failures/cancellations and safety-critical visual contradictions before marketing.
2. P1 — Audit actual current screenshots and replace stale/inconsistent ones from the current signed build.
3. P1 — Tighten shared design tokens and accessibility contrast/typography/surface rules.
4. P1 — Refine iPhone Library, review, comparison and Swipe Clean layouts.
5. P1 — Refine macOS Archive Review Studio hierarchy and responsive toolbar.
6. P2 — Re-review onboarding and Pro hero composition/crops.
7. P2 — Final icon micro-size QA and store screenshot sequence/localization QA.
8. Release — Physical iPhone and Mac acceptance, accessibility audit, Instruments pass, signed archive verification.

## Acceptance criteria

- No missing assets, broken asset references, or unexplained manifest/checksum drift.
- No regressions in photo selection, keeper protection, cleanup, quarantine, restore, purchase or privacy behavior.
- No clipping at supported minimum window sizes or largest supported text sizes.
- Contrast and accessibility states pass automated and manual native review.
- App Store screenshots faithfully represent the exact shipping build.
- Native CI jobs are green and physical-device acceptance is recorded separately.
- Any code changes are reviewed in a PR; do not merge automatically.

## Known validation limit at plan creation

The latest observed PR #44 workflow run had `visual-assets = success` and `portable-core = success`; `native-mac` and `native-ios` were cancelled. This document records a scoped execution plan; it does not claim that the visual redesign or native QA has been completed.
