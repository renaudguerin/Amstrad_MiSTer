#!/usr/bin/env bash
# Exercise the actual router without a checkout in the privileged job or live API calls.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GITHUB_OUTPUT="$tmp/output" GITHUB_REPOSITORY=renaudguerin/Amstrad_MiSTer
export GITHUB_RUN_ID=123 GITHUB_RUN_ATTEMPT=2 GITHUB_JOB=route GITHUB_EVENT_NAME=push
export GH_TOKEN=jobs VM_TOKEN=runners LEGS='["full"]' HOSTED_ONLY=false

# Run the router as written in the workflow, with fake credentials and gh.
ruby -ryaml > "$tmp/route.sh" <<'RUBY'
build, local = %w[build local-build].map do |file|
  YAML.safe_load(File.read(".github/workflows/#{file}.yml")).fetch("jobs")
end
[build["synthesis"], local["quartus"]].each do |job|
  rule = job.fetch("concurrency")
  abort "Superseded Quartus jobs must cancel" unless rule["cancel-in-progress"] == true
  abort "Expected shared per-ref key" unless rule["group"] == 'build-core-synthesis-${{ github.ref }}'
end
abort "Benchmark legs would cancel each other" unless build.dig("synthesis", "strategy", "max-parallel") == 1
guard = "(github.event_name == 'workflow_dispatch' || github.event_name == 'push') && " \
        "github.repository == 'renaudguerin/Amstrad_MiSTer'"
abort "Check the VM trust boundary" unless local.dig("quartus", "if").to_s.split.join(" ") == guard

route = build.fetch("route")
abort "Router needs Actions read access" unless route.dig("permissions", "actions") == "read"
pick = route.fetch("steps").find { |s| s["id"] == "pick" }
abort "Manual override disconnected" unless pick.dig("env", "HOSTED_ONLY") == '${{ inputs.hosted_only }}'
abort "Missing jobs token" unless pick.dig("env", "GH_TOKEN") == '${{ github.token }}'
abort "Missing runner token" unless pick.dig("env", "VM_TOKEN") == '${{ secrets.QUARTUS_VM_TOKEN }}'
puts pick.fetch("run")
RUBY

cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
case "$GH_TOKEN $*" in
  "jobs api repos/renaudguerin/Amstrad_MiSTer/actions/runs/123/attempts/2/jobs")
    printf '%s\n' "$JOBS" ;;
  "runners api repos/renaudguerin/Amstrad_MiSTer/actions/runners")
    printf '%s\n' "$RUNNERS" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/gh"
export PATH="$tmp:$PATH"
export RUNNERS='{"runners":[{"labels":[{"name":"quartus-vm"}],"status":"online","busy":false}]}'
export JOBS='{"jobs":[{"name":"route","created_at":"2026-01-01T00:00:00Z","started_at":"2026-01-01T00:03:00Z"}]}'

expect() {
    : > "$GITHUB_OUTPUT"
    if ! bash -e -o pipefail "$tmp/route.sh" > "$tmp/log" 2>&1 ||
       [[ "$(cat "$GITHUB_OUTPUT")" != "target=$1" ]]; then
        cat "$tmp/log" >&2
        echo "Expected $1 for $2" >&2
        exit 1
    fi
}

JOBS="${JOBS/03:00/02:59}" expect hosted 'short hosted wait'
expect vm 'hosted backlog with idle VM'
GITHUB_EVENT_NAME=workflow_dispatch LEGS='["smoke"]' expect vm 'manual smoke with backlog'
GITHUB_EVENT_NAME=workflow_dispatch HOSTED_ONLY=true expect hosted 'manual override'
GITHUB_EVENT_NAME=pull_request expect hosted 'pull request'
GITHUB_REPOSITORY=example/fork expect hosted 'fork'
LEGS='["full","smoke"]' expect hosted 'benchmark'
VM_TOKEN='' expect hosted 'missing runner token'
JOBS='{}' expect hosted 'no job data'
GH_TOKEN='' expect hosted 'jobs API failure'
RUNNERS='invalid' expect hosted 'bad runner data'
RUNNERS="${RUNNERS/online/offline}" expect hosted 'offline VM'
RUNNERS="${RUNNERS/false/true}" expect hosted 'busy VM'
RUNNERS="${RUNNERS/quartus-vm/another-runner}" expect hosted 'wrong runner'
echo 'PASS Quartus per-ref cancellation and overflow routing'
