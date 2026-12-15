#!/usr/bin/env python3
"""Check Mac and iOS UI strings and destructive-operation error messages in EN/TR/FR/DE.

Fixed keys and SwiftUI-interpolated keys (each \\(...) matched against a catalogue format
specifier) must exist, and every TR/FR/DE unit, plural variations included, must be
translated (state "new", "needs_review" or a missing unit fails). Rendered layout still
requires native/device acceptance.
"""
import json
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
catalogue = json.loads((root / "Keptora/Resources/Localizable.xcstrings").read_text())["strings"]
paths = list((root / "Keptora/App").glob("*.swift")) + list((root / "Keptora/Features").rglob("*.swift"))
patterns = [r'(?:Text|Label|Button|Menu|Toggle|Picker|ProgressView|DisclosureGroup|Section|CommandMenu|L10n\.tr|L10n\.format|L10n\.plural|ReviewText\.tr|ReviewText\.format|\.alert|\.confirmationDialog|\.navigationTitle|\.accessibilityLabel|\.accessibilityHint|\.help)\("([^"\n]*)"', r'\.accessibilityAction\(named:\s*Text\("([^"\n]*)"\)', r'String\(localized:\s*"([^"\n]*)"']
keys = set()
runtime_interpolated = set()
for path in paths:
    for pattern in patterns:
        keys.update(re.findall(pattern, path.read_text()))
ios_paths = list((root / "KeptoraiOS").rglob("*.swift"))
ios_patterns = patterns
for path in ios_paths:
    for pattern in ios_patterns:
        keys.update(re.findall(pattern, path.read_text()))
for name in ("FolderQuarantineExecutor.swift", "PhotoLibrarySourceAdapter.swift"):
    path = root / "Packages/KeptoraCore/Sources/KeptoraCore" / name
    for message in re.findall(r'cleanupNotPermitted\("([^"\n]*)"\)', path.read_text()):
        # A plain Swift String is interpolated before lookup, so it can never match a key.
        (runtime_interpolated if "\\(" in message else keys).add(message)
# Follow known text-producing mappings. Never scan all return literals: SF Symbol
# names, internal identifiers and algorithm versions are not translation keys.
for name, properties in {
    "AnalysisModels.swift": ("titleKey", "keeperReason"),
    "QualityAssessment.swift": ("titleKey",),
    "LibraryWorkflow.swift": ("statusKey",),
}.items():
    source = (root / "Packages/KeptoraCore/Sources/KeptoraCore" / name).read_text()
    for property_name in properties:
        for match in re.finditer(r'(?:var|func)\s+' + property_name + r'\b[^\{]*\{', source):
            start = match.end(); depth = 1; end = start
            while depth and end < len(source):
                depth += (source[end] == "{") - (source[end] == "}"); end += 1
            keys.update(re.findall(r'return\s+"([^"\n]*)"', source[start:end]))
keys.update(("Preserve Original and Save Current Session", "Retry Saving"))
FORMAT_SPECIFIER = r"%(?:\d+\$)?(?:lld|ld|lu|llu|d|u|lf|f|@)"


def interpolated_pattern(key):
    """Regex for the catalogue key SwiftUI derives from an interpolated literal, or None
    when the captured literal is cut off (an interpolation that itself contains quotes)."""
    parts, index, depth, literal = [], 0, 0, ""
    while index < len(key):
        if depth == 0 and key.startswith("\\(", index):
            parts.append(re.escape(literal)); literal = ""
            depth, index = 1, index + 2
            continue
        if depth:
            depth += (key[index] == "(") - (key[index] == ")")
            if depth == 0:
                parts.append(FORMAT_SPECIFIER)
        else:
            literal += key[index]
        index += 1
    if depth:
        return None
    parts.append(re.escape(literal))
    return re.compile("".join(parts))


def units(localization):
    # A localization is either a plain stringUnit or plural/device variations.
    if "stringUnit" in localization:
        return [localization["stringUnit"]]
    found = []
    for variation in localization.get("variations", {}).values():
        for case in variation.values():
            found.extend(units(case))
    return found


missing, untranslated, unresolved = [], [], []
checked = set()
for key in sorted(keys):
    if not key or key.isnumeric():
        continue
    if "\\(" in key:
        pattern = interpolated_pattern(key)
        if pattern is None:
            unresolved.append(key)
            continue
        matches = [candidate for candidate in catalogue if pattern.fullmatch(candidate)]
        if not matches:
            missing.append(f"en: {key}")
            continue
        catalogue_keys = matches
    else:
        catalogue_keys = [key]
    for catalogue_key in catalogue_keys:
        checked.add(catalogue_key)
        localizations = catalogue.get(catalogue_key, {}).get("localizations", {})
        for language in ("en", "tr", "fr", "de"):
            if language == "en" and catalogue_key in catalogue:
                # xcstrings uses its English source key when no explicit EN override exists.
                continue
            found = units(localizations.get(language, {}))
            if not found or not all(str(unit.get("value", "")).strip() for unit in found):
                missing.append(f"{language}: {catalogue_key}")
            elif any(unit.get("state") != "translated" for unit in found):
                untranslated.append(f"{language}: {catalogue_key}")
problems = []
if missing:
    problems.append("Incomplete translations:\n" + "\n".join(missing))
if untranslated:
    problems.append("Not marked translated (new / needs_review):\n" + "\n".join(untranslated))
if problems:
    raise SystemExit("\n".join(problems))
for message in sorted(runtime_interpolated):
    print(f"WARNING: error message is interpolated before localization and stays English: {message}")
if unresolved:
    print(f"NOTE: {len(unresolved)} interpolated literals contain nested quotes and were not matched")
print(f"PASS: {len(checked)} fixed, interpolated and mapped Mac & iOS UI/error keys checked in EN/TR/FR/DE")
