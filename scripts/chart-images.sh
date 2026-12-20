#!/usr/bin/env bash
#
# Prints each chart with its version, then each image it runs, as a tree: "┬ <chart> <version>", then a "├─ <image>" line for each image but the last, which is "└─ <image>": the versions a passed run installs. A subchart's image shows under its parent chart.
#
# It needs Helm, Helmfile, yq and the internet, but no cluster.
#
# Use it as: ./scripts/chart-images.sh
# Its script conventions are in SCRIPTS.md.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

# The helm, helmfile and yq to use. HELM, HELMFILE and YQ can name other ones, such as copies that are not on the PATH.
readonly helm="${HELM:-helm}"
readonly helmfile="${HELMFILE:-helmfile}"
readonly yq="${YQ:-yq}"

source scripts/lib/images.sh

# check_tool: fails, with a message, when a tool the script needs can't be found.
# Use it as: check_tool "<name>" "<path>" "<setting>"
check_tool() {
  local name=$1 path=$2 setting=$3
  command -v "$path" > /dev/null && return 0
  echo "$name was not found at \"$path\". Install it, or name it in $setting." >&2
  return 1
}

# print_tree: prints image lines, as image_charts prints them, as a tree: each chart with its version, then its images, sorted.
# Use it as: print_tree "<image lines>"
print_tree() {
  local images=$1
  IMAGES="$images" "$yq" -n '
    strenv(IMAGES)
    | split("\n")
    | map(select(. != "") | split(" "))
    | sort_by(.[1])
    | group_by(.[1] + " " + .[2])
    | .[]
    | (map(.[0]) | sort) as $images
    | ["┬ " + .[0][1] + " " + .[0][2]]
      + ($images[:-1] | map("├─ " + .))
      + ["└─ " + $images[-1]]
    | .[]
  '
}

main() {
  check_tool helm "$helm" HELM && check_tool helmfile "$helmfile" HELMFILE && check_tool yq "$yq" YQ || exit 1
  local images
  images=$(image_charts) || exit 1
  print_tree "$images"
}

trap 'exit 130' INT
main
