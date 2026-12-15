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


## Attached audit incorporated — 14 December 2026

Source: user-provided **“Keptora: hata, hız ve iyileştirme raporu (14 Aralık).pdf”**, based on `main` at `048d92f` after PR #43. The report says it was a code-reading audit: no Swift/Xcode build or tests were run; six Python validators passed; CI results were not available to that audit. Treat findings marked “muhtemel” (probable) as hypotheses until reproduced.

The report inventory is **0 critical, 3 high, 22 medium, 31 low, about 20 very small**, plus **21 performance/optimization findings**. It says PR #40–#43 fixes were present and correct, with the Live Photo video limitation noted below.

### High-priority findings from the report

- **Y1 — Burst groups can feed unsafe deletion suggestions.** Time/aspect-ratio grouping can treat visually different consecutive photos as a burst; those candidates can reach bulk “select suggestions”, even when visual similarity is disabled. Required: only allow burst suggestions with visual-similarity evidence; respect the similarity setting; exclude unverified burst members from bulk selection.
- **Y2 — Flaky iOS main-actor timing test.** The report attributes intermittent main-branch CI failures to app startup/Photos scanning competing with the timing test; the same test was run in Debug and ReleaseTesting. Required: isolate startup work under XCTest, use a monotonic clock, measure stable percentiles and avoid double-running the same timing test without reason.
- **Y3 — Public repository contained personal App Review contact details.** The report identified exposure in App Store/release metadata. This plan deliberately does not reproduce those details. Required: keep real contact data in untracked local release inputs, verify tracked templates contain placeholders, and decide separately whether Git history needs sensitive-data remediation. Removing values from the current tree does not erase old Git history.

### Medium-priority functional findings (O1–O22)

**Core**
- **O1:** Hidden-copy scoring can select a hidden item as keeper and recommend the visible copy for deletion.
- **O2:** Live Photo video metadata may be changed before the paired still image is checked for re-encoding; the resulting message can incorrectly say nothing changed.
- **O3:** Exact `modificationDate` comparisons can report false selection changes after Photos updates metadata.
- **O4:** A 15-second (60-second network) timeout can cover the entire Photos hash operation, preventing large videos from being compared and producing a generic timeout instead of the item name.
- **O5:** iCloud Drive download wait is capped at 30 seconds, potentially misclassifying large files as inaccessible.
- **O6:** Overlapping scans may publish old scan results into a new session; use and verify session identity.
- **O7:** A restore collision with a file already at the destination can stop the whole restore batch instead of allowing the remaining items to restore.

**iPhone**
- **O8:** An inaccessible folder bookmark can reappear on every launch; the user cannot remove it and connection errors are not surfaced.
- **O9:** One unreadable recovery folder can fail the entire library load and skip Photos change tracking.
- **O10:** Reused/prepared gallery cells may show stale selection state after batch selection.
- **O11:** Month headings can repeat and “oldest” ordering can disagree with the date used to build sections.

**Mac**
- **O12:** Cmd-A in duplicate/similar/burst findings may select keepers as well as candidates; review UI does not sufficiently warn before group-wide removal.
- **O13:** Keep/Protect can reset the gallery to the top and lose the user's place.
- **O14:** A disconnected external disk bookmark may block a scan or stall the main actor.
- **O15:** A retained fallback NSWindow may cause duplicate-window/lifetime issues.
- **O16:** “Remove Location for Privacy” mutates the original file with no confirmation, history entry or undo.
- **O17:** Pro copy says “Unlimited cleanup & tools”, while the report says the actual entitlement only removes the 100-item suggestion-selection limit. Marketing and paywall claims must match the shipped entitlement exactly.
- **O18:** Dragging a file may attach its entire parent folder rather than the selected item; only the first item may be processed.

**CI/configuration**
- **O19:** Bounded release command logs are not uploaded/printed usefully on failure.
- **O20:** Simulator selection is nondeterministic.
- **O21:** `configure_release_identifiers.sh` is stale and may damage current project/version settings; do not run it until repaired or retired.
- **O22:** “%lld items in this group” lacks plural handling in all four languages.

### Low-priority findings (D1–D31)

