"""Exercise the real macOS chunk commands inside a temporary guest-shaped directory."""
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import unittest
from unittest.mock import patch

import transfer


@unittest.skipUnless(sys.platform == "darwin", "Uses the same stat and dd as the macOS guest")
class TransferTests(unittest.TestCase):
    def interrupted(self, permanent=False, corrupt=False):
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home)
            (folder / ".recall-lab-ready").touch()
            (folder / "lab").mkdir()
            destination = folder / "lab" / "app"
            destination.write_bytes(b"prior")
            source = folder / "input"
            source.write_bytes(b"01234567abcdefghlast")
            run = sp.run
            calls = 0

            def execute(cmd, **kwargs):
                nonlocal calls
                self.assertEqual(cmd[:2], ["tart", "exec"])
                local = [arg.replace("/Users/admin", home) for arg in cmd[cmd.index("/bin/bash"):]]
                if kwargs["input"] == b"abcdefgh":
                    calls += 1
                    self.assertEqual(destination.read_bytes(), b"prior")
                    if permanent or calls == 1:  # Disconnect mid-write.
                        kwargs["input"] = b"abc"
                    elif calls == 2:  # Full write, acknowledgement lost.
                        run(local, **kwargs)
                        raise sp.TimeoutExpired(cmd, 90)
                    elif corrupt:
                        kwargs["input"] = b"abcdefgh"[::-1]
                result = run(local, **kwargs)
                result.stdout = result.stdout.replace(home.encode(), b"/Users/admin")
                return result

            with patch.object(transfer, "CHUNK", 8), patch.object(transfer.time, "sleep"), patch.object(sp, "run", execute):
                if permanent or corrupt:
                    with self.assertRaises(sp.CalledProcessError):
                        transfer.copy("recall-lab-test", source, "/Users/admin/lab/app")
                    self.assertEqual(destination.read_bytes(), b"prior")
                else:
                    transfer.copy("recall-lab-test", source, "/Users/admin/lab/app")
                    self.assertEqual(destination.read_bytes(), source.read_bytes())
                    transfer.copy("recall-lab-test", source, "/Users/admin/lab/app")
            self.assertEqual(calls, 3)
            self.assertEqual(list(destination.parent.iterdir()), [destination])

    def test_partial_and_lost_ack(self):
        self.interrupted()

    def test_repeated_loss_preserves_working_copy(self):
        self.interrupted(permanent=True)

    def test_bad_hash_preserves_working_copy(self):
        self.interrupted(corrupt=True)


if __name__ == "__main__":
    unittest.main()
