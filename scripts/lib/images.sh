# The images the charts run, shared by pipeline.sh and scan-review.sh.
# Source it from the repo folder, after setting helmfile, helm and yq to the tools to use.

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
