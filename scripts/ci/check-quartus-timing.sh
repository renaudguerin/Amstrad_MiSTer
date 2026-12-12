#!/usr/bin/env bash
set -euo pipefail

require_corners=0
if [[ "${1:-}" == --multicorner ]]; then
	require_corners=1
	shift
fi
if [[ "$#" -ne 1 ]]; then
	printf 'usage: %s [--multicorner] <Amstrad.sta.summary>\n' "${0##*/}" >&2
	exit 2
fi

report="$1"
if [[ ! -s "$report" ]]; then
	printf 'timing closure: missing or empty report: %s\n' "$report" >&2
	exit 1
fi

# Quartus emits one Type/Slack/TNS triplet per clock and analysis kind.  Parse
# synchronous and asynchronous register checks, requiring the core PLL in each.
# This deliberately fails closed: an unfamiliar/truncated summary must not
# turn a synthesis leg green merely because no negative number was matched.
awk -v require_corners="$require_corners" '
	BEGIN {
		# Cyclone V, Quartus 17.0.2. The legacy summary omits the model.
		split("Slow Fast", speeds, " ")
		split("100C -40C", temperatures, " ")
		for (i in speeds)
			for (j in temperatures)
				corners[speeds[i] " 1100mV " temperatures[j]] = 1
	}
	function fail(message) {
		printf "timing closure: %s\n", message > "/dev/stderr"
		failed = 1
	}
	function numeric(value) {
		return value ~ /^-?([0-9]+([.][0-9]*)?|[.][0-9]+)$/
	}
	function finish_entry() {
		if (kind == "")
			return
		if (!have_slack || !have_tns) {
			fail("incomplete " kind " entry: " label)
			kind = ""
			return
		}

		count[kind]++
		if (seen[corner,kind,clock_name]++)
			fail("duplicate clock entry: " label)
		coverage[kind,clock_name]++
		if (clock_name ~ /^\047emu[|]pll[|].*[|]divclk\047$/) {
			if (!(kind in core) || slack + 0 < core[kind] + 0)
				core[kind] = slack
		}
		if (slack + 0 < 0)
			fail(kind " slack is negative (" slack "): " label)
		if (tns + 0 != 0)
			fail(kind " TNS is nonzero (" tns "): " label)

		if (!have_min[kind] || slack + 0 < minimum[kind] + 0) {
			minimum[kind] = slack
			have_min[kind] = 1
		}
		kind = ""
	}

	$1 == "Type" && $2 == ":" {
		finish_entry()
		label = $0
		corner = "single"
		k = 3
		if ($6 == "Model") {
			corner = $3 " " $4 " " $5
			if (!(corner in corners))
				fail("unexpected model: " label)
			multi = 1
			k = 7
		} else
			single = 1
		kind = $k
		if (kind == "Minimum" && $(k+1) == "Pulse" && $(k+2) == "Width") {
			kind = "Minimum Pulse Width"
			k += 2
		} else if (kind !~ /^(Setup|Hold|Recovery|Removal)$/)
			fail("unexpected analysis: " label)
		clock_name = $(k+1)
		if (NF != k+1 || clock_name !~ /^\047.+\047$/)
			fail("invalid clock: " label)
		have_slack = 0
		have_tns = 0
		next
	}

	kind != "" && $1 == "Slack" && $2 == ":" {
		if (have_slack)
			fail("duplicate Slack field: " label)
		else if (!numeric($3))
			fail("invalid Slack value (" $3 "): " label)
		else {
			slack = $3
			have_slack = 1
		}
		next
	}

	kind != "" && $1 == "TNS" && $2 == ":" {
		if (have_tns)
			fail("duplicate TNS field: " label)
		else if (!numeric($3))
			fail("invalid TNS value (" $3 "): " label)
		else {
			tns = $3
			have_tns = 1
		}
		next
	}

	END {
		finish_entry()
		if (single && (multi || require_corners))
			fail("expected a model on every clock entry")
		for (entry in coverage)
			if (coverage[entry] != (multi ? 4 : 1)) {
				split(entry, parts, SUBSEP)
				fail("incomplete corner coverage: " parts[1] " " parts[2])
			}
		n = split("Setup Hold Recovery Removal", checks, " ")
		if (multi) checks[++n] = "Minimum Pulse Width"
		for (i = 1; i <= n; i++)
			if (!(checks[i] in core))
				fail("missing emu PLL " checks[i] " analysis")
		if (failed)
			exit 1
		printf "timing closure: PASS (setup min %s ns across %d entries; hold min %s ns across %d entries; TNS zero)\n", \
			minimum["Setup"], count["Setup"], minimum["Hold"], count["Hold"]
		printf "core slack (ns): setup %s, hold %s, recovery %s, removal %s\n", \
			core["Setup"], core["Hold"], core["Recovery"], core["Removal"]
	}
' "$report"
