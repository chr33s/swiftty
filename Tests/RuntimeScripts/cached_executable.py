"""Fixture executables that macOS's exec gate scans only once.

The first exec of every new unsigned executable makes syspolicyd run a
Gatekeeper scan (signature check plus an online lookup). Writing fresh fake
tools in every setUp, and deleting them at cleanup, ran thousands of scans;
a file deleted mid-scan crashes syspolicyd, and execs then stall before dyld
until it recovers, for every process on the machine. These files are keyed
by content, published with link(2) (never replaced) and never deleted, so
each distinct fixture is scanned once. Tests place a symbolic link at the
path they need; a script reading sys.argv[0] still sees the link's name.

Shared with Tests/Support/TestExecutable.swift (same directory).
"""

import hashlib
import os
import tempfile
import uuid
from pathlib import Path

def _user_temporary_directory():
    # The per-user temp directory, not $TMPDIR: tests point TMPDIR at their
    # own workspaces, and the cache must be one location for the machine user.
    try:
        return Path(os.confstr(65537))  # _CS_DARWIN_USER_TEMP_DIR (Darwin)
    except (ValueError, OSError):
        return Path(tempfile.gettempdir())


DIRECTORY = _user_temporary_directory() / "swiftty-test-executables"


def file(contents):
    """A cached executable (mode 0700) with exactly `contents` (str or bytes)."""
    data = contents.encode() if isinstance(contents, str) else contents
    DIRECTORY.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = DIRECTORY / ("py-" + hashlib.sha256(data).hexdigest()[:32])
    try:
        if path.read_bytes() == data:
            return path
    except FileNotFoundError:
        pass
    temporary = DIRECTORY / f".{path.name}.{os.getpid()}.{uuid.uuid4()}"
    temporary.write_bytes(data)
    try:
        temporary.chmod(0o700)
        try:
            os.link(temporary, path)
        except FileExistsError:
            pass  # A concurrent writer published the same bytes.
    finally:
        temporary.unlink()
    if path.read_bytes() != data:
        raise FileExistsError(f"{path} holds different bytes")
    return path


def link(contents, location):
    """A symbolic link at `location` to the cached executable for `contents`."""
    location = Path(location)
    target = file(contents)
    if location.is_symlink() or location.exists():
        location.unlink()  # The test's own path; the cached target stays.
    location.symlink_to(target)
    return location
