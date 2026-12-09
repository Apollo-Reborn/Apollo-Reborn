#!/usr/bin/env python3
"""Host tests for scripts/update_source_json.py's retired-variant handling.

Run: python3 -B tests/update_source_json_tests.py
"""

from __future__ import annotations

import copy
import importlib.util
import json
import tempfile
from pathlib import Path


REPO = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("update_source_json", REPO / "scripts" / "update_source_json.py")
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)

CONFIG = json.loads((REPO / "distribution" / "config.json").read_text(encoding="utf-8"))
DOWNLOAD = "https://github.com/Apollo-Reborn/Apollo-Reborn/releases/download"
SUFFIXES = ["", "-NOEXTENSIONS", "-GLASS", "-GLASS-NOEXTENSIONS", "-GLASSICONS", "-GLASSICONS-NOEXTENSIONS"]


def release(tweak: str, published: str, suffixes: list[str]) -> dict:
    tag = f"v1.15.11_{tweak}"
    assets = [
        {
            "name": f"Apollo-Reborn-{tweak}{suffix}.ipa",
            "browser_download_url": f"{DOWNLOAD}/{tag}/Apollo-Reborn-{tweak}{suffix}.ipa",
            "size": 100 + index,
        }
        for index, suffix in enumerate(suffixes)
    ]
    assets.append({
        "name": f"com.apollo.reborn_{tweak}_iphoneos-arm.deb",
        "browser_download_url": f"{DOWNLOAD}/{tag}/com.apollo.reborn_{tweak}_iphoneos-arm.deb",
        "size": 10,
    })
    return {
        "tag_name": tag,
        "name": f"v{tweak}",
        "html_url": f"https://github.com/Apollo-Reborn/Apollo-Reborn/releases/tag/{tag}",
        "published_at": published,
        "body": f"Notes for {tweak}",
        "assets": assets,
    }


# 4.0.0 predates the GLASS Icons IPAs; 4.2.0 is the last six-IPA release.
OLD = release("4.0.0", "2026-09-01T00:00:00Z", SUFFIXES[:4])
SIX = release("4.2.0", "2026-12-04T00:00:00Z", SUFFIXES)
# After 4.2.0 the two Liquid Glass builds take the plain names.
TWO = release("4.3.0", "2027-01-10T00:00:00Z", ["", "-NOEXTENSIONS"])


def variant(output: str) -> dict:
    return next(item for item in CONFIG["variants"] if item["output"] == output)


def check(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"FAIL: {message}")
    print(f"ok - {message}")


def asset_name(releases: list[dict], output: str, rel: dict, config: dict = CONFIG) -> str | None:
    item = next(entry for entry in config["variants"] if entry["output"] == output)
    asset, _ = gen.resolve_variant_asset(rel, item, releases, config)
    return asset["name"] if asset else None


def generate(releases: list[dict]) -> tuple[dict, dict[str, dict]]:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for item in CONFIG["variants"]:
            gen.update_source_json(root / item["output"], releases, CONFIG, item)
        gen.write_release_manifest(root / "release-manifest.json", releases, CONFIG)
        config = copy.deepcopy(CONFIG)
        config["distribution"]["manifestOutput"] = "release-manifest.json"
        gen.validate_generated_sources(root, config)
        manifest = json.loads((root / "release-manifest.json").read_text(encoding="utf-8"))
        sources = {
            item["output"]: json.loads((root / item["output"]).read_text(encoding="utf-8"))
            for item in CONFIG["variants"]
        }
    return manifest, sources


gen.validate_config(CONFIG)

# Releases that carry a variant's own IPA keep serving it.
releases = [OLD, SIX]
check(asset_name(releases, "apps.json", SIX) == "Apollo-Reborn-4.2.0.ipa", "4.2.0 Standard source keeps its own IPA")
check(asset_name(releases, "apps_glass.json", SIX) == "Apollo-Reborn-4.2.0-GLASS.ipa",
      "4.2.0 Apollo Reborn source keeps the -GLASS IPA")
check(asset_name(releases, "apps_glass_icons.json", OLD) is None,
      "a release before the last GLASS Icons IPA gets no stand-in")
manifest, _ = generate(releases)
check(manifest["release"]["tweakVersion"] == "4.2.0", "six-IPA release still drives the manifest")
check(all("replacedBy" not in entry for entry in manifest["variants"].values()),
      "no manifest entry is marked replaced while every IPA ships")