- **Core D1–D7:** Unmoved operations can appear as restored; hard links may inflate duplicate/free-space estimates; folder video dimensions/duration are missing; cache commit failures can desynchronise counters; an old checkpoint can overwrite a newer one; search can match unrelated numbers/names/parent folders; Photos errors are classified using English strings and may fail in other locales.
- **iPhone D8–D17:** Failed Photos deletions may appear successful in history; protected-photo swipe feedback may be missing; undo hint overstates undo depth; swipe deck count may differ from deletion count; “select all” in Suggestions may omit scoped assets; hidden photos can skew counts; batch selectors may use stale filters; purchase can be reversed if entitlement arrives late; initial-load Photos changes may be missed; legacy selection helpers may bypass keeper protection.
- **Mac D18–D24:** Keeper check verifies existence but not whether the file changed; Undo may affect search-field text; sidebar/gallery state can diverge after relaunch; StoreKit cancellation/verification/offer-code/startup edge cases; comparison may download iCloud originals without asking; “Large Videos” may show all videos without a size threshold; language switching may leave persisted status/menu strings in the old language.
- **CI/release D25–D31:** Some stale-marked string catalog entries are still used; hard-coded version allowlists may reject the next version; audit invariant script may silently pass if a file is missing and the report questions its claimed check count; the wrong privacy manifest copy may be validated; app category metadata differs; project reference validation may not compare Xcode project and project.yml consistently; release templates may be stale.

### Performance and optimization findings (H1–H21)

- **Core H1–H9:** Checkpoints repeatedly re-encode all completed entries; exact grouping hashes too many mixed Photos/folder items because coarse-hash prefilter is not wired; cleanup hashes each file three times; partial publishes repeatedly hit disk for unique references; folder identity work repeats per item; cache key creation serializes parallel work; Photos hashing loads entire images into memory (ProRAW risk); search normalizes all fields on each query; `groupsByAsset` is recomputed on access.
- **iPhone H10–H15:** App foregrounding reloads the entire library; every Photos change triggers a full rescan rather than incremental changeDetails; folder-only loads cause repeated main-thread published Set changes; gallery snapshots are rebuilt on the main thread about every 1.5 seconds; every selection tap sorts and writes UserDefaults plus two JSON files; review-screen companion omissions are recalculated repeatedly.
- **Mac H16–H19:** Selection reconciliation repeatedly walks all items and computes old identity hashes (reported as potentially O(n²)); review screen repeatedly lists disk contents; file/Photos changes trigger immediate full rescans including Keptora's own quarantine moves; large view collections and video thumbnails are rebuilt/loaded without adequate bounds.
- **CI H20–H21:** Documentation-only changes trigger expensive macOS work; StoreKit causes a second Mac build, validators run redundantly, result bundles are uploaded even on success, and DerivedData/pip caching could be improved.

### Additional recommendations and very-small items in the source report

The report also recommends partial free-quota selection instead of rejecting an entire batch, Mac keyboard shortcuts for stopping scans/review/delete, iPhone thumbnail prefetching and cache clearing, full-screen zoom and iCloud download progress, correct paywall presentation from Settings, expiry/cleanup of persisted keeper choices, and strict concurrency for KeptoraCore.

It notes test-quality gaps (non-hermetic UserDefaults/cache use, missing StoreKit/guard/cross-disk/video-similarity tests, UI helpers that silently skip missing elements, and a selection-reset test that may pass without exercising behavior), plus release/documentation cleanup and missing DE/FR App Store copy. Very-small findings include integer overflow risks, alert sentence splitting, locale-aware error text, unused code, swipe-card cleanup, Swift 6 deinit concerns, undocumented URL schemes, localised coordinate formatting, stale error clearing, cache controls during scans, simulator absence handling, missing Mac strings lint, StoreKit description drift and old temporary paths.

### How this report changes the work order

1. **P0 safety before polish:** Y1 burst-selection safety; O1 keeper/hidden-copy scoring; O2 Live Photo paired-file atomicity; O12 bulk selection/keeper protection; O16 destructive location-metadata confirmation/undo; O17 truthful Pro wording; Y3 release-contact privacy.
2. **P0 reliability:** O6 scan-session isolation, O7 restore batch resilience, O8/O9 folder/recovery load resilience, O18 drag-and-drop scope, Y2 stable iOS CI timing test.
3. **P1 performance:** H1/H2/H7 first (checkpoint I/O, coarse hash prefilter, streaming hash/memory); then H10/H11/H13/H14 and H16–H19 (foreground/change incremental updates, gallery rebuild and selection/thumbnail costs).
4. **P1 visual polish:** current screenshots and screen states only after the above product semantics are accurate; ensure paywall/Pro, keeper protection, deletion confirmation, restore and history visuals describe real behavior.
5. **P2 consistency and release:** accessibility, localization/plurals, deterministic simulator, release scripts/templates, manifest/project validation and the remaining D-series cleanup.

### Source limitations

