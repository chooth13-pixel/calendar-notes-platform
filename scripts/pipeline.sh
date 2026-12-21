#!/usr/bin/env bash
#
# The calendar-notes-platform pipeline. Stages run fastest first, and a failing stage stops the run.
#
#   Branch check:           these all hold:
#     - one run at a time: a run that finds another going fails
#     - yq is there
#     - the run is on a test branch (test/<name>)
#     - everything is committed
#     - main has not moved past it
#     - every commit on the branch has a typed message (scripts/commit-message.sh)
#   Desired-state check:    all of these hold:
#     - the shell scripts pass ShellCheck and shfmt (scripts/shell-checks.sh), which fails when either is missing
#     - no commit holds a secret (scripts/secret-scan.sh), which fails when gitleaks is missing
#     - the script tests pass, which fail when bats is missing
#     - the scan exceptions match the decisions file (scripts/exceptions.sh --check)
#     - the dashboard views (observability/) build, and every chart in helmfile.d/ fills in with its settings file
#     - the observability stack also fills in with its off settings, and every part comes out at zero pods or parked by the node rule
#                           It needs Helm, Helmfile, yq and the internet, but no cluster.
#   Third-party image scan: every image the charts run is scanned for known security problems. High and critical findings stop the run, unless listed in .trivyignore.yaml with a reason and an end date, or stated not affected in vex.openvex.json, both written from security/exceptions.yaml. Lower findings are not shown; the image scanner in the cluster records them. It needs Trivy and the internet.
#   Install:                the dashboard views, the Gateway API definitions the proxy needs, then every chart, are installed in the real stack with the admin login in PIPELINE_KUBECONFIG. A chart that fails to install is rolled back to its last working release, and the run fails.
#   Main:                   a CHANGELOG.md section for this run, named by its date and commit, is built by git-cliff from the commit messages and committed with the hooks off. main then moves forward to that commit. The folder then switches to main, and the test branch is deleted.
#
# Its script conventions are in SCRIPTS.md.

########################
### Pipeline definitions
########################

set -uo pipefail

# The git-cliff to use, which writes the changelog. CLIFF can name another one, such as a copy that is not on the PATH.
readonly cliff="${CLIFF:-git-cliff}"

# Reason: moving to the repo folder, one up from the folder this script lives in, makes it work from any folder.
cd "$(dirname "$0")/.." || exit 1

readonly run_start=$SECONDS

# The tools to use. These settings can name other ones, such as copies that are not on the PATH:
# - KUBECTL, for kubectl
# - HELM, for helm
# - HELMFILE, for helmfile
# - TRIVY, for trivy
# - YQ, for yq
readonly kubectl="${KUBECTL:-kubectl}"
readonly helm="${HELM:-helm}"
readonly helmfile="${HELMFILE:-helmfile}"
readonly trivy="${TRIVY:-trivy}"
readonly yq="${YQ:-yq}"

source scripts/lib/images.sh
source scripts/lib/scan.sh

# The observability stack's own helmfile, the only one with off settings.
readonly observability_file="helmfile.d/20-observability.yaml.gotmpl"

# The node label that parks a pod: no node has it, so a part that carries it runs no pod.
readonly park_label="calendar-notes/stack"

# The real cluster's admin login, as kind names it.
# Reason: the charts make cluster-wide items, such as the image scanner's own item types, so a narrower login would not do.
readonly context="kind-calendar-notes"

# The Gateway API definitions the proxy needs, pinned to the version the Traefik chart in helmfile.d/10-proxy.yaml asks for. Raise this version when a Traefik chart upgrade asks for a newer one.
# Reason: that chart no longer ships them, so the pipeline applies them before the charts.
readonly gateway_api_definitions="https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/standard-install.yaml"

# The allow list of reviewed findings whose risky code runs here, and the "not affected" statements for findings whose risky code never runs here.
readonly allow_list=".trivyignore.yaml"
readonly vex_file="vex.openvex.json"

# The lock that keeps this repo's runs one at a time. It lives in the system's temp folder, outside the repo.
# Reason: it is apart from calendar-notes-gitops's lock, because the two pipelines touch different parts of the cluster.
readonly lock_dir="${TMPDIR:-/tmp}/calendar-notes-platform.lock"

# images_file lists the third-party images that the image scan checks, one per line.
# Reason: it is in the lock, so it lasts only as long as the run.
readonly images_file="$lock_dir/third-party-images"

# The branch this run checks. Only a test branch can run, and only a test branch moves main.
branch="$(git branch --show-current)"
readonly branch

## Stages and steps