# A two-IPA release after the last six-IPA release.
releases = [OLD, SIX, TWO]
expected = {
    "apps.json": "Apollo-Reborn-4.3.0.ipa",
    "apps_glass_icons.json": "Apollo-Reborn-4.3.0.ipa",
    "apps_glass.json": "Apollo-Reborn-4.3.0.ipa",
    "apps_noext.json": "Apollo-Reborn-4.3.0-NOEXTENSIONS.ipa",
    "apps_noext_glass_icons.json": "Apollo-Reborn-4.3.0-NOEXTENSIONS.ipa",
    "apps_noext_glass.json": "Apollo-Reborn-4.3.0-NOEXTENSIONS.ipa",
}
for output, name in expected.items():
    check(asset_name(releases, output, TWO) == name, f"4.3.0 {output} serves {name}")

manifest, sources = generate(releases)
check(manifest["release"]["tweakVersion"] == "4.3.0", "two-IPA release drives the manifest")
check(set(manifest["variants"]) == {
    "standard", "noExtensions", "glass", "noExtensionsGlass", "glassIcons", "noExtensionsGlassIcons",
}, "manifest keeps all six keys for installed builds")
replaced = {key: entry.get("replacedBy") for key, entry in manifest["variants"].items()}
check(replaced == {
    "standard": "glass",
    "noExtensions": "noExtensionsGlass",
    "glass": None,
    "noExtensionsGlass": None,
    "glassIcons": "glass",
    "noExtensionsGlassIcons": "noExtensionsGlass",
}, "retired manifest entries name their replacement")
check(manifest["variants"]["standard"]["sourceURL"].endswith("/apps.json"),
      "a retired entry keeps its own source URL")
check(manifest["variants"]["standard"]["assetName"] == manifest["variants"]["glass"]["assetName"]
      == "Apollo-Reborn-4.3.0.ipa", "Standard updaters download the Apollo Reborn IPA")

standard = sources["apps.json"]["apps"][0]
check(standard["version"] == "4.3.0" and standard["downloadURL"].endswith("/Apollo-Reborn-4.3.0.ipa"),
      "Standard source advertises 4.3.0 Apollo Reborn")
check(standard["name"] == "Apollo Reborn", "Standard source's app is named Apollo Reborn")
news = {item["identifier"]: item["title"] for item in sources["apps.json"]["news"]}
check(news["v1.15.11_4.3.0"].endswith("(Apollo Reborn)") and news["v1.15.11_4.2.0"].endswith("(Standard)"),
      "Standard source news names the build each release shipped")
icons_news = [item["identifier"] for item in sources["apps_glass_icons.json"]["news"]]
check("v1.15.11_4.0.0" not in icons_news, "GLASS Icons source gets no news for releases before it existed")

# Without the cutoff, a plain 4.3.0 name would read as an unpatched Standard IPA.
no_cutoff = copy.deepcopy(CONFIG)
del no_cutoff["distribution"]["twoBuildsAfter"]
check(asset_name(releases, "apps.json", TWO, no_cutoff) == "Apollo-Reborn-4.3.0.ipa"
      and asset_name(releases, "apps_glass.json", TWO, no_cutoff) is None,
      "the cutoff is what makes plain 4.3.0 names the Apollo Reborn builds")

beta = release("4.3.1-beta1", "2027-02-01T00:00:00Z", ["", "-NOEXTENSIONS"])
check(asset_name(releases + [beta], "apps_glass.json", beta) == "Apollo-Reborn-4.3.1-beta1.ipa",
      "a suffixed version after the cutoff still names the Apollo Reborn build")

bad_cutoff = copy.deepcopy(CONFIG)
bad_cutoff["distribution"]["twoBuildsAfter"] = "next"
try:
    gen.validate_config(bad_cutoff)
except ValueError:
    check(True, "config rejects a cutoff that is not a version")
else:
    check(False, "config rejects a cutoff that is not a version")

# A replacement that is itself retired is a config error.
bad = copy.deepcopy(CONFIG)
next(item for item in bad["variants"] if item["output"] == "apps_glass.json")["replacedBy"] = "GLASS-ICONS"
try:
    gen.validate_config(bad)
except ValueError:
    check(True, "config rejects a replacement that is itself retired")
else:
    check(False, "config rejects a replacement that is itself retired")

print("All update_source_json tests passed.")
