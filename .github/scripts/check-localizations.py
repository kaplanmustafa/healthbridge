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
  "Enable and try first transfer",
  "Summarize health data",
  "Calculate selected measurements on this device only, for today or the last 7 or 30 days. Summaries are not sent automatically to another service.",
  "Period",
  "Calculating…",
  "Calculate summary",
  "Could not read",
  "Records or read permission may be unavailable",
  "Totals such as steps and energy come from HealthKit statistics. Sleep is the union of overlapping intervals marked as asleep. Results may differ from Apple Health because of source priority and period boundaries. Missing measurements are not treated as zero.",
  "Clear summary",
  "Share summary only",
  "The calculated summary of selected measurements, date range and read status will be shared. Raw records and device information are not included. You choose the recipient in the iOS share sheet. This may include sensitive personal data.",
  "I want to share the selected summary.",
  "Open share sheet",
  "Each share attempt requires selecting and approving again.",
  "The summary could not be prepared for sharing. Select and approve again.",
  "Today",
  "Last 7 days",
  "Last 30 days",
  "Total steps",
  "Total walking and running distance",
  "Total active energy",
  "Total exercise time",
  "Average heart rate",
  "Average resting heart rate",
  "Average heart rate variability (HRV)",
  "Recorded sleep duration",
  "Latest weight",
  "Latest body fat percentage",
  "beats/min",
  "%lld measurements",
  "On-device processing",
  "Select, preview and export Apple Health records to a compatible service of your choice.",
  "Permission request made",
  "Permission not requested yet",
  "Date range",
  "Quick range",
  "Last 90 days",
  "Start date",
  "End date",
  "Start and end dates are inclusive.",
  "Data types",
  "Clear",
  "Select all",
  "Read permission is requested only for selected types supported by your iOS version. Huawei and Xiaomi records are included. Select sensitive types, such as GPS routes and symptoms, only if you want to share them.",
  "Preparing records…",
  "Prepare data",
  "Reading Apple Health records…",
  "Export preview",
  "Hide types without records",
  "Show types without records",
  "These are raw records; overlapping measurements from different sources are retained. Zero records may mean that there are no measurements or read permission was not granted.",
  "File format",
  "JSON is recommended for ECG, routes and other series data. Some spreadsheet apps may truncate long cells.",
  "Share file",
  "Transfer via API",
  "Share only with health services you trust and whose processing of your data you accept. The generated file contains sensitive personal information.",
  "Clear group",
  "Select entire group",
  "APIs and structured data",
  "Excel, Numbers and spreadsheets",
  "Activity",
  "Heart and breathing",
  "Sleep",
  "Body",
  "Nutrition",
  "Mobility",
  "Hearing",
  "Tests and measurements",
  "Environment and diving",
  "Mood and mindfulness",
  "Personal care",
  "Reproductive health",
  "Symptoms",
  "Steps",
  "Walking and running distance",
  "Cycling distance",
  "Active energy",
  "Resting energy",
  "Exercise time",
  "Flights climbed",
  "Workouts",
  "Heart rate",
  "Resting heart rate",
  "Walking heart rate average",
  "Heart rate variability (HRV)",
  "Blood oxygen (SpO₂)",
  "Respiratory rate",
  "Systolic blood pressure",
  "Diastolic blood pressure",
  "Cardio fitness (VO₂ max)",
  "Blood glucose",
  "Sleep and stages",
  "Weight",
  "Body fat percentage",
  "Body mass index",
  "Lean body mass",
  "Height",
  "Waist circumference",
  "Body temperature",
  "Dietary energy",
  "Protein",
  "Carbohydrates",
  "Fat",
  "Water",
  "%lld data types selected",
  "%lld records",
  "%lld data types could not be read and were not included.",
  "Connection details",
  "HTTPS endpoint",
  "Bearer token (optional)",
  "Access token",
  "Real records cannot be sent to this test address.",
  "Save connection",
  "Remove connection",
  "The token is stored in this iPhone’s Keychain. Saving does not send data.",
  "Send",
  "Destination",
  "I confirm that this destination is a health or fitness service and consent to its processing of my selected health data.",
  "Sending…",
  "Confirm and send",
  "Manual transfer occurs only when you press this button. A successful HTTP response alone does not guarantee that the destination processed the data correctly.",
  "Remove connection settings?",
  "Delete connection",
  "Cancel",
  "Records from the last 48 hours are resent only to the HTTPS health service you approved. The recipient must deduplicate repeated records by UUID. Export older records manually; deleted records are not reflected automatically.",
  "Approved data types",
  "Last attempt",
  "Last successful HTTP transfer",
  "Stopping cancels future transfers; an HTTP request already started may have reached the recipient.",
  "Automatic transfer requires a Bearer token. The data types selected on the manual export screen are fixed to this permission.",
  "Data types to send",
  "I confirm that this destination is a health or fitness service and consent to sending the listed data regularly.",
  "Retries occur roughly every 6 hours, or about 1 hour after an error. iOS determines background scheduling; transfers may be delayed when the device is locked or the app is force-quit. Changing the destination or token disables automatic permission.",
  "Connection settings saved. This save did not send any health records.",
  "Automatic transfer was disabled, but the saved token could not be deleted. Try removing it again.",
  "Apple Health is unavailable on this device.",
  "The start date cannot be after the end date.",
  "Select at least one data type.",
  "No transferable records were found. Check the date range and Health permissions.",
  "The 100,000-record limit was exceeded. Reduce the date range or data types and try again; no records were silently omitted.",
  "The 200,000 series-point limit was exceeded (ECG, GPS or heartbeats). Choose a shorter date range; no series was silently truncated.",
  "The measurement unit could not be converted.",
  "This measurement cannot be read on this device.",
  "Enter a valid HTTPS API address. It must not contain a username, password, query or fragment (#).",
  "This cloud address is for synthetic test data only. Real health data cannot be sent; use Cloud Preview.",
  "The access token contains invalid characters.",
  "Confirm the destination service and sharing permission before sending.",
  "No valid HTTP response was received from the server.",
  "Transfer could not be completed. Server response",
  "The access token could not be processed securely.",
  "Privacy first.",
  "HealthBridge does not modify Apple Health records or use them for advertising or analytics. Local export requires no HealthBridge account or server.",
  "ChatGPT connection",
  "Not available yet",
  "Connection requires completed secure device pairing and private server verification.",
  "Planned read-only access: step, weight and sleep summaries. Permission will last at most 30 days and can be revoked.",
  "Do not share invitation codes or access tokens in chat.",
  "Pairing example",
  "Data and permissions",
  "Change read permissions in Apple Health under your profile and Apps. HealthKit does not tell the app which read permissions were denied.",
  "Clear prepared data and summaries from memory",
  "Clear temporary export files",
  "Privacy policy",
  "Selected measurements are processed in memory. Export creates a temporary file protected by the device lock. Data is transferred to the selected recipient when you share the file, confirm an API transfer or separately enable automatic transfer. The destination service has its own retention and deletion policies.",
  "API transfers use HTTPS and standard system trust validation; redirects are rejected. The connection URL is stored in device settings and the token in Keychain. The automatic transfer destination, token and data types are stored in the device Keychain. Revoke permission in Connections. Health records are not written to iCloud or an app-owned database.",
  "HealthBridge cloud preview",
  "Free test API and Neon database. Records in your Health app are neither read nor sent.",
  "API and database are reachable. Synthetic preview only.",
  "Connection could not be verified. The free server may be asleep; try again later.",
  "Test cloud connection",
  "Authorized sample data transfer",
  "Only the three built-in synthetic records (steps, body fat and sleep) are sent. Do not use an admin token here; use an expiring upload token. The token is not saved.",
  "Synthetic test upload token",
  "I consent to sending these three synthetic records to the test server.",
  "Synthetic records accepted",
  "Test failed. Check the token's upload permission and expiry.",
  "Test failed. Check the connection and test token.",
  "Send synthetic records",
  "Waiting for server response…"
]
PLURAL_KEYS = ["%lld measurements","%lld data types selected","%lld records","%lld data types could not be read and were not included."]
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
            if key in PLURAL_KEYS:
                forms = value["variations"]["plural"]
                expected = (
                    {"zero", "one", "two", "few", "many", "other"} if lang == "ar"
                    else {"other"} if lang in {"tr", "ja", "zh-Hans"}
                    else {"one", "other"}
                )
                assert set(forms) == expected, (name, key, lang, set(forms))
                units = [form["stringUnit"] for form in forms.values()]
                assert all(unit["value"].count("%lld") == 1 for unit in units), (name, key, lang)
            else:
                units = [value["stringUnit"]]
            for unit in units:
                assert unit["state"] in {"translated", "needs_review"}, (name, key, lang)
                assert unit["value"].strip(), (name, key, lang)
    return data["strings"]

ui = validate("Localizable.xcstrings", UI_KEYS)
for key in UI_KEYS:
    entry = ui[key]["localizations"]["en"]
    english = entry["variations"]["plural"]["other"]["stringUnit"] if key in PLURAL_KEYS else entry["stringUnit"]
    assert english["value"] == key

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
print("Coverage, plural placeholders and English fallback validation only; privacy translation review and RTL/layout checks remain mandatory.")
