# Localization — incremental, not release-ready

The first migration covers the Home, Connections and Settings navigation, bridge status, export entry points and appearance controls. English is the development region and source language; the system chooses among en, tr, de, fr, es, it, pt-BR, ar, ja and zh-Hans. Automatic transfer status messages and core actions now use the same ten locales. Status persistence stores typed display-only codes, never localized strings; historical string values are shown as unavailable rather than treated as fresh success. A saved, unchecked local configuration is not displayed as a verified grant. The local summary screen and ten supported summary metric titles now have complete phrase translations, a localized selected-measurement plural, locale-aware date/number/unit display and a menu period picker. Share-consent and aggregation explanation translations remain review drafts. Summary JSON values and unit identifiers are unchanged. Manual export now has localized date and selection controls, plural preview counts and partial-read messaging, 13 metric-group labels and 31 common metric labels. Raw enum values, record unit labels and export format names remain unchanged. Sensitive export/permission copy is a review draft. Legacy Turkish-only strings remain in advanced metric labels, additional sync consent and settings copy, private rehearsal and service errors; those paths must be migrated before claiming complete international localization.

The InfoPlist catalog includes the two existing HealthKit purpose descriptions in ten languages. Turkish text is preserved. The other translations are drafts; the `needs_review` markers are deliberate. English source and all sensitive translations require meaning/recipient/scope review by qualified reviewers before shipping. Do not infer consent, supported countries, legal compliance or any real-data availability from a translated view.

The static CI check validates the listed keys, locale coverage, English source fallback and the presence of the resource references. It does not validate translation meaning, actual compiled bundle resolution, VoiceOver, dynamic-type layout, RTL, or app/device behavior.

## Remaining verification

- Migrate remaining view/model/error/permission/accessibility strings, including runtime-composed strings, with locale-aware dates, counts, units and string-catalog plural variants.
- Exercise all supported languages and unsupported-locale English fallback on a built app; check large accessibility text, Arabic RTL, long labels, light/dark/system appearance and VoiceOver.
- Review HealthKit and privacy/consent wording in each language, preserve all private-health gates and distinguish test preview from actual service availability.
- Preserve protocol identifiers, JSON/CSV values, date formats and unit fields used in transport; localize display only.

Do not publish the localized UI until required CI, privacy translation review and physical visual/functional checks pass. See `PRIVATE-HEALTH-READ.md` for separate real-data release blockers.
