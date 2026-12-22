# Building the MiSTer core

The project targets the DE10-Nano with Quartus Prime Lite 17.0.2 and Cyclone V device support. Use `Amstrad.qpf` as the project file.

## GitHub Actions

The [build workflow](../.github/workflows/build.yml) runs simulation checks and produces a downloadable RBF, fitter summary and timing report when synthesis is selected. Pull requests run the build checks. A release's attached RBF is the easiest installation path.

Different branches can synthesize in parallel. A new Quartus job cancels an
active compile for the same Git ref, even across hosted and local runners.
Each pull request has its own merge ref and always builds on GitHub.

Synthesis defaults to GitHub-hosted runners. In the owning repository, a
single build can use the idle Quartus VM if the hosted routing job waited at
least three minutes to start. For a manual build, select **Keep synthesis on
GitHub-hosted runners** or pass `-f hosted_only=true` to
`gh workflow run build.yml` to disable overflow.

## Local build

On a machine with Quartus 17.0.2 and Cyclone V support:

```sh
quartus_sh --flow compile Amstrad.qpf
scripts/ci/check-quartus-timing.sh --multicorner output_files/Amstrad.sta.summary
```

The timing check requires all four Cyclone V corners and checks the machine
PLL alongside the other reported clocks. The RBF appears at
`output_files/Amstrad.rbf`. See the [installation instructions](../README.md#install).

On a host with Verilator 5+, GNU Make and a C++17 compiler, run `python3 sim/select_tests.py --run` for benches selected by a change, or `make -C sim` for all fast benches. See the [test guide](../sim/README.md).

## Starting a development build

MiSTer Main asserts status bit 0 while applying the saved options and
loading firmware. The CPU stays in reset until that first assertion and
release, so it cannot execute residual SDRAM contents during configuration.
If you program the FPGA over JTAG with Main stopped, restart Main to
initialize the core. A standalone test host must send the same reset
sequence before starting a snapshot, tape or cartridge transfer.
