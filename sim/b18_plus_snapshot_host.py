#!/usr/bin/env python3
"""Pull each simulated DDR slot through the production host reader and reload."""
import base64
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/hardware-loop"))
from sna_pull import pull_snapshot


class DdrSlot:
    def __init__(self, slot):
        self.reads = iter((slot[:16], slot, slot[:16]))

    def run_cmd(self, command, timeout):
        return SimpleNamespace(exit_code=0, stdout=base64.b64encode(next(self.reads)), stderr="")


def main():
    bench = sys.argv[1]
    subprocess.run([bench, "phase"], check=True)
    with TemporaryDirectory() as tmp:
        slot = Path(tmp) / "ddr.bin"
        snapshot = Path(tmp) / "guest.sna"
        for model, *card in (("1",), ("2",), ("3",), ("3", "512k")):
            subprocess.run([bench, "save", model, slot, *card], check=True)
            _, payload = pull_snapshot(DdrSlot(slot.read_bytes()), max_retries=1)
            snapshot.write_bytes(payload)
            subprocess.run([bench, "reload", model, snapshot, *card], check=True)


if __name__ == "__main__":
    main()
