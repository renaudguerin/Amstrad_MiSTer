#!/usr/bin/env python3
"""Fail when the published tree gains working documents or broken local links."""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PUBLIC_DOCS = {
    "docs/README.md", "docs/building.md", "docs/ga40010.md", "docs/roadmap.md",
    "docs/known-issues.md", "docs/images/banner.jpg", "docs/GX4000.mgl",
    "docs/evidence/README.md", "docs/evidence/classic.md", "docs/evidence/plus.md",
}
TOP = {
    ".gitignore", ".worktreeinclude", "AGENTS.md", "README.md", "CREDITS.md",
    "Amstrad.qpf", "Amstrad.qsf", "Amstrad.sdc", "Amstrad.srf", "Amstrad.sv",
    "Amstrad_Q13.qpf", "Amstrad_Q13.qsf", "Amstrad_Q13.srf",
    "files.qip", "clean.bat",
}
PUBLIC_GITHUB = {
    ".github/FUNDING.yml",
    ".github/ISSUE_TEMPLATE/bug_report.md",
    ".github/ISSUE_TEMPLATE/feature_request.md",
    ".github/actions/setup-verilator/action.yml",
    ".github/workflows/build.yml",
    ".github/workflows/local-build.yml",
    ".github/workflows/public-tree.yml",
}
PUBLIC_SCRIPTS = {
    "scripts/install_ghdl_macos.sh",
    "scripts/diagnostics/README.md",
    "scripts/diagnostics/b20_dma_probe.py",
    "scripts/diagnostics/b20_dma/boot.asm",
    "scripts/diagnostics/b20_dma/collide.asm",
    "scripts/diagnostics/b20_dma/dcsr.asm",
    "scripts/diagnostics/b20_dma/font.inc",
    "scripts/diagnostics/b20_dma/gxread.asm",
    "scripts/diagnostics/b20_dma/pause.asm",
    "scripts/diagnostics/b20_dma/ppr.asm",
    "scripts/diagnostics/b20_dma/repeat.asm",
    "scripts/diagnostics/classic_b25.asm",
    "scripts/diagnostics/classic_b25.py",
    "scripts/diagnostics/classic_b25_sim.py",
    "scripts/diagnostics/classic_r4_rematch.asm",
    "scripts/diagnostics/classic_r4_rematch.sha256",
    "scripts/diagnostics/classic_rfd_aperture.asm",
    "scripts/diagnostics/classic_rfd_aperture.sha256",
    "scripts/diagnostics/crtc_probe2.asm",
    "scripts/diagnostics/crtc_probe2.py",
    "scripts/diagnostics/crtc_probe2.sha256",
    "scripts/diagnostics/crtc_probe3.asm",
    "scripts/diagnostics/crtc_probe3.py",
    "scripts/diagnostics/crtc_probe3.sha256",
    "scripts/diagnostics/crtc_probe4.asm",
    "scripts/diagnostics/crtc_probe4.sha256",
    "scripts/diagnostics/crtc_probe5.asm",
    "scripts/diagnostics/crtc_probe5.sha256",
    "scripts/diagnostics/crtc_probe6.asm",
    "scripts/diagnostics/crtc_probe6.py",
    "scripts/diagnostics/crtc_probe6.sha256",
    "scripts/diagnostics/crtc_probe7.asm",
    "scripts/diagnostics/crtc_probe7.py",
    "scripts/diagnostics/crtc_probe7.sha256",
    "scripts/diagnostics/crtc_probe_batch.asm",
    "scripts/diagnostics/crtc_probe_batch.py",
    "scripts/diagnostics/crtc_probe_batch.sha256",
    "scripts/diagnostics/crtc_probe_predictions.inc",
    "scripts/diagnostics/crtc_row_probe.inc",
    "scripts/diagnostics/crtc_row_probe_data.inc",
    "scripts/diagnostics/ctm644_pair06.asm",
    "scripts/diagnostics/d5_tape_dma.asm",
    "scripts/diagnostics/d6read.asm",
    "scripts/diagnostics/ga_464.asm",
    "scripts/diagnostics/ga_464.py",
    "scripts/diagnostics/ga_464.sha256",
    "scripts/diagnostics/crtcin.asm",
    "scripts/diagnostics/crtcin.sha256",
    "scripts/diagnostics/gain.asm",
    "scripts/diagnostics/gain.sha256",
    "scripts/diagnostics/gastock.asm",

    "scripts/diagnostics/gastock.py",
    "scripts/diagnostics/gastock.sha256",
    "scripts/diagnostics/pa7_dma_overlap.asm",
    "scripts/diagnostics/pa7_dma_overlap.py",
    "scripts/diagnostics/pa8_dma_aperture.asm",
    "scripts/diagnostics/pa8_dma_aperture.py",
    "scripts/diagnostics/pa9_write_phase.asm",
    "scripts/diagnostics/pa9_write_phase.py",
    "scripts/diagnostics/pa10_dma_probe.asm",
    "scripts/diagnostics/pa10_dma_probe.py",
    "scripts/diagnostics/plus_batch_probe.asm",
    "scripts/diagnostics/plus_batch_probe.py",
    "scripts/diagnostics/plus_followup_probe.asm",
    "scripts/diagnostics/plus_followup_probe.py",
    "scripts/diagnostics/plus_openitems_probe.asm",
    "scripts/diagnostics/plus_openitems_probe.py",
    "scripts/diagnostics/plus_sprite.asm",
    "scripts/diagnostics/plus_sprite.py",
    "scripts/diagnostics/plus_window_probe.asm",
    "scripts/diagnostics/plus_window_probe.py",
    "scripts/diagnostics/plus_xentry.asm",
    "scripts/diagnostics/plus_xmove.asm",
    "scripts/diagnostics/plus_hw_probes.asm",
    "scripts/diagnostics/plus_hw_probes.py",
    "scripts/diagnostics/plus_hw_probes_sim.cpp",
    "scripts/diagnostics/plus_hw_probes_sim.py",
    "scripts/diagnostics/plus_session_probe.py",
    "scripts/diagnostics/plus_status2_probe.asm",
    "scripts/diagnostics/pri_alias_probe.py",
    "scripts/diagnostics/seethru/COPYING",
    "scripts/diagnostics/seethru/seethru.asm",
    "scripts/diagnostics/seethru/seethru.sha256",
    "scripts/diagnostics/session_common.inc",
    "scripts/diagnostics/session_ivm.asm",
    "scripts/diagnostics/session_parity.asm",
    "scripts/diagnostics/session_parity_ivm.py",
    "scripts/diagnostics/session_parity_ivm.sha256",
    "scripts/diagnostics/session_plus.asm",
    "scripts/hardware-loop/.gitignore",
    "scripts/hardware-loop/driver.py",
    "scripts/hardware-loop/shaker_ssm_inventory.py",
    "scripts/hardware-loop/sna_pull.py",
    "scripts/hardware-loop/ssm_ring.py",
    "scripts/hardware-loop/test_driver.py",
    "scripts/hardware-loop/test_shaker_ssm_inventory.py",
    "scripts/hardware-loop/test_sna_pull.py",
    "scripts/hardware-loop/test_ssm_ring_restart.py",
}
PUBLIC_SIM_DOCS = {"sim/README.md", "sim/TESTS.md", "sim/soak-golden-history.md"}
PUBLIC_ROMS = {"roms/README.md", "roms/boot.rom", "roms/cpc464nd.eZ0", "roms/build_bundle.py"}
PUBLIC_RTL_ASSETS = {
    "rtl/GA40010/40010-simplified_V03.pdf", "rtl/u765/test.dsk",
    "rtl/T80/README",
}
PUBLIC_DISKS = {"disks/make_blank.py", "disks/blank-3-inch.dsk", "disks/blank-80-tracks.dsk"}
LINK = re.compile(r"!?\[[^]]*\]\(([^)]+)\)")


