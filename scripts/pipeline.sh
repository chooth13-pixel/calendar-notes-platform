#!/usr/bin/env bash

set -uo pipefail

readonly cliff="${CLIFF:-git-cliff}"

cd "$(dirname "$0")/.." || exit 1

readonly run_start=$SECONDS

readonly kubectl="${KUBECTL:-kubectl}"
readonly helm="${HELM:-helm}"
readonly helmfile="${HELMFILE:-helmfile}"
readonly trivy="${TRIVY:-trivy}"
readonly yq="${YQ:-yq}"

source scripts/lib/images.sh
source scripts/lib/scan.sh

readonly observability_file="helmfile.d/20-observability.yaml.gotmpl"

readonly park_label="calendar-notes/stack"

# Reason: the charts make cluster-wide items, such as the image scanner's own item types, so a narrower login would not do.
readonly context="kind-calendar-notes"

# Reason: the version is tied to the Traefik chart version in helmfile.d/10-proxy.yaml.
readonly gateway_api_definitions="https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/standard-install.yaml"

readonly allow_list=".trivyignore.yaml"
readonly vex_file="vex.openvex.json"

# Reason: it is apart from calendar-notes-gitops's lock, because the two pipelines touch different parts of the cluster.
readonly lock_dir="${TMPDIR:-/tmp}/calendar-notes-platform.lock"

readonly images_file="$lock_dir/third-party-images"

branch="$(git branch --show-current)"
readonly branch

fail_run() {
  local stage_name=$1 step_name=$2
  printf '\n%s\n' "FAILED: $stage_name, at \"$step_name\". The run stops here."
  exit 1
}

step_header() {
  local name=$1
  echo
  echo "--- $name"
}

step() {
  local stage_name=$1 step_name=$2
  shift 2
  step_header "$step_name"
  "$@" || fail_run "$stage_name" "$step_name"
}

run_stage() {
  local stage_name=$1 stage_function=$2
  local stage_start=$SECONDS
  printf '\n%s\n' "=== $stage_name"
  "$stage_function" "$stage_name"
  printf '\n%s\n' "PASSED: $stage_name ($((SECONDS - stage_start))s)"
}

