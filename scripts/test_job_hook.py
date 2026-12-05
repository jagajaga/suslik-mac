# SPDX-License-Identifier: GPL-2.0-or-later
"""The runner job hook must never widen its kill to the whole machine.

When the runner's workspace is missing, resolving it used to leave "/", and every process's
current directory starts with "/": the hook then stopped every job on the Mac builder.
"""

import os
import pathlib
import stat
import subprocess
import tempfile
import time
import unittest

HOOK = pathlib.Path(__file__).with_name("runner") / "job-hook.sh"


class JobHookTests(unittest.TestCase):
    def test_a_missing_workspace_kills_nothing_outside_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bystander = subprocess.Popen(["sleep", "30"], cwd=tmp)
            try:
                bin_dir = tmp / "bin"
                bin_dir.mkdir()
                # lsof reports the bystander with a current directory outside any runner workspace.
                lsof = bin_dir / "lsof"
                lsof.write_text(f"#!/bin/sh\nprintf 'p{bystander.pid}\\nn/some/other/dir\\n'\n")
                pgrep = bin_dir / "pgrep"
                pgrep.write_text("#!/bin/sh\nexit 1\n")
                for f in (lsof, pgrep):
                    f.chmod(f.stat().st_mode | stat.S_IEXEC)
                env = dict(os.environ, RUNNER_NAME="r1", SUSLIK_RUNNERS=str(tmp / "runners"),
                           PATH=f"{bin_dir}:{os.environ['PATH']}")
                subprocess.run(["bash", str(HOOK)], env=env, timeout=30, check=False,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                time.sleep(0.2)
                self.assertIsNone(bystander.poll(), "the hook stopped a process outside the runner")
            finally:
                bystander.kill()
                bystander.wait()


if __name__ == "__main__":
    unittest.main()
