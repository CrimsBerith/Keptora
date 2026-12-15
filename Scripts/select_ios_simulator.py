#!/usr/bin/env python3
"""Print the UDID of the iPhone simulator that local gates and CI should use.

An explicit IOS_SIMULATOR_ID (or KEPTORA_SIMULATOR_ID) wins. Otherwise the newest
installed iOS runtime that has an available iPhone is used, and within it the first
model from PREFERRED_MODELS that exists, then any iPhone (sorted by name).
Exits 69 with a one-line message, never a traceback, when no iPhone simulator exists.
"""
import json
import os
import re
import subprocess
import sys

PREFERRED_MODELS = ("iPhone 17 Pro", "iPhone 16 Pro")


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(69)


def runtime_version(identifier: str):
    match = re.search(r"\.iOS-(\d+)(?:-(\d+))?(?:-(\d+))?$", identifier)
    return tuple(int(part or 0) for part in match.groups()) if match else None


def main() -> None:
    for variable in ("IOS_SIMULATOR_ID", "KEPTORA_SIMULATOR_ID"):
        explicit = os.environ.get(variable, "").strip()
        if explicit:
            print(explicit)
            return
    try:
        listing = subprocess.run(
            ["xcrun", "simctl", "list", "devices", "available", "-j"],
            check=True, capture_output=True, text=True,
        ).stdout
        devices = json.loads(listing).get("devices", {})
    except FileNotFoundError:
        fail("xcrun was not found; install Xcode and select it with xcode-select.")
    except subprocess.CalledProcessError as error:
        fail(f"'xcrun simctl list' failed ({error.returncode}): {error.stderr.strip()}")
    except json.JSONDecodeError:
        fail("'xcrun simctl list' returned output that is not JSON.")

    runtimes = []
    for identifier, items in devices.items():
        version = runtime_version(identifier)
        phones = [d for d in items if d.get("isAvailable", True) and d.get("name", "").startswith("iPhone")]
        if version is not None and phones:
            runtimes.append((version, identifier, phones))
    if not runtimes:
        fail("no available iPhone simulator. Install an iOS runtime in Xcode > Settings > Components "
             "or create one with 'xcrun simctl create', or set IOS_SIMULATOR_ID.")
    version, identifier, phones = max(runtimes, key=lambda runtime: runtime[0])
    for model in PREFERRED_MODELS:
        for phone in phones:
            if phone["name"] == model:
                choice = phone
                break
        else:
            continue
        break
    else:
        choice = sorted(phones, key=lambda phone: phone["name"])[0]
    print(f"Using {choice['name']} on iOS {'.'.join(map(str, version))} ({choice['udid']})", file=sys.stderr)
    print(choice["udid"])


if __name__ == "__main__":
    main()
