# Synthetic-only physical iPhone pilot QA

This checklist applies to the internal 1.5 UI pilot, not production approval. No real HealthKit reads, exports, uploads, private pairing or automatic transfer are permitted during this pilot. Do not assume upgrading resets existing permissions or sync settings. Before opening the pilot, disable HealthBridge's Health access in iOS Settings and disconnect network access (including Wi-Fi) for offline UI checks. If prior automatic sync cannot be confidently disabled, stop before restoring connectivity. Do not enter actual tokens, invitation codes or health values.

## Acceptance matrix

| Case | Expected result |
| --- | --- |
| Cold launch offline | No crash; connection state does not imply a verified live connection |
| Three main tabs | Home, Connections and Settings reachable; back navigation works |
| Theme | Dark, Light and System selections render legibly and persist across relaunch |
| Accessibility | VoiceOver identifies actionable controls; largest Dynamic Type does not hide essential actions |
| Localization | Turkish and English readable; Arabic RTL layout and Japanese/Chinese text fit without clipping; other supported languages checked individually |
| Permission unavailable | UI does not claim access or successful sync; do not grant Health access |
| Offline connection | No false success; recoverable error or unavailable state |
| Background and relaunch | No unexpected permission prompt or transfer; no stale success presented as current |
| Export UI | Date and metric selection navigable without reading or exporting real records; skip execution unless a verified synthetic fixture mode is available |

## Evidence record

Record app version/build, iOS version, device model, locale, theme, case, expected versus observed result, and PASS/FAIL/NOT RUN. Screenshots are optional and must contain no health values, identifiers, credentials or notifications. Never attach actual exports or diagnostic payloads. Record unavailable cases as NOT RUN rather than inferring a pass from simulator CI.

A passing offline UI pilot does not establish real OAuth, network sync, HealthKit permissions, device proof, privacy compliance or qualified translation review. Online synthetic testing requires a separately verified fixture-only path and confirmed absence of real transfer. All gates in [PRIVATE-HEALTH-READ.md](PRIVATE-HEALTH-READ.md) remain unchanged. The limited 1.5 internal UI pilot exception does not apply to PR #44 or future sensitive releases.
