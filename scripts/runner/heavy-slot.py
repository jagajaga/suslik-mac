#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Holds one of the Mac builder's heavy-job slots for a job (job-hook.sh starts it when a job on a pr or main runner
starts). Waits for a free slot (an flock on SLOTS/slot.N: the kernel frees it the moment this process ends, however it
ends), writes the slot's number to READY, then holds it until the job's process (JOB, the runner's Runner.Worker) is
gone or the job's completed hook ends this process.
  heavy-slot.py SLOTS COUNT JOB READY"""
import fcntl
import os
import sys
import time


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def main():
    slots, count, job, ready = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
    os.makedirs(slots, exist_ok=True)
    while alive(job):
        for n in range(1, count + 1):
            f = open(os.path.join(slots, f"slot.{n}"), "a")
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                f.close()
                continue
            with open(ready + ".tmp", "w") as r:
                r.write(f"{n}\n")
            os.replace(ready + ".tmp", ready)
            while alive(job):
                time.sleep(2)
            return
        if not os.path.exists(ready + ".waiting"):     # every slot taken: said once (job-hook.sh, the tests)
            open(ready + ".waiting", "w").close()
        time.sleep(2)


if __name__ == "__main__":
    main()
