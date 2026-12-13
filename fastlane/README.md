# Fastlane metadata

The Google Play listing lives under `metadata/android/<locale>/` in the layout `supply` expects:

- `title.txt`, `short_description.txt`, `full_description.txt` — store listing text.
- `changelogs/<versionCode>.txt` — the "What's new" text for one upload. `supply` picks the file whose name matches
  the APK/AAB `versionCode`; `3.txt` is the historical first Play upload and is kept as history. Add a new file for
  each upload (the current build number is the `+N` in `pubspec.yaml`).
- `images/` — icon, feature graphic and phone screenshots, in the sizes Play requires.

There is no `Fastfile`: releases are built and published as GitHub APKs by `.github/workflows/release.yml`.
Fastlane here is only the metadata source for a future Play upload.

The HTML artboards in `../store/` reference fonts and the logo with relative `../assets/...` paths, so they render
from a checkout instead of only on the machine they were designed on.
