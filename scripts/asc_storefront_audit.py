#!/usr/bin/env python3
"""Audit what is actually attached to the live 3.0.2 App Store listing.

Read-only. Answers: does any locale carry an App Preview video, and which
screenshot display types / counts are attached per locale.
"""
import sys

sys.path.insert(0, "scripts")
import asc_api as api  # noqa: E402

APP_ID = "6776689750"


def main() -> None:
    versions = api.call(f"apps/{APP_ID}/appStoreVersions?filter[platform]=IOS&limit=1")
    version = versions["data"][0]
    vid = version["id"]
    print(f"LIVE VERSION {version['attributes']['versionString']} "
          f"({version['attributes']['appStoreState']}) id={vid}")

    locs = api.call(f"appStoreVersions/{vid}/appStoreVersionLocalizations?limit=50")
    for loc in locs["data"]:
        lid = loc["id"]
        locale = loc["attributes"]["locale"]
        print("=" * 60)
        print(f"LOCALE {locale}")

        previews = api.call(
            f"appStoreVersionLocalizations/{lid}/appPreviewSets"
            "?limit=20&include=appPreviews"
        )
        included = {}
        for item in previews.get("included", []):
            included.setdefault(item["type"], []).append(item)

        print(f"  previewSets: {len(previews['data'])}")
        for pset in previews["data"]:
            attrs = pset["attributes"]
            linked = pset.get("relationships", {}).get("appPreviews", {}).get("data", [])
            print(f"    - type={attrs.get('previewType')} previews={len(linked)}")
            for prev in included.get("appPreviews", []):
                if not any(x["id"] == prev["id"] for x in linked):
                    continue
                pa = prev["attributes"]
                state = (pa.get("assetDeliveryState") or {}).get("state")
                print(f"        file={pa.get('fileName')} state={state} "
                      f"mime={pa.get('mimeType')}")

        shots = api.call(
            f"appStoreVersionLocalizations/{lid}/appScreenshotSets"
            "?limit=20&include=appScreenshots"
        )
        print(f"  screenshotSets: {len(shots['data'])}")
        for sset in shots["data"]:
            attrs = sset["attributes"]
            linked = sset.get("relationships", {}).get("appScreenshots", {}).get("data", [])
            print(f"    - {attrs.get('screenshotDisplayType')}: {len(linked)} images")


if __name__ == "__main__":
    main()
