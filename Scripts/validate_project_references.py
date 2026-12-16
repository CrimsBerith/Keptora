#!/usr/bin/env python3
"""Every Swift source in the app and test folders must be compiled by the Xcode project.

The project file is resolved into full repository paths through its group tree, so a file
only matches when its exact path is referenced (a same-named file in another folder, or a
name that merely contains the basename, no longer counts) and it is in a Sources phase.
"""
from pathlib import Path, PurePosixPath
import re
import sys

root = Path(__file__).resolve().parents[1]
project = (root / "Keptora.xcodeproj/project.pbxproj").read_text()

# Collect every object as id -> body text (single-line and multi-line objects).
objects: dict[str, str] = {}
current_id = None
buffer: list[str] = []
for line in project.splitlines():
    if current_id is None:
        match = re.match(r"^\t\t([0-9A-F]{24}) (?:/\*.*?\*/ )?= \{(.*)$", line)
        if not match:
            continue
        if match.group(2).endswith("};"):
            objects[match.group(1)] = match.group(2)
        else:
            current_id, buffer = match.group(1), [match.group(2)]
    elif line == "\t\t};":
        objects[current_id] = "\n".join(buffer)
        current_id = None
    else:
        buffer.append(line)


def field(body: str, name: str):
    match = re.search(rf"(?:^|[\s;{{]){name} = (\"(?:[^\"\\]|\\.)*\"|[^;\s]+);", body)
    return match.group(1).strip('"') if match else None


def children(body: str) -> list[str]:
    match = re.search(r"children = \((.*?)\);", body, re.DOTALL)
    return re.findall(r"([0-9A-F]{24})", match.group(1)) if match else []


main_group = re.search(r"mainGroup = ([0-9A-F]{24});", project)
if not main_group:
    print("Could not find the project's main group.")
    sys.exit(1)

resolved: dict[str, PurePosixPath] = {}


def walk(object_id: str, parent: PurePosixPath) -> None:
    body = objects.get(object_id, "")
    tree = field(body, "sourceTree")
    path = field(body, "path")
    base = PurePosixPath() if tree == "SOURCE_ROOT" else parent
    location = base / path if path else base
    isa = field(body, "isa")
    if isa in ("PBXGroup", "PBXVariantGroup"):
        for child in children(body):
            walk(child, location)
    elif isa == "PBXFileReference":
        resolved[object_id] = location


walk(main_group.group(1), PurePosixPath())
# Build files carry their phase in the leading comment: "/* Name.swift in Sources */".
compiled_refs = set(re.findall(
    r"[0-9A-F]{24} /\* [^*]+\.swift in Sources \*/ = \{isa = PBXBuildFile; fileRef = ([0-9A-F]{24})",
    project))
referenced = {path.as_posix(): ref for ref, path in resolved.items()}

missing, not_compiled = [], []
for folder in ("Keptora", "KeptoraTests", "KeptoraUITests", "KeptoraiOS", "KeptoraiOSTests", "KeptoraiOSUITests"):
    for path in sorted((root / folder).rglob("*.swift")):
        relative = path.relative_to(root).as_posix()
        ref = referenced.get(relative)
        if ref is None:
            missing.append(relative)
        elif ref not in compiled_refs:
            not_compiled.append(relative)
if missing or not_compiled:
    if missing:
        print("Swift files missing from Xcode project (exact path not referenced):")
        print("\n".join(f"- {item}" for item in missing))
    if not_compiled:
        print("Swift files referenced by the Xcode project but not in any Sources phase:")
        print("\n".join(f"- {item}" for item in not_compiled))
    sys.exit(1)
print("All Swift sources are referenced by exact path and compiled by the Xcode project.")
