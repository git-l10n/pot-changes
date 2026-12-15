"""Stage old daily reports in the target repository and print the count."""

import calendar
import re
import subprocess
import sys
from datetime import date
from pathlib import Path


def months_before(today, months):
    """Subtract calendar months from today, clamping to the last valid day."""
    year, month = divmod(today.year * 12 + today.month - 1 - months, 12)
    last_day = calendar.monthrange(year, month + 1)[1]
    return date(year, month + 1, min(today.day, last_day))


def daily_reports():
    """Yield (date, path) for tracked regular daily reports at the repo root."""
    # Checkout timestamps reflect the clone, not the report date.
    files = subprocess.check_output(["git", "ls-files", "-z", "--", ":(glob)*.diff"])
    for name in files.split(b"\0"):
        if not re.fullmatch(rb"[0-9]{4}-[0-9]{2}-[0-9]{2}\.diff", name):
            continue
        path = Path(name.decode("ascii"))
        try:
            day = date.fromisoformat(path.stem)
        except ValueError:
            continue
        if not path.is_symlink() and path.is_file():
            yield day, path


def archive(today):
    """Stage reports by year and return the number moved as of today.

    Wait until one report is over three months old, then move all reports
    at least two months old. The gap batches moves across multiple updates.
    """
    reports = list(daily_reports())
    trigger = months_before(today, 3)
    if not any(day < trigger for day, _ in reports):
        return 0

    cutoff = months_before(today, 2)
    groups = {}
    for day, path in reports:
        if day > cutoff:
            continue
        year = Path(path.name[:4])
        if year.is_symlink() or (year.exists() and not year.is_dir()):
            sys.exit(f"Invalid archive directory: {year}")
        dest = year / path
        if dest.is_symlink() or dest.exists():
            sys.exit(f"Refusing to overwrite archive path: {dest}")
        groups.setdefault(year, []).append(path)

    for year, paths in groups.items():
        year.mkdir(exist_ok=True)
        subprocess.run(["git", "mv", "--", *paths, year], check=True)
    return sum(map(len, groups.values()))


if __name__ == "__main__":
    print(archive(date.fromisoformat(sys.argv[1])))
