# Building the core

The project targets the DE10-Nano (Cyclone V) using Quartus Prime Lite 17.0.2. The project file is `Amstrad.qpf`.

For everyday use, download a pre-built `.rbf` from [Releases](https://github.com/renaudguerin/Amstrad_MiSTer/releases).

## Local FPGA build

On a machine with Quartus Prime Lite 17.0.2 and Cyclone V device support installed:

```sh
quartus_sh --flow compile Amstrad.qpf
scripts/ci/check-quartus-timing.sh --multicorner output_files/Amstrad.sta.summary
```

The timing check verifies all four Cyclone V corners across every reported clock. The compiled bitstream is written to `output_files/Amstrad.rbf`. See the [installation instructions](../README.md#install) to deploy it to your MiSTer.

## Simulation tests

On a host with Verilator 5+, GNU Make and a C++17 compiler:

```sh
python3 sim/select_tests.py --run    # run benches affected by your changes
make -C sim                          # run all fast benches
make -C sim lint                     # lint RTL and core top wiring
```

See [sim/README.md](../sim/README.md) for the full test suite, including the production Z80 (T80) replays and GHDL/sjasmplus setup.

## GitHub Actions

The [build workflow](../.github/workflows/build.yml) runs simulation and lint checks on pull requests and produces a downloadable `.rbf`, fitter summary and timing report when synthesis runs. Pushing a new commit to the same branch cancels any in-progress synthesis job for that ref.

## Running a development build over JTAG

At startup, MiSTer Main asserts status bit 0 while applying saved options and loading firmware. The core holds the CPU in reset until that first assertion and release so it cannot execute stale SDRAM contents. If you program the FPGA directly over JTAG while Main is stopped, restart Main to initialize the core. Standalone test hosts must issue the same initial reset pulse before starting a snapshot, tape or cartridge transfer.