def allowed(path):
    if path in TOP | PUBLIC_DOCS | PUBLIC_GITHUB | PUBLIC_SCRIPTS | PUBLIC_SIM_DOCS | PUBLIC_ROMS | PUBLIC_RTL_ASSETS | PUBLIC_DISKS:
        return True
    if path.startswith("rtl/"):
        return Path(path).suffix in {".v", ".sv", ".vhd", ".qip", ".cpp", ".h"} or Path(path).name in {"Makefile", ".gitignore"}
    if path.startswith("sys/"):
        return Path(path).suffix in {".v", ".sv", ".vhd", ".vh", ".qip", ".tcl", ".sdc"}
    if path.startswith("scripts/ci/"):
        return Path(path).suffix in {".sh", ".py", ".tcl"}
    if path.startswith("sim/"):
        return Path(path).suffix in {".cpp", ".h", ".v", ".sv", ".vhd", ".py", ".mk", ".vlt"} or Path(path).name in {"Makefile", ".gitignore"}
    return False


def main():
    tracked = subprocess.check_output(
        ["git", "ls-files", "-z"], cwd=ROOT
    ).decode().split("\0")
    tracked = [path for path in tracked if path]
    errors = [f"unapproved public path: {path}" for path in tracked if not allowed(path)]
    for name in tracked:
        if not name.endswith(".md"):
            continue
        source = ROOT / name
        for target in LINK.findall(source.read_text(errors="replace")):
            target = target.split("#", 1)[0].strip()
            if not target or "://" in target or target.startswith(("mailto:", "#")):
                continue
            target = target.split(" ", 1)[0]
            resolved = (source.parent / target).resolve()
            if not resolved.is_file() or not resolved.is_relative_to(ROOT):
                errors.append(f"broken local link: {name} -> {target}")
    for error in errors:
        print(f"public-tree: {error}", file=sys.stderr)
    if errors:
        return 1
    print(f"public-tree: OK ({len(tracked)} tracked paths)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
