# shellcheck shell=bash
# The images the charts run, shared by pipeline.sh, scan-review.sh and chart-images.sh.
# Source it from the repo folder, after setting helmfile, helm and yq to the tools to use.
: "${helmfile:?}" "${helm:?}" "${yq:?}"

# render_charts: prints every chart in helmfile.d/ filled in with its settings file, as it is installed.
render_charts() {
  "$helmfile" --quiet --helm-binary "$helm" template
}

# chart_images: prints every image the charts run, once each, sorted. It fails when the charts do not fill in.
# yq prints the value of every "image" key.
chart_images() {
  local charts
  charts=$(render_charts) || return 1
  "$yq" eval --no-doc '.. | select(tag == "!!map" and has("image")) | .image | select(tag == "!!str")' - <<< "$charts" | sort -u
}

# image_charts: prints every image the charts run, once per chart that runs it, sorted, with the chart that brings it in and the chart's version from helmfile's release list, as "<image> <chart> <version>". A subchart's image gets its parent chart. It fails when the charts do not fill in.
# Reason: yq drops the "# Source: <chart>/..." line Helm writes at the top of each document after the first, so sed turns it into a source_chart key first.
image_charts() {
  local charts releases sources
  charts=$(render_charts) || return 1
  releases=$("$helmfile" --quiet --helm-binary "$helm" list --output json) || return 1
  sources=$(sed -E 's@^# Source: ([^/]+)/.*$@source_chart: \1@' <<< "$charts")
  RELEASES="$releases" "$yq" eval --no-doc '
    (
      strenv(RELEASES)
      | from_json
      | map({
          "key": (.chart | sub("^.*/"; "")),
          "value": .version
        })
      | from_entries
    ) as $versions
    | select(tag == "!!map")
    | (.source_chart // "") as $chart
    | ..
    | select(tag == "!!map" and has("image"))
    | .image
    | select(tag == "!!str")
    | . + " " + $chart + " " + ($versions[$chart] // "")
  ' - <<< "$sources" | sort -u
}