This attached report is a code-review snapshot from 14 December, not proof that each item remains present on the current branch. Re-check every finding against the current commit before changing code; reproduce probable findings; add regression tests; then run Xcode builds, iPhone/Mac UI tests and physical-device checks. The report's six passing Python validators do not establish that Swift code builds or native tests pass.


## Progress check against pending code PR #44 (15 December 2026)

PR #44 (`claude/full-scan-fixes-1215`, head `b343fbb05bb8aadaf9b4259a6f7433be3872f60e`) is still a **draft PR against main**. Its description states that the December review findings are addressed except for its explicit “Not changed” list. The following are therefore **proposed in the pending branch, not yet part of main or release-accepted**.

### Source findings with implementation evidence spot-checked

| PDF finding | PR #44 implementation/status | Evidence checked |
|---|---|---|
| Y1 — Time-only burst grouping | Time alone no longer creates a burst. Members must share camera burst ID or be joined by visual-match evidence. | `BurstSequenceAnalyzer.swift`; `BulkCleanupPolicyTests.swift` tests time-only exclusion and explicit evidence |
| Y2 — Flaky iOS main-actor timing test | `ContinuousClock` used; first setup samples excluded; test no longer runs twice in both standard and optimized test steps. | `KeptoraiOSTests.swift`; workflow diff |
| Y3 — Public App Review contact | Current tracked contact fields are replaced with local/untracked input placeholders. **Git history still contains the old values**, as PR #44 itself notes. | `.gitignore`, release templates, PR #44 “Not changed” |
| O1 — Hidden item selected as keeper | Hidden item receives a small score penalty, so the visible copy stays keeper; regression test asserts this. | `LibraryModels.swift`; `BulkCleanupPolicyTests.swift` |
| O2 — Live Photo paired-video ordering | Still image is checked/processed first; when it cannot be copied without re-encoding, the paired movie is left untouched. | `MetadataDoctorEngine.swift` |
| O3 — Photos metadata-only date bumps | PR description states the revision check tolerates metadata-only date changes. | PR #44 description |
| O4 — Photos hash timeout scope | Image/video Photos requests have per-request stall limits; file hashing after a local resource is returned is not cut off by the old whole-hash deadline. | `PhotoLibrarySourceAdapter.swift` |
| O5 — iCloud Drive fixed 30-second wait | Wait now monitors progress and scales the total cap by file size (bounded to one hour). | `FolderSourceAdapter.swift` |
| O6 — Overlapping scan sessions | PR description states stale scan batches are dropped using session/generation checks. | PR #44 description |
| O7 — Restore stuck on a file already restored | Restore skips an item already back at its original path; a regression test covers a file edited after an earlier partial restore. | `FolderQuarantineExecutor.swift`; `KeptoraCoreTests.swift` |
| O9 — One unreadable recovery folder fails full iPhone load | Recovery catalogue errors are isolated per connected folder and surfaced as an issue instead of aborting the entire load. | `MobileKeptoraStore.swift` |
| O11 — Duplicate month headers / inconsistent order | A shared gallery date-order function is used by catalogue load and scan result paths. | `MobileKeptoraStore.swift` |
| O17 — Inaccurate Pro “unlimited cleanup” claim | PR description says the badge now accurately describes the entitlement; it no longer promises unrelated unlimited tools. | PR #44 description |
| O19 — Release command logs hidden | Workflow now uploads bounded logs and tails them on failure. | `apple-validation.yml`, `Scripts/run_bounded.py` changed in PR #44 |
| O20 — Random simulator selection | PR description states the simulator selection is made predictable. | PR #44 description |
| O22 — Missing plural for group item count | Four-language plural variants are present in the string catalog. | `Localizable.xcstrings` |

PR #44 also describes changes for O8, O10, O12–O16 and O18 (unavailable folder visibility, gallery reload/cell behavior, keeper-safe Cmd-A, scroll position, unavailable Mac sources, window lifecycle, location privacy confirmation, accurate folder drag/drop). These are recorded as **PR-description coverage**; they still need the native test/device acceptance gate.

### Explicitly unresolved or owner-decision items

PR #44 explicitly lists the following as not changed:
- Old sensitive contact values remain in **Git history** even though the current tree has local-only templates. A history rewrite is a separate, potentially disruptive action and has not been attempted.
- The legal name in the privacy policy.
- Whether “Worth Reviewing” and Screenshots bulk selection should be Pro-gated on iOS.
- Whether Mac should offer a partial free allowance.
- Whether closing the last window should quit the Mac app.
- DE/FR App Store metadata.
- Repo cleanup of agent files and old drafts.
- Incremental PhotoKit change handling (currently debounced, not incremental).
- Streaming Photos hashing and the coarse-hash prefilter.

