# Amstrad CPC and Plus core for MiSTer

An FPGA core for the classic CPC, the Plus range and the GX4000, on its way to review by the official MiSTer maintainers. The Quartus project is `Amstrad.qpf`, the RTL is in `rtl/`, and the simulation benches are in `sim/`.

## What we are aiming for

The RTL should read as the design an experienced FPGA engineer would write today, knowing all the evidence. A reviewer should be able to say what each register is for, when it samples and why each exception exists. Aim for the simplest resulting hardware, even when a smaller edit would also work.

- Before adding a flag, a pending latch or a special case, write the block's rule as if designing it today with all the evidence. If the new case does not fit that rule, redesign the block instead of adding to it. A change that adds state says why existing state cannot express it.
- When asked to audit RTL or review a structural change, first describe the design you would choose today and compare it with the present one, including the cost of its state, interfaces and exceptions. Then list defects. Keeping the present design is a valid answer if you say why. In a small review, check whether the change patches a block that should be simplified instead.
- One module owns each decision. Other modules use its outputs and do not look at its internal state.
- Two versions are equivalent when every output and every CPU-visible read matches wherever its consumer can observe it, including inside a character, for inputs the board can produce. Private registers can change freely.
- The board changes the CRTC type only at reset (`rtl/classic_crtc_select.v`), so no state has to survive a type change. Types 0, 1 and 2 each have their own file and share at most register storage. Types 3 and 4 may share a verified timing source with a constant chip parameter and one independent instance per chip. Their pixel paths stay separate.

## Evidence

Original CPC and Plus hardware decides, including photographs of it. Next comes the French edition of Longshot's Amstrad CPC CRTC Compendium (ACCC). Translations, our notes, our tests, other emulators and the current RTL come after both. When a test disagrees with hardware, replay the same program and find out whether the test, its setup or the RTL is wrong.

- Read ACCC tables and timing diagrams from the rendered pages. Cite the section and French page where a rule is implemented. The PDFs are not licensed for redistribution, so never commit them. CRTC modules derived from the ACCC carry its attribution in their header, as in `rtl/CRTC.v` and `CREDITS.md`.
- Mark a rule measured on an original machine `HARDWARE VERIFIED [ID]`, and an inferred one `MODEL LIMIT [ID]`. The RTL comment states the rule in one sentence. The entry with that ID in [docs/evidence](docs/evidence/README.md) holds the rest: machine, program, result, photographs, replaying test, and which measurement would settle what stays open.
- Every original-hardware result gets a committed test that replays the same program, checks each measured value and cites the ID. Hardware sessions are costly to repeat. Keep these checks when you replace the implementation.
- When several rules fit the measurements and the ACCC, use the simplest and mark it `MODEL LIMIT`. If it changes something a real program could see, treat it as a behaviour change and say so. When a new result only fits with a special case, propose the measurement that would explain it before merging the special case.
- The decap-derived 40010 circuit is the reference for the classic Gate Array. Before changing its mode latch, shifter or sync, find the first divergence from it with the same inputs. See [docs/ga40010.md](docs/ga40010.md).

## Fixed limits

- `sys/` stays identical to the MiSTer template. Put project changes elsewhere.
- Snapshots use the standard SNA v3 fields and nothing private. A restored run should match an uninterrupted one after the first frame. `rtl/sna_apply.v` holds the contract.
- Ask the maintainer before handling a rare case: an unusual input combination, a state no real program reaches, or foreign data. Simple code is worth more than covering it. Reviewers present such a case as a choice, not as a defect. Defects that real software can meet still get fixed.
- Push only the branch you are working on, never `--all` or `--mirror`.

## Checking a change

A behaviour change needs a deterministic test that fails before it and passes after it, with expected values that do not come from our own simulator. A redesign that keeps behaviour needs a comparison with the old version instead. Commit the two separately where you can, and keep classic CRTC and Plus ASIC behaviour changes apart, so a regression can be bisected. New benches get a row in `sim/TESTS.md`.

```sh
make -C sim crtc-test                # CRTC pin tests, about 20 s
python3 sim/select_tests.py --check  # every bench is indexed
python3 sim/select_tests.py --run    # the benches this change can break
make -C sim lint                     # also catches wiring faults in the core top
```

The last three must pass before integration. Documentation changes need no simulation. [sim/README.md](sim/README.md) covers the other suites. Claims about when a CPU write lands need the production T80 suite.

RTL changes need an independent review, so always start one. When a model wrote the change, the reviewer is a model from another provider. If the review cannot run, try a further provider, then ask the maintainer and carry on with other work. Integrate without a review only if no answer comes, and say so in the handover. Check synthesis timing, and try important changes on a MiSTer.

If `local/dev/AGENTS.md` exists, read it too. It holds the maintainer's private working context.