# fail_run: prints which stage and step failed, and ends the whole run.
# Use it as: fail_run "<stage name>" "<step name>"
fail_run() {
  local stage_name=$1 step_name=$2
  printf '\n%s\n' "FAILED: $stage_name, at \"$step_name\". The run stops here."
  exit 1
}

# step_header: prints the name of the step that starts now.
# Use it as: step_header "<name>"
step_header() {
  local name=$1
  echo
  echo "--- $name"
}

# step: runs one step of a stage. A failing step ends the whole run.
# Use it as: step "<stage name>" "<step name>" <command> <arguments>
step() {
  local stage_name=$1 step_name=$2
  shift 2
  step_header "$step_name"
  "$@" || fail_run "$stage_name" "$step_name"
}

# run_stage: runs one stage, then prints its result and time.
# Use it as: run_stage "<name>" <stage function>
run_stage() {
  local stage_name=$1 stage_function=$2
  local stage_start=$SECONDS
  printf '\n%s\n' "=== $stage_name"
  "$stage_function" "$stage_name"
  printf '\n%s\n' "PASSED: $stage_name ($((SECONDS - stage_start))s)"
}

## Branch check

# check_test_branch: fails unless the run is on a test branch, such as test/grafana-14.7.0.
# Use it as: check_test_branch "<branch>"
check_test_branch() {
  local name=$1
  [[ "$name" == test/* ]] && return 0
  echo "This run is on \"${name:-no branch}\", not a test branch. Put the change on a test/<name> branch (see README.md, Pipeline)."
  return 1
}

# check_committed: fails when any file is uncommitted or untracked, and names those files.
# Reason: the stages install the files on disk, but main moves to the commit, so the two must match.
check_committed() {
  local changes
  changes=$(git status --porcelain)
  [ -z "$changes" ] && return 0
  printf '%s\n%s\n' "These files are not committed. Commit them on the test branch, or remove them, then run again:" "$changes"
  return 1
}

# check_up_to_date: fails when main has moved past this branch, because the two changes were never checked together.
check_up_to_date() {
  git merge-base --is-ancestor main HEAD && return 0
  echo "main has moved since this branch began. Bring the branch up to date with main, which starts a fresh run."
  return 1
}

# clear_stale_lock: removes the lock when the run that made it is no longer running, such as after a crash.
# "kill -0" sends no signal; it only checks that the process is alive.
# Use it as: clear_stale_lock "<lock folder>"
clear_stale_lock() {
  local lock=$1 owner
  owner=$(cat "$lock/pid" 2> /dev/null) || return 0
  kill -0 "$owner" 2> /dev/null && return 0
  echo "Clearing a lock left by run $owner, which is no longer running."
  rm -rf "$lock"
}

# claim_lock: makes the lock and records this run's process number in it.
# Reason: "mkdir" fails when the folder exists, so only one run can make it. A run that finds it taken fails at once.
# Use it as: claim_lock "<lock folder>"
claim_lock() {
  local lock=$1
  clear_stale_lock "$lock"
  mkdir "$lock" 2> /dev/null || {
    echo "Another pipeline run is going. Try again when it ends."; return 1
  }
  echo $$ > "$lock/pid"
}

# check_yq: fails, with a message, when the yq to use can't be found, so a run never stops partway through its checks for it.
check_yq() {
  command -v "$yq" > /dev/null && return 0
  echo "yq was not found at \"$yq\". Install it, or name it in YQ (see README.md, Pipeline)."
  return 1
}

## Desired-state check

# build_views: builds the dashboard views, and fails when they do not build. The built files are not needed, so they are hidden; errors still show.
build_views() {
  "$kubectl" kustomize observability > /dev/null
}

# check_charts: fails when a chart does not fill in. The filled-in charts are not needed here, so they are hidden; errors still show.
check_charts() {
  render_charts > /dev/null
}

# render_off: prints the observability stack's charts filled in with their off settings, as switching it off installs them.
render_off() {
  "$helmfile" --quiet --helm-binary "$helm" --file "$observability_file" --environment off template
}

# still_on: reads filled-in charts and prints each part that would still run a pod, one per line, as "<kind>/<name>".
# Reason: "eval" reads one object at a time, while "eval-all" would read them all together, and joining their fields with "+" would mix one object's kind with another's name.
# Reason: Helm ignores a setting a chart doesn't know, and a chart can ignore one it knows, so a chart upgrade can quietly leave a part on; only the filled-in charts show it. A part without replicas runs one pod.
# Use it as: render_off | still_on
still_on() {
  "$yq" eval --no-doc "
    select(.kind == \"Deployment\" or .kind == \"StatefulSet\" or .kind == \"DaemonSet\")
    | select(
        (.spec.template.spec.nodeSelector[\"$park_label\"] // \"\") != \"off\"
        and (.kind == \"DaemonSet\" or (.spec.replicas // 1) != 0)
      )
    | .kind + \"/\" + .metadata.name
  " -
}

# check_off: fails, naming each part, when the off settings don't fill in, or leave any part running.
check_off() {
  local charts left_on
  charts=$(render_off) || return 1
  left_on=$(still_on <<< "$charts") || return 1
  [ -z "$left_on" ] && return 0
  printf '%s\n%s\n' "These parts still run with the off settings. Check their settings in observability/off/ against the chart:" "$left_on"
  return 1
}

## Third-party image scan

# list_images: writes every image the charts run to the images file, once each, then shows them. It fails when the charts do not fill in, or when no image is found, because the stack always runs some.
list_images() {
  chart_images > "$images_file" || return 1
  [ -s "$images_file" ] || {
    echo "No images found in the charts."; return 1
  }
  cat "$images_file"
}

# check_findings: scans every image for high and critical findings, skipping those on the allow list and those stated not affected, and fails when any image has one left.
# Reason: every image is scanned before it fails, so one run shows all the findings.
check_findings() {
  local image result=0
  while read -r image; do
    image_findings "$image" --exit-code 1 --ignorefile "$allow_list" --vex "$vex_file" || result=1
  done < "$images_file"
  return "$result"
}

## Install

# check_login: fails, with a message, when PIPELINE_KUBECONFIG names no admin login.
check_login() {
  [ -n "${PIPELINE_KUBECONFIG:-}" ] && return 0
  echo "PIPELINE_KUBECONFIG is not set. See the Pipeline section of README.md."
  return 1
}

# apply_views: applies the dashboard views to the real stack. "--server-side --force-conflicts" takes over a view another tool applied before, such as the sync agent.
apply_views() {
  "$kubectl" --kubeconfig "$PIPELINE_KUBECONFIG" --context "$context" apply --server-side --force-conflicts -k observability
}

# apply_gateway_api: applies the Gateway API definitions to the real stack. "--server-side" is needed because some definitions are too large for the record a plain apply keeps of its last change.
apply_gateway_api() {
  "$kubectl" --kubeconfig "$PIPELINE_KUBECONFIG" --context "$context" apply --server-side -f "$gateway_api_definitions"
}

# install_charts: installs or upgrades every chart in the real stack, one at a time, as helmfile.d/ sets them. With no environment, the observability stack is installed on, even when it was switched off.
install_charts() {
  KUBECONFIG="$PIPELINE_KUBECONFIG" "$helmfile" --helm-binary "$helm" --kube-context "$context" sync
}

## Main

## Changelog

# changelog_start: prints where the new section's commits start: the last changelog commit, or main when there is none yet.
changelog_start() {
  local last
  last=$(git log -1 --format=%H --grep='^docs: changelog for ' HEAD)
  echo "${last:-main}"
}

# write_changelog: puts a section, built by git-cliff from the commit messages since the last changelog commit, above the newest section in CHANGELOG.md. A range with no typed commit gets its heading only.
# Use it as: write_changelog "<heading>"
write_changelog() {
  local heading=$1 section
  section=$("$cliff" --config cliff.toml --unreleased --tag "$heading" "$(changelog_start)..HEAD") || return 1
  section="${section:-## $heading}" awk '!done && /^## /{print ENVIRON["section"]; print ""; done=1} {print} END{if(!done){print ""; print ENVIRON["section"]}}' CHANGELOG.md > CHANGELOG.md.new && mv CHANGELOG.md.new CHANGELOG.md
}

# run_name: prints this run's name for the changelog, as this repo has no versions: today's date and the tested commit, such as "2026-12-06 (abc1234)".
run_name() {
  echo "$(date +%F) ($(git rev-parse --short HEAD))"
}

# add_changelog: writes the section and commits it on the test branch as "docs: changelog for <version>", so main moves to that commit. Git hooks are off for the commit, so it starts no run.
# Use it as: add_changelog "<heading>" "<version>"
add_changelog() {
  local heading=$1 version=$2
  write_changelog "$heading" || return 1
  git add CHANGELOG.md && git -c core.hooksPath=/dev/null commit --quiet --message "docs: changelog for $version" || return 1
  echo "CHANGELOG.md has a new section: $heading."
}

# move_main: moves main forward to the current commit.
# Reason: "git fetch . HEAD:main" only fast-forwards main, and refuses anything else.
move_main() {
  git fetch --quiet . HEAD:main || return 1
  echo "main is now at $(git rev-parse --short HEAD)."
}

# drop_test_branch: switches this folder to main, which now holds the same commit, so no file changes, then deletes the test branch that passed.
# Reason: "git branch -d" deletes only a branch that main already holds, and refuses anything else.
# Use it as: drop_test_branch "<branch>"
drop_test_branch() {
  local name=$1
  git switch --quiet main && git branch --quiet -d "$name" || return 1
  echo "Deleted branch $name. This folder is now on main."
}

## Run end

# owns_lock: succeeds when this run holds the lock.
owns_lock() {
  [ "$(cat "$lock_dir/pid" 2> /dev/null)" = "$$" ]
}

# clean_up: runs when the pipeline ends, however it ends, and frees the lock. It only acts when this run holds the lock, so a run that found another going leaves that run alone.
clean_up() {
  owns_lock || return 0
  rm -rf "$lock_dir"
}

# say_failed: says the run did not pass, after a failed or stopped run.
# Use it as: say_failed <exit code>
say_failed() {
  local code=$1
  [ "$code" -eq 0 ] && return 0
  printf '\n%s\n' "Pipeline failed or was stopped ($((SECONDS - run_start))s). See the FAILED line above, if any."
}

## Stages

# Each stage function gets its own name from run_stage, and passes it to each step.
# Use it as: run_stage "<name>" branch_check
branch_check() {
  local stage_name=$1
  step "$stage_name" "Claim the run" claim_lock "$lock_dir"
  step "$stage_name" "Check yq is there" check_yq
  step "$stage_name" "Check it is a test branch" check_test_branch "$branch"
  step "$stage_name" "Check everything is committed" check_committed
  step "$stage_name" "Check main has not moved past it" check_up_to_date
  step "$stage_name" "Check the commit messages" ./scripts/commit-message.sh --range main..HEAD
}

# Use it as: run_stage "<name>" desired_state_check
desired_state_check() {
  local stage_name=$1
  step "$stage_name" "Lint and layout check of the shell scripts" env REQUIRE_SHELL_TOOLS=1 ./scripts/shell-checks.sh
  step "$stage_name" "Secret scan of every commit" env REQUIRE_GITLEAKS=1 ./scripts/secret-scan.sh
  step "$stage_name" "Script tests" env REQUIRE_BATS=1 ./scripts/script-tests.sh
  step "$stage_name" "Check the scan exceptions match the decisions" ./scripts/exceptions.sh --check
  step "$stage_name" "Build the dashboard views" build_views
  step "$stage_name" "Fill in every chart" check_charts
  step "$stage_name" "Check the off settings stop every part" check_off
}

# Use it as: run_stage "<name>" third_party_scan
third_party_scan() {
  local stage_name=$1
  step "$stage_name" "List the images" list_images
  step "$stage_name" "Scan the images, high and critical findings" check_findings
}

# install: the views go first, because Grafana reads them at start-up, and the Gateway API definitions go before the charts, because Traefik's Gateway is one of those definitions' items.
# Use it as: run_stage "<name>" install
install() {
  local stage_name=$1
  step "$stage_name" "Check the login" check_login
  step "$stage_name" "Apply the dashboard views" apply_views
  step "$stage_name" "Apply the Gateway API definitions" apply_gateway_api
  step "$stage_name" "Install the charts" install_charts
}

# Use it as: run_stage "<name>" main_forward
main_forward() {
  local stage_name=$1
  step "$stage_name" "Add the changelog section" add_changelog "$(run_name)" "$(run_name)"
  step "$stage_name" "Move main forward" move_main
  step "$stage_name" "Delete the test branch" drop_test_branch "$branch"
}

######################
### Pipeline execution
######################

trap 'say_failed "$?"; clean_up' EXIT
# Reason: "trap ... INT" ends the run on Ctrl-C as soon as the command running then returns, with 130, the usual code for Ctrl-C. Without it, bash only stops when that command was killed by the signal, and a tool that catches Ctrl-C and exits with an error, such as Trivy, would let the run carry on, as in the scan loop, which goes on to the next image. clean_up still runs, because the run ends through EXIT.
trap 'exit 130' INT

run_stage "Branch check" branch_check
run_stage "Desired-state check" desired_state_check
run_stage "Third-party image scan" third_party_scan
run_stage "Install" install
run_stage "Main" main_forward

printf '\n%s\n' "Pipeline passed ($((SECONDS - run_start))s)."
