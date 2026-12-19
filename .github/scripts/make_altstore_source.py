#!/usr/bin/env python3
"""Write the AltStore source (source.json) for a freshly built Jarvis.ipa.

AltStore checks that a source matches the app it downloads: the version, the build number and the
privacy permissions. So everything here is read from the built app itself, never typed by hand.

Usage: make_altstore_source.py <path/to/App.app> <path/to/Jarvis.ipa> <download URL> <output.json>
Environment: GITHUB_REPOSITORY, GITHUB_REPOSITORY_OWNER, RELEASE_NOTES (optional)
"""

import datetime
import hashlib
import json
import os
import plistlib
import subprocess
import sys


def entitlements_of(app_path):
    """Entitlements embedded in the app binary (none for an unsigned build)."""
    try:
        out = subprocess.run(
            ["codesign", "-d", "--entitlements", "-", "--xml", app_path],
            capture_output=True, check=False,
        ).stdout
        if not out.strip():
            return []
        return sorted(plistlib.loads(out).keys())
    except Exception:
        return []


def main():
    app_path, ipa_path, download_url, out_path = sys.argv[1:5]

    with open(os.path.join(app_path, "Info.plist"), "rb") as f:
        info = plistlib.load(f)

    with open(ipa_path, "rb") as f:
        ipa = f.read()

    repo = os.environ.get("GITHUB_REPOSITORY", "")
    owner = os.environ.get("GITHUB_REPOSITORY_OWNER", "")
    website = f"https://github.com/{repo}" if repo else ""
    icon = (f"https://raw.githubusercontent.com/{repo}/main/"
            "OpenVision/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png") if repo else ""

    # Every "...UsageDescription" key in Info.plist is a privacy permission AltStore verifies.
    privacy = {k: v for k, v in info.items() if k.endswith("UsageDescription") and isinstance(v, str) and v}

    notes = os.environ.get("RELEASE_NOTES", "").strip() or "New Jarvis build."
    version = str(info.get("CFBundleShortVersionString", "1.0"))
    build = str(info.get("CFBundleVersion", "1"))

    source = {
        "name": "Jarvis",
        "identifier": f"io.github.{owner.lower() or 'jarvis'}.jarvis.source",
        "subtitle": "Voice assistant for Meta AI glasses",
        "description": "Jarvis: say \"Hey Jarvis\" to ask questions, see through your Meta glasses camera and remember things.",
        "iconURL": icon,
        "website": website,
        "tintColor": "29D978",
        "apps": [
            {
                "name": "Jarvis",
                "bundleIdentifier": info["CFBundleIdentifier"],
                "developerName": owner or "Jarvis",
                "subtitle": "Hey Jarvis, for your Meta glasses",
                "localizedDescription": (
                    "Voice assistant for Meta AI glasses (Meta Fury, Ray-Ban Meta, Oakley Meta). "
                    "Say \"Hey Jarvis\", ask anything, take a photo through the glasses, and ask it to "
                    "remember things. Works with ChatGPT sign-in, a free Gemini key or on-device models."
                ),
                "iconURL": icon,
                "tintColor": "29D978",
                "category": "utilities",
                "screenshots": [],
                "versions": [
                    {
                        "version": version,
                        "buildVersion": build,
                        "marketingVersion": version,
                        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                        "localizedDescription": notes,
                        "downloadURL": download_url,
                        "size": len(ipa),
                        "sha256": hashlib.sha256(ipa).hexdigest(),
                        "minOSVersion": str(info.get("MinimumOSVersion", "18.0")),
                    }
                ],
                "appPermissions": {
                    "entitlements": entitlements_of(app_path),
                    "privacy": privacy,
                },
            }
        ],
        "news": [],
    }

    with open(out_path, "w") as f:
        json.dump(source, f, indent=2, ensure_ascii=False)
    print(f"Wrote {out_path}: Jarvis {version} ({build}), {len(ipa)} bytes, "
          f"{len(privacy)} privacy permissions")


if __name__ == "__main__":
    main()
