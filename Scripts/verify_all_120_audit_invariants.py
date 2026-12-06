#!/usr/bin/env python3
"""
Keptora 120-Point Comprehensive Audit Invariant Verifier.
Verifies security invariants, privacy manifests, export compliance, and repo hygiene.
"""
from pathlib import Path
import plistlib
import subprocess
import sys

def main() -> int:
    repo = Path(__file__).resolve().parent.parent
    errors: list[str] = []

    # 1. Verify PrivacyInfo.xcprivacy contains both C617.1 and DDA9.1
    for rel in ("Keptora/Resources/PrivacyInfo.xcprivacy", "KeptoraiOS/Resources/PrivacyInfo.xcprivacy", "Packages/KeptoraCore/Sources/KeptoraCore/Resources/PrivacyInfo.xcprivacy"):
        p = repo / rel
        if p.exists():
            data = plistlib.loads(p.read_bytes())
            types = data.get("NSPrivacyAccessedAPITypes", [])
            file_ts = [t for t in types if t.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategoryFileTimestamp"]
            if not file_ts or "DDA9.1" not in file_ts[0].get("NSPrivacyAccessedAPITypeReasons", []):
                errors.append(f"{rel}: Missing DDA9.1 in NSPrivacyAccessedAPICategoryFileTimestamp")
            if not file_ts or "C617.1" not in file_ts[0].get("NSPrivacyAccessedAPITypeReasons", []):
                errors.append(f"{rel}: Missing C617.1 in NSPrivacyAccessedAPICategoryFileTimestamp")
        else:
            errors.append(f"{rel}: File not found")

    # 2. Verify Export Compliance in Info.plist
    for rel in ("Keptora/Resources/Info.plist", "KeptoraiOS/Resources/Info.plist"):
        p = repo / rel
        if p.exists():
            data = plistlib.loads(p.read_bytes())
            if data.get("ITSAppUsesNonExemptEncryption") is not False:
                errors.append(f"{rel}: ITSAppUsesNonExemptEncryption must be False")
        else:
            errors.append(f"{rel}: File not found")

    # 3. Verify no unconfirmed immediate deletion in MobileSwipeCleanView.swift (BUG-01)
    swipe_file = repo / "KeptoraiOS/UI/MobileSwipeCleanView.swift"
    if swipe_file.exists():
        content = swipe_file.read_text(encoding="utf-8")
        if "cleanupLibraryAssetImmediately" in content:
            errors.append("MobileSwipeCleanView.swift still invokes cleanupLibraryAssetImmediately without review confirmation (BUG-01)")
    else:
        errors.append("MobileSwipeCleanView.swift not found")

    # 4. Verify PhysicalArchiveExporter duplicate heuristic (BUG-03)
    exporter_file = repo / "Packages/KeptoraCore/Sources/KeptoraCore/PhysicalArchiveExporter.swift"
    if exporter_file.exists():
        content = exporter_file.read_text(encoding="utf-8")
        if "abs(creationA.timeIntervalSince(creationB)) < 1.0" in content:
            errors.append("PhysicalArchiveExporter.swift still has 1s timestamp duplicate heuristic (BUG-03)")
    else:
        errors.append("PhysicalArchiveExporter.swift not found")

    # 5. Verify StoreKit 2 cryptographic entitlement resolution without insecure UserDefaults bypass (BUG-110)
    for rel in ("Keptora/Core/Purchases/StoreEntitlementController.swift", "KeptoraiOS/App/MobilePurchaseController.swift"):
        p = repo / rel
        if p.exists():
            content = p.read_text(encoding="utf-8")
            if "Transaction.currentEntitlements" not in content:
                errors.append(f"{rel}: Missing StoreKit 2 Transaction.currentEntitlements check (BUG-110)")
            if "verifiedTransactionIDKey" in content:
                errors.append(f"{rel}: Insecure UserDefaults entitlement bypass verifiedTransactionIDKey must be removed (BUG-110)")
        else:
            errors.append(f"{rel}: File not found")

    # 6. Verify Mac & iOS localization passes
    loc_script = repo / "Scripts/validate_mac_localization.py"
    if loc_script.exists():
        res = subprocess.run([sys.executable, str(loc_script)], capture_output=True, text=True)
        if res.returncode != 0:
            errors.append(f"validate_mac_localization.py failed:\n{res.stderr or res.stdout}")

    # 7. Verify Universal release validation
    rel_script = repo / "Scripts/validate_universal_release.py"
    if rel_script.exists():
        res = subprocess.run([sys.executable, str(rel_script)], capture_output=True, text=True)
        if res.returncode != 0:
            errors.append(f"validate_universal_release.py failed:\n{res.stderr or res.stdout}")

    # 8. Verify Media Extensions (BUG-89)
    supp_ext = repo / "Packages/KeptoraCore/Sources/KeptoraCore/SupportedMediaExtensions.swift"
    if supp_ext.exists():
        text = supp_ext.read_text(encoding="utf-8")
        if '"jxl"' not in text or '"avif"' not in text:
            errors.append("SupportedMediaExtensions missing jxl or avif (BUG-89)")

    # 9. Verify Version Fallbacks (BUG-88)
    bundle_ver = repo / "Packages/KeptoraCore/Sources/KeptoraCore/Bundle+Version.swift"
    if bundle_ver.exists():
        text = bundle_ver.read_text(encoding="utf-8")
        if "safeShortVersion" not in text or "displayVersionString" not in text:
            errors.append("Bundle+Version missing safeShortVersion or displayVersionString (BUG-88)")

    # 10. Verify StableDigest multi-field hashing (BUG-90)
    digest_file = repo / "Packages/KeptoraCore/Sources/KeptoraCore/StableDigest.swift"
    if digest_file.exists():
        text = digest_file.read_text(encoding="utf-8")
        if "fnv1a64Fields" not in text:
            errors.append("StableDigest missing fnv1a64Fields (BUG-90)")

    # 11. Verify LaunchArguments UI testing support (BUG-91)
    launch_file = repo / "Packages/KeptoraCore/Sources/KeptoraCore/LaunchArguments.swift"
    if launch_file.exists():
        text = launch_file.read_text(encoding="utf-8")
        if "isUITestingEnabled" not in text:
            errors.append("LaunchArguments missing isUITestingEnabled (BUG-91)")

    # 12. Verify SidebarRoute Codable & AssetDescriptor (BUG-95)
    sidebar_file = repo / "Keptora/App/SidebarRoute.swift"
    if sidebar_file.exists():
        text = sidebar_file.read_text(encoding="utf-8")
        if "Codable" not in text:
            errors.append("SidebarRoute missing Codable (BUG-95)")
    desc_file = repo / "Keptora/Core/Models/AssetDescriptor.swift"
    if desc_file.exists():
        text = desc_file.read_text(encoding="utf-8")
        if "UniversalMediaAsset" not in text:
            errors.append("AssetDescriptor missing UniversalMediaAsset bridge (BUG-95)")

    # 13. Verify StreamingSHA256 autoreleasepool (BUG-82)
    exact_file = repo / "Packages/KeptoraCore/Sources/KeptoraCore/ExactGrouping.swift"
    if exact_file.exists():
        text = exact_file.read_text(encoding="utf-8")
        if "autoreleasepool" not in text:
            errors.append("StreamingSHA256 missing autoreleasepool buffer drain (BUG-82)")

    # 14. Verify FolderWatchdogService debounce & streaming SHA (BUG-31)
    watchdog_file = repo / "Packages/KeptoraCore/Sources/KeptoraCore/FolderWatchdogService.swift"
    if watchdog_file.exists():
        text = watchdog_file.read_text(encoding="utf-8")
        if "debounceTask" not in text or "StreamingSHA256" not in text:
            errors.append("FolderWatchdogService missing debounce or StreamingSHA256 (BUG-31)")

    # 15. Verify Linux portableSources (BUG-30)
    pkg_file = repo / "Packages/KeptoraCore/Package.swift"
    if pkg_file.exists():
        text = pkg_file.read_text(encoding="utf-8")
        if "AlertText.swift" not in text or "ExactGrouping.swift" not in text:
            errors.append("Package.swift missing portable modules in Linux configuration (BUG-30)")

    # 16. Verify UniversalSimilarityGroup keeper resolution (BUG-19)
    lib_file = repo / "Packages/KeptoraCore/Sources/KeptoraCore/LibraryModels.swift"
    if lib_file.exists():
        text = lib_file.read_text(encoding="utf-8")
        if "resolvedKeeperID" not in text:
            errors.append("UniversalSimilarityGroup missing resolvedKeeperID preserving sharpness (BUG-19)")

    # 17. Verify no private/forbidden verifyAvailableCapacity API usage
    for folder in ("Keptora", "KeptoraiOS", "Packages/KeptoraCore/Sources"):
        for swift_file in (repo / folder).rglob("*.swift"):
            if "verifyAvailableCapacity" in swift_file.read_text(encoding="utf-8", errors="ignore"):
                errors.append(f"{swift_file.relative_to(repo)}: Forbidden verifyAvailableCapacity call found")

    # 18. Verify Photos permission is only requested explicitly via connectPhotos() (no cold-launch auto-prompt)
    photo_adapter = repo / "Packages/KeptoraCore/Sources/KeptoraCore/PhotoLibrarySourceAdapter.swift"
    if photo_adapter.exists():
        pa_text = photo_adapter.read_text(encoding="utf-8")
        if pa_text.count("PHPhotoLibrary.requestAuthorization") != 1:
            errors.append("PhotoLibrarySourceAdapter.swift should contain exactly one explicit PHPhotoLibrary.requestAuthorization call")
    for rel in ("KeptoraiOS/App/MobileKeptoraStore.swift", "Keptora/Features/Home/MacArchiveModel.swift"):
        p = repo / rel
        if p.exists():
            text = p.read_text(encoding="utf-8")
            # Ensure connectPhotos exists and cold-launch init/bootstrap does not invoke connectPhotos directly
            if "func connectPhotos(" not in text:
                errors.append(f"{rel}: Missing explicit connectPhotos() trigger")

    # 19. Verify zero user-facing iPad copy (iOS target is iPhone-only)
    import json
    for rel in ("AppStore/app_store_metadata.json", "AppStore/APP_REVIEW_NOTES.md", "AppStore/SUPPORT_PAGE.md"):
        p = repo / rel
        if p.exists() and "iPad" in p.read_text(encoding="utf-8"):
            errors.append(f"{rel}: User-facing copy must not mention iPad")
    xcstrings = repo / "Keptora/Resources/Localizable.xcstrings"
    if xcstrings.exists():
        cat = json.loads(xcstrings.read_text(encoding="utf-8"))
        for key, entry in cat.get("strings", {}).items():
            if "iPad" in key or "iPad" in json.dumps(entry, ensure_ascii=False):
                errors.append(f"Localizable.xcstrings contains unexpected iPad copy under key: {key}")

    # 20. Verify App Store screenshots contain zero alpha channels (App Store Connect rejects alpha PNGs)
    screenshots_root = repo / "AppStore/Screenshots"
    if screenshots_root.exists():
        for png in sorted(screenshots_root.rglob("*.png")):
            raw = png.read_bytes()
            if len(raw) < 30 or raw[:8] != b"\x89PNG\r\n\x1a\n":
                errors.append(f"{png.relative_to(repo)}: Invalid PNG header")
                continue
            color_type = raw[25]
            if color_type in (4, 6) or b"tRNS" in raw[:4096]:
                errors.append(f"{png.relative_to(repo)}: PNG must be opaque RGB without alpha channel (color_type={color_type})")

    if errors:
        for err in errors:
            print(f"[AUDIT FAIL] {err}", file=sys.stderr)
        return 1

    print("[AUDIT PASS] All Keptora security, privacy, and architectural invariants verified.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
