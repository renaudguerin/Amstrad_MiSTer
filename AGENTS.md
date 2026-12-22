# Repository guidance

This is an experimental MiSTer Amstrad CPC/Plus core. The FPGA project is `Amstrad.qpf`; RTL is in `rtl/` and simulation benches are in `sim/`. Keep classic CRTC and Plus ASIC behaviour changes separable for regression and bisection.

## Golden rule: clean, general RTL

Every RTL change must look clean, principled, and hardware-motivated to an experienced FPGA engineer. Always seek the simplest **general hardware rule** that fits all observations naturally rather than one-off hacks, page-specific guards, or cross-module snooping (such as the motherboard inspecting internal CRTC/snapshot state). When a new fix overlaps an existing workaround, proactively consolidate into the single owning hardware mechanism instead of layering another special case; if missing hardware measurements prevent a general rule, hold off and record the needed probe rather than force-fitting.

Real hardware is the final authority for behaviour. For classic CRTC rules, consult the latest French Amstrad CPC CRTC Compendium and cite its section and page in source derived tests or implementation comments. The English translation is a navigation aid. Keep the Compendium PDFs untracked; they are not licensed for redistribution here. CRTC modules derived from the Compendium need its attribution in source headers; see `rtl/CRTC.v` and `CREDITS.md`.

For behaviour changes, create a deterministic test that fails before the fix and passes after it. Index new benches in `sim/TESTS.md`. Run `python3 sim/select_tests.py --check` and `python3 sim/select_tests.py --run` before integrating code or test changes; pure documentation edits do not need simulation. Use `make -C sim crtc-test` for focused classic CRTC work. Review synthesis timing and test important changes on hardware.

## Preserve hardware evidence

For a timing rule established on original hardware, put a one-sentence `HARDWARE VERIFIED [ID]` marker with its ACCC reference at the owning RTL. Put the machine or chip, test case, measured result, replaying regression and evidence location under the same ID in [docs/evidence](docs/evidence/README.md). Mark an inferred implementation separately as `MODEL LIMIT [ID]` when the observation leaves the internal mechanism open, and say in the entry what observation would settle it. RTL comments explain the rule and why the code takes its shape; case histories, photo names and internal tracker IDs belong in the evidence entry. Keep the observable check when replacing the implementation.

Every original-hardware result also gets a deterministic regression that replays its test case (same program and inputs) and asserts each measured value, and cites the evidence ID or the photographs in its source comment. This test belongs in the suite: hardware runs are costly to repeat, and later changes routinely touch the timing they pin. When a result settles a `MODEL LIMIT`, remove the marker and keep it only for the part the observation cannot resolve, such as phase below the test's resolution.

Use the decap-derived 40010 circuit as the topology and phase reference for the classic Gate Array. See [CREDITS.md](CREDITS.md) and upstream commit `489f340`. Before changing its mode latch, shifter or sync, locate the first divergence with the same accepted inputs. Check motherboard timing and presentation at their own boundaries. The one-way shifter follows upstream. See [mode acquisition and timing limits](docs/ga40010.md) for the 36AA latch evidence and the separate pen and blank timing models.

## Snapshot restore

Snapshots use standard SNA v3 fields only, with no private extension. Restore loads every v3 field into its owner, recomputes derived flags from the restored counters and registers, gives edge detectors and sync histories the restored pin levels, and starts everything else at reset or idle. A restored run may differ from an uninterrupted one only during the first frame; `sna-round-trip-test` checks that. Extra saved state needs a visible error lasting beyond the first frame or a shifted interrupt, and the maintainer's agreement; it goes in a custom chunk, never in header bytes. The contract lives in `rtl/sna_apply.v`.

## Rare edge cases

Ask the maintainer before adding handling for an unusual input combination, an unrealistic machine state or compatibility with foreign or legacy data. Code simplicity ranks above exhaustive coverage of improbable situations. Reviewers flag such cases as trade-offs, not correctness requirements. Real defects on realistic paths are still fixed.

## Consolidate shared decisions

When successive fixes touch the same decision or expose a regression where their cases overlap, examine the affected rules together. Identify the invariant and which state owns it. If the evidence supports one decision, proactively make the smallest consolidation that expresses it in one place. Keep distinct hardware mechanisms and timing boundaries separate.

Commit behaviour changes separately from behaviour-preserving consolidation. For timing-sensitive logic, compare outputs and relevant state cycle by cycle on original caller traces, and include the overlapping transitions that exposed the problem. Check synthesis timing when the consolidation touches a critical path. If the evidence leaves ownership unresolved, record the observation that would distinguish the cases.

If `local/dev/AGENTS.md` is installed, read it for the maintainer's additional private development context. The public checkout must remain usable without it.
