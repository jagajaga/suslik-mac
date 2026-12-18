#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Whether this Mac can write a file with complete data protection now (exit 0 when it can, 1 with why when not).

The app keeps some of what it caches with complete protection (Data.write .completeFileProtection, class A), and the
tests read those files back. Class A's keys exist only while the Mac is unlocked: on 2026-12-18 the builder's screen
session was locked (a direct lock, not idle), every class A write failed with EPERM for every user, root included,
and four cache tests failed on every branch with no word about why. Nothing on the runner can unlock it: someone at
the Mac has to. ci-test.sh runs this first and says so; the watchdog logs when it changes.
  protected-files.py [DIR]     (DIR: where to try, default TMPDIR); anything but macOS: exit 0
"""
import fcntl
import os
import sys
import tempfile

F_SETPROTECTIONCLASS = 64   # <sys/fcntl.h>, macOS only
CLASS_A = 1                 # NSFileProtectionComplete


def main():
    if sys.platform != "darwin":
        return 0
    fd, path = tempfile.mkstemp(prefix="protected-files-", dir=sys.argv[1] if len(sys.argv) > 1 else None)
    try:
        fcntl.fcntl(fd, F_SETPROTECTIONCLASS, CLASS_A)
    except OSError as e:
        print(f"this Mac cannot write a completely protected file now ({e.strerror}): its screen session is "
              "locked, so the cache tests fail. Someone at the Mac has to unlock it.")
        return 1
    finally:
        os.close(fd)
        os.unlink(path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
