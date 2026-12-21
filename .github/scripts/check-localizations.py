#!/usr/bin/env python3
"""Validate the first localized surface without touching health or machine formats."""
import json
import plistlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LANGUAGES = {"en", "tr", "de", "fr", "es", "it", "pt-BR", "ar", "ja", "zh-Hans"}
UI_KEYS = [
  "Home",
  "Connections",
  "Settings",
  "Your health data, under your control.",
  "ChatGPT access is not available yet",
  "You’ll be able to manage sharing permissions when the secure connection is ready.",
  "Manage connections",
  "Health data",
  "Manual export",
  "Select and export data",
  "Health summary",
  "View health summary",
  "AI connections",
  "The secure ChatGPT connection is not ready yet. Existing manual transfer options are available in advanced settings.",
  "Advanced connection options",
  "No data is ready to transfer. Open Select and export data from Home first.",
  "Return to Home",
  "Appearance",
  "Theme",
  "Dark",
  "Light",
  "System",
  "OK",
  "Background refresh could not be scheduled. It will be retried when the app opens.",
  "Device locked. Retrying at the next opportunity.",
  "Set up automatic transfer permission again.",
  "Automatic transfer settings could not be read. Remove the connection and set it up again.",
  "Some data types could not be read. No partial package was sent. Check permissions.",
  "No records to transfer. Readings or read permission may be unavailable.",
  "Device locked during transfer. Transfer deferred.",
  "The server accepted the transfer. Processing the records depends on the recipient.",
  "Transfer interrupted. It will be retried next time.",
  "The server returned an HTTP error. Last successful transfer is unchanged.",
  "Transfer could not be completed. Check permissions, connection and data volume.",
  "Previous status is unavailable.",
  "Automatic API transfer",
  "Local automatic transfer enabled",
  "Saved setting; local configuration not yet validated.",
  "Off",
  "Transferring…",
  "Sync now",
  "Stop automatic transfer",
  "Enter a valid HTTPS address first.",
  "Enable and try first transfer"
]
PERMISSION_KEYS = {"NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"}

def validate(name, required):
    def unique_pairs(pairs):
        output = {}
        for key, value in pairs:
            if key in output:
                raise ValueError(f"{name}: duplicate key {key}")
            output[key] = value
        return output
    data = json.loads((ROOT / "HealthBridge" / name).read_text(encoding="utf-8"), object_pairs_hook=unique_pairs)
    assert data["sourceLanguage"] == "en"
    assert data["version"] == "1.0"
    for key in required:
        entries = data["strings"][key]["localizations"]
        assert set(entries) == LANGUAGES, (name, key, set(entries))
        for lang, value in entries.items():
            unit = value["stringUnit"]
            assert unit["state"] in {"translated", "needs_review"}, (name, key, lang)
            assert unit["value"].strip(), (name, key, lang)
    return data["strings"]

ui = validate("Localizable.xcstrings", UI_KEYS)
for key in UI_KEYS:
    assert ui[key]["localizations"]["en"]["stringUnit"]["value"] == key

permissions = validate("InfoPlist.xcstrings", PERMISSION_KEYS)
with (ROOT / "HealthBridge" / "Info.plist").open("rb") as f:
    plist = plistlib.load(f)
for key in PERMISSION_KEYS:
    assert permissions[key]["localizations"]["en"]["stringUnit"]["value"] == plist[key]
project = (ROOT / "HealthBridge.xcodeproj" / "project.pbxproj").read_text()
assert "developmentRegion = en;" in project
for name in ("Localizable.xcstrings", "InfoPlist.xcstrings"):
    assert f"path = {name};" in project

print(f"Validated {len(UI_KEYS)} localized UI keys and {len(PERMISSION_KEYS)} permission keys across {len(LANGUAGES)} locales.")
print("Coverage and English fallback validation only; privacy translation review and RTL/layout checks remain mandatory.")
