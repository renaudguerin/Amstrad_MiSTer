#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
checker="$script_dir/check-quartus-timing.sh"
fixture_dir="$(mktemp -d)"
trap 'rm -rf "$fixture_dir"' EXIT

core_clock='emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk'

write_report() {
	local path="$1"
	local setup_slack="$2"
	local setup_tns="$3"
	local hold_slack="$4"
	local hold_tns="$5"

	cat > "$path" <<EOF
TimeQuest Timing Analyzer Summary

Type  : Setup '$core_clock'
Slack : $setup_slack
TNS   : $setup_tns

Type  : Hold '$core_clock'
Slack : $hold_slack
TNS   : $hold_tns

Type  : Recovery '$core_clock'
Slack : 7.872
TNS   : 0.000

Type  : Removal '$core_clock'
Slack : 0.817
TNS   : 0.000
EOF
}

expect_pass() {
	local name="$1"
	local report="$2"
	if ! "$checker" "$report" > "$fixture_dir/$name.out" 2>&1; then
		printf 'expected timing fixture to pass: %s\n' "$name" >&2
		cat "$fixture_dir/$name.out" >&2
		exit 1
	fi
}

expect_fail() {
	local name="$1"
	local report="$2"
	if "$checker" "$report" > "$fixture_dir/$name.out" 2>&1; then
		printf 'expected timing fixture to fail: %s\n' "$name" >&2
		cat "$fixture_dir/$name.out" >&2
		exit 1
	fi
}

write_report "$fixture_dir/clean.summary" 0.378 0.000 0.171 -0.000
expect_pass clean "$fixture_dir/clean.summary"

# A healthy HDMI clock must not hide missing analysis for the core.
write_report "$fixture_dir/core.summary" 0.378 0.000 0.245 0.000
for kind in Setup Hold Recovery Removal; do
	sed "/^Type  : $kind /s/emu|pll|/pll_hdmi|/" "$fixture_dir/core.summary" > "$fixture_dir/missing-core.summary"
	expect_fail "missing-core-$kind" "$fixture_dir/missing-core.summary"
done
sed 's/7[.]872/-0.002/' "$fixture_dir/core.summary" > "$fixture_dir/recovery.summary"
expect_fail recovery "$fixture_dir/recovery.summary"
sed 's/0[.]817/-0.003/' "$fixture_dir/core.summary" > "$fixture_dir/removal.summary"
expect_fail removal "$fixture_dir/removal.summary"

write_report "$fixture_dir/setup-slack.summary" -0.047 0.000 0.245 0.000
expect_fail setup-slack "$fixture_dir/setup-slack.summary"

write_report "$fixture_dir/hold-slack.summary" 0.378 0.000 -0.001 0.000
expect_fail hold-slack "$fixture_dir/hold-slack.summary"

write_report "$fixture_dir/setup-tns.summary" 0.378 -0.650 0.245 0.000
expect_fail setup-tns "$fixture_dir/setup-tns.summary"

write_report "$fixture_dir/hold-tns.summary" 0.378 0.000 0.245 -0.100
expect_fail hold-tns "$fixture_dir/hold-tns.summary"

cat > "$fixture_dir/missing-hold.summary" <<'EOF'
Type  : Setup 'clock_a'
Slack : 0.378
TNS   : 0.000
EOF
expect_fail missing-hold "$fixture_dir/missing-hold.summary"

cat > "$fixture_dir/truncated.summary" <<'EOF'
Type  : Setup 'clock_a'
Slack : 0.378
Type  : Hold 'clock_a'
Slack : 0.171
TNS   : 0.000
EOF
expect_fail truncated "$fixture_dir/truncated.summary"

write_report "$fixture_dir/malformed.summary" unconstrained 0.000 0.245 0.000
expect_fail malformed "$fixture_dir/malformed.summary"

: > "$fixture_dir/empty.summary"
expect_fail empty "$fixture_dir/empty.summary"
expect_fail missing "$fixture_dir/does-not-exist.summary"

# TimeQuest 17 prefixes every analysis with a model when multicorner
# analysis is enabled. A worse corner may appear last.
multi="$fixture_dir/multi.summary"
for speed in Slow Fast; do
	for temp in 100C -40C; do
		model="$speed 1100mV $temp Model"
		sed "s/^Type  : /Type  : $model /" "$fixture_dir/core.summary" >> "$multi"
		cat >> "$multi" <<EOF
Type  : $model Minimum Pulse Width '$core_clock'
Slack : 0.976
TNS   : 0.000

Type  : $model Setup 'spi_sck'
Slack : 1.000
TNS   : 0.000
EOF
	done
done
sed '/Fast 1100mV -40C Model Hold/{n;s/0[.]245/0.116/;}' "$multi" > "$fixture_dir/worst.summary"
"$checker" --multicorner "$fixture_dir/worst.summary" > "$fixture_dir/worst.out"
grep -q 'core slack .*hold 0[.]116,' "$fixture_dir/worst.out"
if "$checker" --multicorner "$fixture_dir/clean.summary" >/dev/null 2>&1; then
	echo 'single model passed the multicorner CI gate' >&2
	exit 1
fi
sed '/Fast 1100mV -40C Model Hold/{n;s/0[.]245/-0.001/;}' "$multi" > "$fixture_dir/negative-fast.summary"
expect_fail negative-fast "$fixture_dir/negative-fast.summary"
sed '/Fast 1100mV -40C Model/,$d' "$multi" > "$fixture_dir/three.summary"
expect_fail three "$fixture_dir/three.summary"
sed '/Fast 1100mV -40C Model Setup .*spi_sck/,$d' "$multi" > "$fixture_dir/missing-spi.summary"
expect_fail missing-spi "$fixture_dir/missing-spi.summary"
sed 's/0[.]976/-0.003/' "$multi" > "$fixture_dir/pulse.summary"
expect_fail pulse "$fixture_dir/pulse.summary"
sed 's/-40C/100C/' "$multi" > "$fixture_dir/duplicates.summary"
expect_fail duplicates "$fixture_dir/duplicates.summary"

printf 'Quartus timing closure parser: passed\n'
