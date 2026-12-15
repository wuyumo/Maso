#!/usr/bin/env python3
"""Find every App Preview video ever attached to any version of the app."""
import sys

sys.path.insert(0, "scripts")
import asc_api as api  # noqa: E402

APP_ID = "6776689750"


def main() -> None:
    versions = api.call(f"apps/{APP_ID}/appStoreVersions?filter[platform]=IOS&limit=10")
    for version in versions["data"]:
        attrs = version["attributes"]
        vid = version["id"]
        locs = api.call(f"appStoreVersions/{vid}/appStoreVersionLocalizations?limit=50")
        total_sets = 0
        details = []
        for loc in locs["data"]:
            lid = loc["id"]
            locale = loc["attributes"]["locale"]
            sets = api.call(
                f"appStoreVersionLocalizations/{lid}/appPreviewSets"
                "?limit=20&include=appPreviews"
            )
            if not sets["data"]:
                continue
            total_sets += len(sets["data"])
            for pset in sets["data"]:
                linked = pset.get("relationships", {}).get("appPreviews", {}).get("data", [])
                details.append(f"{locale}:{pset['attributes'].get('previewType')}"
                               f"({len(linked)})")
        print(f"{attrs['versionString']:8s} {attrs['appStoreState']:20s} "
              f"previewSets={total_sets} {details[:6]}")


if __name__ == "__main__":
    main()
