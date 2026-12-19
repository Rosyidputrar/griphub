#!/usr/bin/env python3
"""Keeps CHANGELOG.md and RELEASE_NOTES.md in step with the releases (run by .github/workflows/release.yml).

  stamp  --version 1.0.130 --date 2026-11-03
      CHANGELOG.md: the "## Belum dirilis" section becomes "## v1.0.130 (3 November 2026)", and a new, empty
      "## Belum dirilis" goes above it for what comes next. A section with no entries is left as it is (a release of
      tests or build changes has nothing to tell users). Run before the build, so the APK carries the version's notes.
      CHANGELOG.en.md, the English copy the app shows in English, is versioned the same way ("## Unreleased") whenever
      CHANGELOG.md is, so both always list the same versions.
  reset
      RELEASE_NOTES.md: back to its header (the comment) and empty headings, once the release has used it.
  has-notes
      Exit 0 when RELEASE_NOTES.md has at least one entry, 1 when not (the release then gets a one-line body).

Paths default to the repository's own; --changelog / --notes point elsewhere (the tests). Nothing here reads or writes
anything else, and no repository, account or link is ever put into either file.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MONTHS = [
    "Januari", "Februari", "Maret", "April", "Mei", "Juni",
    "Juli", "Agustus", "September", "Oktober", "November", "Desember",
]
MONTHS_EN = [
    "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December",
]
UNRELEASED = "## Belum dirilis"
# Said under the empty section, so a reader of the file sees why it is empty.
EMPTY = "_Belum ada perubahan._"
# The English copy's words for the same two.
UNRELEASED_EN = "## Unreleased"
EMPTY_EN = "_Nothing yet._"


def long_date(iso: str, months: list = MONTHS) -> str:
    m = re.fullmatch(r"(\d{4})-(\d{2})-(\d{2})", iso)
    if not m:
        raise SystemExit(f"--date must be YYYY-MM-DD, not {iso!r}")
    year, month, day = int(m[1]), int(m[2]), int(m[3])
    if not 1 <= month <= 12 or not 1 <= day <= 31:
        raise SystemExit(f"--date is not a date: {iso!r}")
    return f"{day} {months[month - 1]} {year}"


def has_entries(section: str) -> bool:
    return any(line.startswith("- ") for line in section.splitlines())


def _versioned(changelog: Path, version: str, date: str, unreleased: str, empty: str, months: list, force: bool) -> str | None:
    """The changelog's text with its unreleased section versioned, or None when it has no entries (and not [force])."""
    text = changelog.read_text(encoding="utf-8")
    lines = text.split("\n")
    starts = [i for i, l in enumerate(lines) if l.rstrip() == unreleased]
    if len(starts) != 1:
        raise SystemExit(f'{changelog.name} must have exactly one "{unreleased}" section, found {len(starts)}')
    start = starts[0]
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("## ") or lines[i] == "---"), len(lines))
    if not force and not has_entries("\n".join(lines[start:end])):
        return None
    if any(l.startswith(f"## v{version} ") or l.rstrip() == f"## v{version}" for l in lines):
        raise SystemExit(f"{changelog.name} already has v{version}")
    lines[start] = f"## v{version} ({long_date(date, months)})"
    # The empty-section marker is not an entry: it does not travel into the released version.
    lines[start + 1:end] = [l for l in lines[start + 1:end] if l.strip() != empty]
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("## ") or lines[i] == "---"), len(lines))
    # The rule that closed the old section now closes the new empty one, above it: the released versions have none
    # between them, and a second rule would sit between two of them.
    if end < len(lines) and lines[end] == "---":
        del lines[end]
        if end < len(lines) and lines[end] == "":
            del lines[end]
    lines[start:start] = [unreleased, "", empty, "", "---", ""]
    return "\n".join(lines)


def stamp(changelog: Path, version: str, date: str, english: Path | None = None) -> bool:
    """True when the section was versioned. [english], when it exists, gets the same version whenever [changelog] does
    (even with no entries of its own: the lists must match, and a missing translation is caught by the tests)."""
    if not re.fullmatch(r"\d+(\.\d+)+", version):
        raise SystemExit(f"--version must be dotted numbers, not {version!r}")
    text = _versioned(changelog, version, date, UNRELEASED, EMPTY, MONTHS, force=False)
    if text is None:
        return False
    # Both are checked before either is written: a slip in one must not leave the two copies out of step.
    text_en = None
    if english is not None and english.exists():
        text_en = _versioned(english, version, date, UNRELEASED_EN, EMPTY_EN, MONTHS_EN, force=True)
    changelog.write_text(text, encoding="utf-8")
    if text_en is not None:
        english.write_text(text_en, encoding="utf-8")
    return True


def reset(notes: Path) -> None:
    first = notes.read_text(encoding="utf-8").split("\n", 1)[0]
    if not first.startswith("<!--"):
        raise SystemExit("RELEASE_NOTES.md should start with its comment line; not touching it")
    notes.write_text(f"{first}\n\n## Bahasa Indonesia\n\n\n## English\n\n", encoding="utf-8")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["stamp", "reset", "has-notes"])
    ap.add_argument("--version")
    ap.add_argument("--date")
    ap.add_argument("--changelog", type=Path, default=ROOT / "CHANGELOG.md")
    ap.add_argument("--changelog-en", type=Path, default=None, help="the English copy (default: CHANGELOG.en.md next to --changelog)")
    ap.add_argument("--notes", type=Path, default=ROOT / "RELEASE_NOTES.md")
    a = ap.parse_args()
    if a.command == "stamp":
        if not a.version or not a.date:
            ap.error("stamp needs --version and --date")
        english = a.changelog_en or a.changelog.with_name("CHANGELOG.en.md")
        print("versioned" if stamp(a.changelog, a.version, a.date, english) else "nothing to version")
    elif a.command == "reset":
        reset(a.notes)
    else:
        return 0 if has_entries(a.notes.read_text(encoding="utf-8")) else 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
