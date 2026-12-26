"""Package a signed macOS app with UTF-8 names and no host-specific ZIP metadata."""

import argparse
import stat
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo


def entries(app):
    if app.name != "QuickRing.app" or app.is_symlink() or not app.is_dir():
        raise ValueError("Expected a QuickRing.app directory")
    for path in [app, *sorted(app.rglob("*"))]:
        mode = path.lstat().st_mode
        folder = stat.S_ISDIR(mode)
        if not (folder or stat.S_ISREG(mode)):
            raise ValueError("Unexpected non-regular file in application")
        name = path.relative_to(app.parent).as_posix() + ("/" if folder else "")
        # Use the ZIP epoch. No original access times, UID, GID, xattrs or resource forks.
        item = ZipInfo(name)
        item.create_system = 3
        item.external_attr = (mode & 0o170777) << 16
        if folder:
            item.external_attr |= 0x10
        item.compress_type = ZIP_STORED if folder else ZIP_DEFLATED
        yield item, b"" if folder else path.read_bytes()


def pack(app, archive):
    with ZipFile(archive, "x") as output:
        for item, data in entries(app):
            output.writestr(item, data)


def verify(app, archive):
    with ZipFile(archive) as source:
        expected = list(entries(app))
        if source.comment or source.namelist() != [item.filename for item, _ in expected]:
            raise ValueError("Unexpected archive entries or archive comment")
        for item, data in expected:
            actual = source.getinfo(item.filename)
            if (actual.extra or actual.comment or actual.date_time != item.date_time
                    or actual.external_attr != item.external_attr or source.read(actual) != data):
                raise ValueError("Unexpected data or metadata in " + item.filename)
        print("Verified ZIP names, permissions, metadata and bytes for", len(expected), "entries.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if not args.verify:
        pack(args.app, args.archive)
    verify(args.app, args.archive)