These are not silently marked resolved. Product/owner decisions stay separate from code defects.

### Latest native validation status observed

For PR #44 workflow run `49563873461`:
- `portable-core`: success.
- `visual-assets`: success.
- `native-mac`: in progress at the latest check.
- `native-ios`: cancelled in that attempt.

An earlier run on commit `169ad102` failed one iOS UI assertion in `testVerySimilarKeeperAndSelectOthersWorkInsideGallery`. The log shows the failure occurred in the older test expectation that the review bar should disappear after one Undo. The latest PR #44 source updates this test to expect the new two-step Undo contract (selection is undone first; the user's keeper choice remains; a second Undo clears it). The revised assertion still needs a fresh iOS run.

Workflow: https://github.com/CrimsBerith/Keptora/actions/runs/49563873461  
PR: https://github.com/CrimsBerith/Keptora/pull/44

### Gate before closing this phase

- [ ] Re-run the latest iOS native workflow for PR #44 and inspect the result bundle.
- [ ] Confirm the currently running Mac native workflow completes successfully.
- [ ] Confirm all visual-asset and portable-core jobs remain green on the final PR head.
- [ ] Review the updated iPhone and Mac screenshot attachments against current UI.
- [ ] Do not mark native acceptance or the 14 December audit fully closed until those gates pass.


## Visual asset and current capture inspection (15 December 2026)

The current artwork and store captures were inspected before deciding what to replace.

### Existing in-app illustrations

- `onboarding_privacy.png`, `onboarding_proof.png`, `onboarding_restore.png` and `paywall_hero.png` are all 1536×1024 PNGs with a matching provenance/checksum manifest.
- Their art direction is consistent: light lavender studio settings, soft natural lighting, photo-print motifs, glass-like forms and restrained violet accents.
- The current set is already high resolution and visually coherent. A replacement should improve the composition and detail while retaining this palette and photography-first language. A dark neon/green dashboard treatment is not compatible with the shipped brand and must not replace these illustrations.
- Keep the accepted assets until a complete replacement set has been reviewed side-by-side in light/dark mode and in the actual onboarding/paywall layouts.

### App Store screenshot set

`AppStore/Screenshots/README.md` records 26 native app captures:
- iPhone 6.9-inch and 6.5-inch sizes, English and Turkish: 5 frames per locale/size.
- Mac: 6 native 1440×900 captures.
- The iPhone capture pipeline uses real app screens and realistic photo scenes, not conceptual UI artwork.

Spot checks of the 6.9-inch English Library and Pro screenshots confirm:
- Library shows actual photo content, scan results and visible cleanup controls.
- Pro screenshot accurately says the one-time purchase removes the 100-item bulk suggestion-selection limit and that manual selection, privacy and recovery remain available without Pro.
- These screenshots should not be manually painted over or replaced with generated UI mockups. Re-capture them from the shipping build after the UI changes are accepted.

### CI screenshot evidence

The 15 December iPhone UI-test artifact contains current simulator captures, but some test fixtures intentionally show thumbnail placeholders or synthetic media. Use those for layout/interaction diagnostics only; they are not App Store marketing assets. Only the designated native screenshot-capture tests and an exact shipping build may supply store images.

### Current design decision

- Preserve the existing Keptora violet/lavender family and light/dark adaptive surfaces.
- Do not introduce a new unrelated green brand palette or make a static marketing collage look like a shipped app screen.
- Refresh each illustration as an individual 3:2 still-life artwork with the current visual language, then update the image file, Contents.json (only if needed), manifest/checksum and screenshot crops together in one reviewed asset PR.
- No current App Store screenshot or production image asset has been replaced by this plan.


### macOS CI capture review

The successful 15 December Mac UI-test artifact includes eight screenshot attachments. The reviewed contact sheet is primarily Settings, denied-Photos startup and synthetic fixture-startup/loading states; it is useful for native interaction/accessibility diagnostics, but it is not the six-frame Mac App Store marketing set. Do not copy these test attachments into `AppStore/Screenshots/Mac`.

The latest Mac CI attempt completed successfully for:
- Shared Apple core/recovery tests
- macOS build and unit tests
- macOS product UI tests
- Signed StoreKit purchase/restore integration
- ReleaseTesting optimized unit tests
- Native 2,000/3,000-item measurement and screenshot export steps

The iOS native job was re-queued separately after the cancelled attempt and is awaiting a runner. This is still a required acceptance gate.