check_test_branch() {
  local name=$1
  [[ "$name" == test/* ]] && return 0
  echo "This run is on \"${name:-no branch}\", not a test branch. Put the change on a test/<name> branch (see README.md, Pipeline)."
  return 1
}

check_committed() {
  local changes
  changes=$(git status --porcelain)
  [ -z "$changes" ] && return 0
  printf '%s\n%s\n' "These files are not committed. Commit them on the test branch, or remove them, then run again:" "$changes"
  return 1
}

check_up_to_date() {
  git merge-base --is-ancestor main HEAD && return 0
  echo "main has moved since this branch began. Bring the branch up to date with main, which starts a fresh run."
  return 1
}

# Reason: "kill -0" sends no signal; it only checks that the process is alive.
clear_stale_lock() {
  local lock=$1 owner
  owner=$(cat "$lock/pid" 2> /dev/null) || return 0
  kill -0 "$owner" 2> /dev/null && return 0
  echo "Clearing a lock left by run $owner, which is no longer running."
  rm -rf "$lock"
}

# Reason: "mkdir" fails when the folder exists, so only one run can make it.
claim_lock() {
  local lock=$1
  clear_stale_lock "$lock"
  mkdir "$lock" 2> /dev/null || {
    echo "Another pipeline run is going. Try again when it ends."; return 1
  }
  echo $$ > "$lock/pid"
}

check_yq() {
  command -v "$yq" > /dev/null && return 0
  echo "yq was not found at \"$yq\". Install it, or name it in YQ (see README.md, Pipeline)."
  return 1
}

build_dashboard_views() {
  "$kubectl" kustomize observability > /dev/null
}

check_charts() {
  render_charts > /dev/null
}

render_off() {
  "$helmfile" --quiet --helm-binary "$helm" --file "$observability_file" --environment off template
}

# Reason: "eval" reads one object at a time, while "eval-all" would join one object's kind with another's name.
# Reason: a chart can ignore an off setting, so this reads the filled-in charts, where a part without replicas runs one pod.
parts_still_running() {
  "$yq" eval --no-doc "
    select(.kind == \"Deployment\" or .kind == \"StatefulSet\" or .kind == \"DaemonSet\")
    | select(
        (.spec.template.spec.nodeSelector[\"$park_label\"] // \"\") != \"off\"
        and (.kind == \"DaemonSet\" or (.spec.replicas // 1) != 0)
      )
    | .kind + \"/\" + .metadata.name
  " -
}

check_off_settings() {
  local charts left_on
  charts=$(render_off) || return 1
  left_on=$(parts_still_running <<< "$charts") || return 1
  [ -z "$left_on" ] && return 0
  printf '%s\n%s\n' "These parts still run with the off settings. Check their settings in observability/off/ against the chart:" "$left_on"
  return 1
}

save_image_list() {
  chart_images > "$images_file" || return 1
  [ -s "$images_file" ] || {
    echo "No images found in the charts."; return 1
  }
  cat "$images_file"
}

# Reason: every image is scanned before it fails, so one run shows all the findings.
scan_all_images() {
  local image result=0
  while read -r image; do
    image_findings "$image" --exit-code 1 --ignorefile "$allow_list" --vex "$vex_file" || result=1
  done < "$images_file"
  return "$result"
}

check_login() {
  [ -n "${PIPELINE_KUBECONFIG:-}" ] && return 0
  echo "PIPELINE_KUBECONFIG is not set. See the Pipeline section of README.md."
  return 1
}

# Reason: "--server-side --force-conflicts" takes over a view another tool applied before, such as the sync agent.
apply_dashboard_views() {
  "$kubectl" --kubeconfig "$PIPELINE_KUBECONFIG" --context "$context" apply --server-side --force-conflicts -k observability
}

# Reason: "--server-side" is needed because some definitions are too large for the record a plain apply keeps of its last change.
apply_gateway_api() {
  "$kubectl" --kubeconfig "$PIPELINE_KUBECONFIG" --context "$context" apply --server-side -f "$gateway_api_definitions"
}

install_charts() {
  KUBECONFIG="$PIPELINE_KUBECONFIG" "$helmfile" --helm-binary "$helm" --kube-context "$context" sync
}

changelog_start() {
  local last
  last=$(git log -1 --format=%H --grep='^docs: changelog for ' HEAD)
  echo "${last:-main}"
}

write_changelog() {
  local heading=$1 section
  section=$("$cliff" --config cliff.toml --unreleased --tag "$heading" "$(changelog_start)..HEAD") || return 1
  section="${section:-## $heading}" awk '!done && /^## /{print ENVIRON["section"]; print ""; done=1} {print} END{if(!done){print ""; print ENVIRON["section"]}}' CHANGELOG.md > CHANGELOG.md.new && mv CHANGELOG.md.new CHANGELOG.md
}

run_name() {
  echo "$(date +%F) ($(git rev-parse --short HEAD))"
}

add_changelog() {
  local heading=$1 version=$2
  write_changelog "$heading" || return 1
  git add CHANGELOG.md && git -c core.hooksPath=/dev/null commit --quiet --message "docs: changelog for $version" || return 1
  echo "CHANGELOG.md has a new section: $heading."
}

# Reason: "git fetch . HEAD:main" only fast-forwards main, and refuses anything else.
move_main() {
  git fetch --quiet . HEAD:main || return 1
  echo "main is now at $(git rev-parse --short HEAD)."
}

# Reason: "git branch -d" deletes only a branch that main already holds, and refuses anything else.
drop_test_branch() {
  local name=$1
  git switch --quiet main && git branch --quiet -d "$name" || return 1
  echo "Deleted branch $name. This folder is now on main."
}

owns_lock() {
  [ "$(cat "$lock_dir/pid" 2> /dev/null)" = "$$" ]
}

release_lock() {
  owns_lock || return 0
  rm -rf "$lock_dir"
}

report_failure() {
  local code=$1
  [ "$code" -eq 0 ] && return 0
  printf '\n%s\n' "Pipeline failed or was stopped ($((SECONDS - run_start))s). See the FAILED line above, if any."
}

branch_check() {
  local stage_name=$1
  step "$stage_name" "Claim the run" claim_lock "$lock_dir"
  step "$stage_name" "Check yq is there" check_yq
  step "$stage_name" "Check it is a test branch" check_test_branch "$branch"
  step "$stage_name" "Check everything is committed" check_committed
  step "$stage_name" "Check main has not moved past it" check_up_to_date
  step "$stage_name" "Check the commit messages" ./scripts/commit-message.sh --range main..HEAD
}

desired_state_check() {
  local stage_name=$1
  step "$stage_name" "Lint and layout check of the shell scripts" env REQUIRE_SHELL_TOOLS=1 ./scripts/shell-checks.sh
  step "$stage_name" "Secret scan of every commit" env REQUIRE_GITLEAKS=1 ./scripts/secret-scan.sh
  step "$stage_name" "Script tests" env REQUIRE_BATS=1 ./scripts/script-tests.sh
  step "$stage_name" "Check the scan exceptions match the decisions" ./scripts/exceptions.sh --check
  step "$stage_name" "Build the dashboard views" build_dashboard_views
  step "$stage_name" "Fill in every chart" check_charts
  step "$stage_name" "Check the off settings stop every part" check_off_settings
}

third_party_scan() {
  local stage_name=$1
  step "$stage_name" "List the images" save_image_list
  step "$stage_name" "Scan the images, high and critical findings" scan_all_images
}

# Reason: the views go first, because Grafana reads them at start-up, and the Gateway API definitions go before the charts, because Traefik's Gateway is one of those definitions' items.
install() {
  local stage_name=$1
  step "$stage_name" "Check the login" check_login
  step "$stage_name" "Apply the dashboard views" apply_dashboard_views
  step "$stage_name" "Apply the Gateway API definitions" apply_gateway_api
  step "$stage_name" "Install the charts" install_charts
}

main_forward() {
  local stage_name=$1
  step "$stage_name" "Add the changelog section" add_changelog "$(run_name)" "$(run_name)"
  step "$stage_name" "Move main forward" move_main
  step "$stage_name" "Delete the test branch" drop_test_branch "$branch"
}

trap 'report_failure "$?"; release_lock' EXIT
# Reason: without "trap ... INT", a tool that catches Ctrl-C and exits with an error, such as Trivy, would let the run carry on.
trap 'exit 130' INT

run_stage "Branch check" branch_check
run_stage "Desired-state check" desired_state_check
run_stage "Third-party image scan" third_party_scan
run_stage "Install" install
run_stage "Main" main_forward

printf '\n%s\n' "Pipeline passed ($((SECONDS - run_start))s)."
