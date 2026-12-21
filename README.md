# calendar-notes-platform

Part of Calendar Notes, with its docs in [`calendar-notes`](https://github.com/chooth13-pixel/calendar-notes) and its sibling repos [`calendar-notes-web`](https://github.com/chooth13-pixel/calendar-notes-web), [`calendar-notes-gitops`](https://github.com/chooth13-pixel/calendar-notes-gitops) and [`calendar-notes-infra`](https://github.com/chooth13-pixel/calendar-notes-infra).

Calendar Notes is a date-only calendar web app: each event is a note on a day, with no times. It keeps its events in the browser and opens even when the server is off. This repo holds the shared services that run in its cluster for every stack, not for one app: the proxy, which serves both stacks over https, and the observability stack beside them, which collects numbers, logs and image scan findings and shows them on dashboards. It changes rarely, so a local pipeline checks each change and installs it straight into the real stack, with Helmfile, rather than through the sync agent.

```mermaid
flowchart LR
  browser(["Browser on the local machine"]) -- "https, self-signed certificate" --> proxy["Traefik proxy, Gateway API"]
  proxy -- "localhost:8080" --> live["Real stack: the web app"]
  proxy -- "localhost:8081" --> test["Test stack: a pipeline run's web app"]
  subgraph obs ["Observability stack"]
    metrics["Prometheus: numbers"]
    logs["Fluent Bit and Loki: logs"]
    scanner["Trivy Operator: image findings"]
    grafana["Grafana dashboards, localhost:8082"]
  end
  live -. "requests" .-> metrics
  live -. "web server logs" .-> logs
  cluster["Cluster and sync agent"] -. "health and syncs" .-> metrics
  metrics & logs & scanner --> grafana
```

- **One https front door:** Traefik serves both stacks over https with one self-signed certificate, with routes written in Gateway API, Kubernetes' current routing standard.
- **Every change is checked before it's installed:**
  - script tests
  - a Helmfile render check
  - a third-party image scan that stops on high and critical findings
  - then an install that rolls back on failure
- **Reviewed risk, not silenced risk:** each accepted finding has an end date or a "not affected" statement with its reason.
- **Off when not needed:** one setting turns the observability stack off in seconds, keeping its stored data, and back on.

How this repo fits with the others is in [How the repos fit together](https://github.com/chooth13-pixel/calendar-notes/blob/main/explanation/architecture.md). What phase 1 taught, across all the repos, is on the [lessons page](https://github.com/chooth13-pixel/calendar-notes/blob/main/explanation/lessons/01-offline.md).

## Contents
- [Where it lives](#where-it-lives)
- [Checks](#checks)
- [Build-time choices](#build-time-choices)
- [Setup](#setup)
- [Pipeline](#pipeline)
  - [Starting on a test branch](#starting-on-a-test-branch)
  - [Script tests](#script-tests)
  - [Third-party image scan](#third-party-image-scan)
  - [Scan review](#scan-review)
  - [Troubleshooting: Pipeline failure due to a scan finding](#troubleshooting-pipeline-failure-due-to-a-scan-finding)
  - [Troubleshooting: Pipeline failure due to config drift](#troubleshooting-pipeline-failure-due-to-config-drift)
- [Commit messages](#commit-messages)
  - [Changelog](#changelog)
- [Proxy](#proxy)
  - [Making the certificate](#making-the-certificate)
  - [Trusting the certificate](#trusting-the-certificate)
  - [Storing the certificate](#storing-the-certificate)
  - [Renewing the certificate](#renewing-the-certificate)
- [Observability](#observability)
  - [Metrics](#metrics)
  - [Logs](#logs)
  - [Image scanner](#image-scanner)
  - [Dashboards](#dashboards)
  - [Turning the stack off and on](#turning-the-stack-off-and-on)
- [License](#license)

## Where it lives

| Folder or file | What it holds | Details |
|---|---|---|
| `helmfile.d/10-proxy.yaml`, `proxy/` | The proxy's chart, its pinned version and its settings | [Proxy](#proxy) |
| `helmfile.d/20-observability.yaml.gotmpl`, `observability/` | The observability stack's charts, their settings, the dashboard views, and the `off` settings | [Observability](#observability) |
| `scripts/` | `pipeline.sh`, `scan-review.sh`, `exceptions.sh`, `chart-images.sh`, `script-tests.sh`, `commit-message.sh`, `shell-checks.sh` and `secret-scan.sh`, with the image list and scan steps they share in `scripts/lib/` | Each script's own header, and [SCRIPTS.md](SCRIPTS.md) |
| `scripts/tests/` | The script tests, one test file per script (such as `pipeline-run.bats`), their shared setup (`helpers.bash`), the mock tools (`fakes/`), and bats with its helpers as pinned git submodules (`bats/` and `test_helper/`) | [Script tests](#script-tests), [TESTS.md](TESTS.md) |
| `.githooks/` | The hooks that start the pipeline on a test branch and check commit messages | [Starting on a test branch](#starting-on-a-test-branch) |
| `vex.openvex.json`, `.trivyignore.yaml`, `security/` | Reviewed scan findings, and the scan review's decisions file | [Third-party image scan](#third-party-image-scan), [Scan review](#scan-review) |
| `cliff.toml`, `CHANGELOG.md` | The changelog and how it is built | [Changelog](#changelog) |

## Checks

From the passing `pipeline.sh` run whose changelog section is `2026-12-17 (3dcafaf)`, in the order the stages run:

```
PASSED: Branch check (0s)
Total tests: 11 passed, 0 failed.
PASSED: Desired-state check (80s)
PASSED: Third-party image scan (59s)
PASSED: Install (90s)
PASSED: Main (0s)
Pipeline passed (229s).
```

The total is the script tests' line, from the Desired-state check, and the Install stage rolls back a chart that fails (see [Pipeline](#pipeline)). A changelog section is named by the run's date and the tested commit, as this repo has no versions (see [Changelog](#changelog)).

The Cluster dashboard at `localhost:8082`, over the day of that run: memory use by pod, restarts by container, and why each container last stopped:

![Grafana's Cluster dashboard for the calendar-notes namespace, with memory use by pod, restarts by container, and why each container last stopped](docs/images/cluster.png)

## Build-time choices
- Delivery: [Helm](https://helm.sh), through [Helmfile](https://helmfile.readthedocs.io), which lists every chart, its pinned version and its settings in `helmfile.d/`, one file per group of shared services:
  - `10-proxy.yaml`, the proxy
  - `20-observability.yaml.gotmpl`, the observability stack

  The sync agent doesn't manage this stack: it changes about once or twice a month, mostly to renew the scan's allow list or to raise a chart version, so a passed pipeline run installs it directly.
- Tools:
  - kubectl v1.37.2 (client)
  - Helm 3.8 or newer, which can fetch charts kept in OCI registries
  - Helmfile v1
  - [Trivy](https://trivy.dev) for the third-party image scan
  - [yq](https://github.com/mikefarah/yq) v4.55.1, which reads the filled-in charts for the off settings check and the image list
- Cluster: the real stack in the kind cluster built by `calendar-notes-infra`, in the `calendar-notes` namespace, which the web app's desired state in `calendar-notes-gitops` makes. The proxy has its own `traefik` namespace, made by hand with its certificate before the first run; Helm makes it only if it is missing.
- Pipeline: a plain local script in this repo. It has no test stack: a change runs for the first time when it is installed in the real stack.
- Versions: none. A passed run is the record of what's installed: `main` always matches the real stack.
- Metrics: Prometheus, from the official Helm chart.
- Image scanner: Trivy Operator, from Aqua Security's Helm chart.
- Dashboards: Grafana, from the Grafana community's Helm chart, at `localhost:8082` on the local machine only.
- Logs: Loki, from the Grafana community's Helm chart, collected by Fluent Bit from Fluent Bit's Helm chart.
- Proxy: Traefik, from Traefik's Helm chart with its image raised past the chart's own for security fixes, with routes written with [Gateway API](https://gateway-api.sigs.k8s.io) v1.7.0, Kubernetes' current routing standard. The chart no longer ships the Gateway API definitions, so the pipeline applies them, pinned, before the charts.
- Versions running: each chart's version is pinned in `helmfile.d/`. `./scripts/chart-images.sh` lists each chart with its version, and under it each image the chart runs.
- Certificate: one self-signed certificate, made with openssl and trusted by hand on the local machine. No certificate service runs in the cluster.

## Setup
Run these from the root of this repo.

1. Build the cluster with `calendar-notes-infra`, and promote a first release set in `calendar-notes-gitops`, which makes the `calendar-notes` namespace. Follow their READMEs first.
2. Fetch the script tests' bats, kept as git submodules in `scripts/tests/`. Clone with `git clone --recurse-submodules <url>`, or, in an existing copy:
   ```sh
   git submodule update --init
   ```
3. Switch the git hooks on, make a merge on `main` always a merge commit, which they refuse, and name the real cluster's admin login, the kubeconfig file kind wrote when `calendar-notes-infra` built the cluster (see [Starting on a test branch](#starting-on-a-test-branch)):
   ```sh
   git config core.hooksPath .githooks
   git config branch.main.mergeoptions --no-ff
   git config pipeline.kubeconfig <admin-kubeconfig>
   ```
4. Make the https certificate, trust it on the local machine, and store it in the cluster, which makes the `traefik` namespace (see [Proxy](#proxy)).
5. Put the stack in place with a first run: make a test branch from `main` and commit on it (see [Pipeline](#pipeline)). The run installs every chart.

> **Note: moving from the sync agent.** A cluster where the sync agent installed the observability stack from `calendar-notes-gitops`'s `observability/` folder is taken over in place, so the running stack, with its stored logs and numbers, is never removed. Do it once, before the first run, with the admin login. Suspending each item first stops the sync agent from removing what it installed when the item goes:
> ```sh
> flux suspend kustomization calendar-notes-observability
> kubectl -n flux-system patch kustomization calendar-notes-observability --type merge -p '{"spec":{"prune":false}}'
> flux -n calendar-notes suspend helmrelease prometheus trivy-operator grafana loki fluent-bit
> kubectl -n calendar-notes delete helmrelease prometheus trivy-operator grafana loki fluent-bit
> kubectl -n calendar-notes delete ocirepository prometheus
> kubectl -n calendar-notes delete helmrepository aquasecurity grafana-community grafana-community-logs fluent
> ```
> Then apply `calendar-notes-infra`, which removes the `calendar-notes-observability` item, and drop `observability/` from `calendar-notes-gitops`. `helm list -n calendar-notes` should still show the five releases as `deployed`.
>
> The sync agent's Helm controller still owns the releases' fields in the cluster, so Helm 4 refuses to change them until it takes them over. Do that once, by hand, for each release in `helmfile.d/20-observability.yaml.gotmpl`, with the same chart, version and settings file, and `--force-conflicts`. For example:
> ```sh
> helm upgrade grafana grafana-community/grafana --version <version> -n calendar-notes --kube-context kind-calendar-notes -f observability/dashboards-values.yaml --force-conflicts --wait
> ```
> The first run here then upgrades them in place, under the same release names, with no conflicts left. The old settings ConfigMaps (`prometheus-values-<hash>` and the like) are no longer read; delete them with `kubectl -n calendar-notes delete configmap <name>`.

## Pipeline
`./scripts/pipeline.sh` checks a change and installs it in the real stack. It starts on its own on a test branch (see [Starting on a test branch](#starting-on-a-test-branch)), and can also be run by hand, from any folder, with a test branch checked out. The install needs the real cluster's admin login in `PIPELINE_KUBECONFIG`:
```sh
PIPELINE_KUBECONFIG=<admin-kubeconfig> ./scripts/pipeline.sh
```

The Desired-state check also needs [ShellCheck](https://github.com/koalaman/shellcheck#installing) 0.12 and [shfmt](https://github.com/mvdan/sh#shfmt) 3.15, to lint the shell scripts and check their layout (see [SCRIPTS.md](SCRIPTS.md)), and [gitleaks](https://github.com/gitleaks/gitleaks#installing) 8.30, to scan every commit for keys, tokens and passwords.

> **Note: tools not on the PATH.** The pipeline finds these on the PATH. To use copies kept elsewhere, name them in the setting beside each:
>
> - kubectl, in `KUBECTL`
> - helm, in `HELM`
> - helmfile, in `HELMFILE`
> - trivy, in `TRIVY`
> - yq, in `YQ`
> - shellcheck, in `SHELLCHECK`
> - shfmt, in `SHFMT`
> - gitleaks, in `GITLEAKS`
>
> ```sh
> KUBECTL=<tools-dir>/kubectl HELM=<tools-dir>/helm HELMFILE=<tools-dir>/helmfile TRIVY=<tools-dir>/trivy YQ=<tools-dir>/yq SHELLCHECK=<tools-dir>/shellcheck SHFMT=<tools-dir>/shfmt GITLEAKS=<tools-dir>/gitleaks PIPELINE_KUBECONFIG=<admin-kubeconfig> ./scripts/pipeline.sh
> ```

```mermaid
flowchart TD
  change["A finished change, by hand"] --> start(["Commit, merge or rebase on a test/* branch"])
  start --> check{"Branch check"}
  check -- "another run going, other branch, uncommitted file, or main moved past it" --> refused(["Refused: nothing else runs"])
  check -- "ok" --> desired["Desired-state check"]
  desired --> scan["Third-party image scan"]
  scan --> install["Install: dashboard views, Gateway API definitions, then every chart"]
  install --> main["Main: move main forward, delete the test branch"]
  main --> passed(["Passed: the folder is on main"])
  install -- "a chart fails: it is rolled back" --> failed(["Failed: the branch is kept, main stays put"])
  desired & scan -- "fails" --> failed
```

Stages run fastest first, and a failing step stops the run with a `FAILED` line naming the stage and step. Each stage's steps are in the script's own header, and its conventions in [SCRIPTS.md](SCRIPTS.md).

| Stage | What runs | What stops the run |
|---|---|---|
| Branch check | Claims the run's lock, finds yq, and checks the branch, that every file is committed, that `main` has not moved since the branch began, and the commit messages (see [Commit messages](#commit-messages)) | Another run going, yq not found, a commit message without a type, any other branch, an uncommitted or untracked file, or `main` having moved. Bring the branch up to date with `main`, which starts a fresh run |
| Desired-state check | The shell checks, ShellCheck and shfmt (see [SCRIPTS.md](SCRIPTS.md)), a gitleaks scan of every commit for secrets, the script tests, the scan exceptions against the decisions file (see [Scan review](#scan-review)), then the dashboard views and every chart filled in with its settings, and the observability stack with its off settings (see [Turning the stack off and on](#turning-the-stack-off-and-on)). It needs the internet to fetch the charts, but no cluster | A ShellCheck finding, a badly laid out script, ShellCheck or shfmt not found, a commit holding a key, token or password, gitleaks not found, a failing script test, exception files that don't match the decisions file, a view or chart that doesn't build, or a part that doesn't come out at zero pods or with the node rule |
| Third-party image scan | Trivy scans every image the charts run (see [Third-party image scan](#third-party-image-scan)) | A high or critical finding, or an image that can't be fetched or scanned |
| Install | With the admin login: the dashboard views, then the pinned Gateway API definitions, then `helmfile sync` for every chart | A chart that fails or isn't up within 5 minutes, which is rolled back |
| Main | Commits the run's changelog section (see [Changelog](#changelog)), fast-forwards `main` to it, switches the folder to `main` and deletes the test branch | `main` can't be fast-forwarded |

What to know about a run:

- **Uncommitted files are refused,** because the stages install the files on disk, but `main` moves to the commit.
- **A failed install is partial:** the failing chart is rolled back, but charts installed before it in the same run keep their new version.
- **A run turns the stack back on,** as it installs the usual settings.
- **Runs go one at a time,** through a lock in the system's temp folder, which a crashed run's successor clears. It isn't `calendar-notes-gitops`'s lock, so the two pipelines can run at the same time.
- **The output shows only in the terminal that started the run,** ending with `Pipeline passed` or `Pipeline failed or was stopped`.
- **A fault found after a pass is fixed forward,** with a new change, or with `git revert` on a test branch, as there are no versions to roll back to.

Nothing installs the stack on a new or rebuilt cluster until a run does. A rebuilt cluster needs the certificate stored again first (see [Storing the certificate](#storing-the-certificate)). With nothing to change, start one from a test branch with an empty commit:
```sh
git switch -c test/reinstall main
git commit --allow-empty -m "chore: install the stack on a rebuilt cluster"
```

### Starting on a test branch
Git hooks in `.githooks/` start the pipeline on their own whenever a test branch changes: a commit, a merge (fast-forward or not) or a rebase. The command waits for the run and shows its output. A change on any other branch starts nothing. A commit on `main`, including a merge commit, is refused, because `main` only moves when a run passes. Make the test branch from `main`, named `test/<name>`, such as `test/grafana-14.7.0`.

A run started by a hook takes these from this copy's own git config when they are not already set:

- `PIPELINE_KUBECONFIG`
- `KUBECTL`
- `HELM`
- `HELMFILE`
- `TRIVY`
- `YQ`
- `SHELLCHECK`
- `SHFMT`
- `GITLEAKS`

Set them once. They stay in `.git/config`, which is never committed. To check that the hooks are on, `git config --get core.hooksPath` should print `.githooks`.

> **Note: tools not on the PATH.** To use copies kept elsewhere, set them once in git config too:
> ```sh
> git config pipeline.kubectl <tools-dir>/kubectl
> git config pipeline.helm <tools-dir>/helm
> git config pipeline.helmfile <tools-dir>/helmfile
> git config pipeline.trivy <tools-dir>/trivy
> git config pipeline.yq <tools-dir>/yq
> git config pipeline.shellcheck <tools-dir>/shellcheck
> git config pipeline.shfmt <tools-dir>/shfmt
> git config pipeline.gitleaks <tools-dir>/gitleaks
> ```

### Script tests
`./scripts/script-tests.sh` tests these scripts themselves:

- `pipeline.sh`
- `scan-review.sh`
- `exceptions.sh`
- `chart-images.sh`

It runs with no cluster, Helm or Trivy, but it needs yq, which reads the sample charts. `./scripts/script-tests.sh --formatter tap` lists every test. The Desired-state check runs them first, so a failing script test stops the run. Without the bats submodules, a run by hand skips them with a warning and passes, but a pipeline run fails, naming how to fetch them. The tests follow [TESTS.md](TESTS.md).

The tests in these files run each whole script in a throwaway platform repo, and what each one checks is in its name:

- `scripts/tests/pipeline-run.bats`
- `scripts/tests/scan-review.bats`
- `scripts/tests/exceptions.bats`
- `scripts/tests/chart-images.bats`

These mocks from `scripts/tests/fakes/` record each call and pass, or fail when a test asks them to, and the real yq reads what they print:

- `kubectl`
- `helm`
- `helmfile`
- `trivy`
- `git-cliff`

The throwaway repo's `scripts/script-tests.sh` is a mock too, so a test run never starts the script tests inside itself.

The mocks come first on each test's own `PATH` only, so a test never reaches the real tools or cluster. Bats, `bats-support` and `bats-assert` are pinned git submodules in `scripts/tests/bats/` and `scripts/tests/test_helper/`. To move to a newer bats, check out its new tag in the submodule and commit the change.

#### Bats submodules installation
The submodules were added once, with these commands from the repo root. A fresh clone doesn't need them: `git clone --recurse-submodules` or `git submodule update --init` fetches them.
```sh
git submodule add https://github.com/bats-core/bats-core.git scripts/tests/bats
git submodule add https://github.com/bats-core/bats-support.git scripts/tests/test_helper/bats-support
git submodule add https://github.com/bats-core/bats-assert.git scripts/tests/test_helper/bats-assert
```
Each one is then pinned to a release tag, by checking out the tag in the submodule and committing the change.

### Third-party image scan
Every image the charts run is listed from the charts as Helmfile fills them in, with the same settings files the install uses. Only the parts the settings switch on are listed. A chart or image added later is picked up on its own. The web app's images, and the log reader beside it, are scanned by `calendar-notes-gitops`'s own pipeline, and the sync agent's and the cluster's own images by the image scanner in the cluster (see [Image scanner](#image-scanner)).

Each image is scanned once, for high and critical findings, whether or not a fix exists. The run stops on any such finding, after every image has been scanned, so one run shows all of them. Unknown, low and medium findings are not shown, so the output holds only what needs action; the image scanner in the cluster records them for running images. An image that can't be fetched or scanned stops the run too. The first scan downloads Trivy's list of known problems, so it takes longer.

A reviewed high or critical finding with no fixed image yet can be let through in one of two ways, depending on whether its risky code runs here. Both files are written from the scan review's decisions file by `./scripts/exceptions.sh` (see [Scan review](#scan-review)), so they aren't edited by hand.

**Not affected:** the risky code never runs here, such as an SSH flaw in a program that runs no SSH server. These are statements in `vex.openvex.json`, an [OpenVEX](https://openvex.dev) document, with these fields:

- the status `not_affected`
- a standard justification such as `vulnerable_code_not_in_execute_path`
- the reason in `impact_statement`

Each statement names the image as its product and the vulnerable package, at its exact version, as a subcomponent. So it only covers that image, and it stops matching by itself when the package version changes, which brings the finding back for a fresh review. It has no end date:
```json
{
  "vulnerability": { "name": "CVE-2026-12345" },
  "products": [
    {
      "@id": "pkg:oci/prometheus?repository_url=quay.io/prometheus/prometheus",
      "subcomponents": [{ "@id": "pkg:golang/golang.org/x/net@v0.61.0" }]
    }
  ],
  "status": "not_affected",
  "justification": "vulnerable_code_not_in_execute_path",
  "impact_statement": "Only reachable through a feature this program does not use."
}
```

A statement that doesn't match leaves the finding in place, so a mistake shows up as a stopped run.

**Accepted for now:** the risky code does run here, but the risk is accepted until a fixed image exists. These go on the allow list, `.trivyignore.yaml`. Each entry names:

- the finding's ID
- why it is accepted
- where it was found:
  - for a program's own libraries, the file in the image, under `paths` (the first column of Trivy's findings, such as `bin/prometheus`)
  - for a system package, the package and its exact version, under `purls` (such as `pkg:deb/debian/libzstd1@1.5.7%2Bdfsg-1`)
- the date its skip ends

The same ID in another file still stops the run, and after the end date the finding stops the run again:
```yaml
vulnerabilities:
  - id: CVE-2026-12345
    statement: Reachable only from inside the cluster. No fixed release yet.
    paths:
      - bin/prometheus
    expired_at: 2026-12-31
```

Before an allow list entry ends, check whether a newer image or chart version has the fix. If one does, update to it, and the next scan review drops the entry. If not, review the finding again and move its date in the decisions file.

References: https://trivy.dev/latest/docs/supply-chain/vex/file/ and https://trivy.dev/latest/docs/configuration/filtering/

### Scan review
A scan review decides on every high and critical finding again, at least before the first accepted one's end date. It needs the same tools as the scan, but no cluster:
```sh
./scripts/scan-review.sh
```
It scans the same images as the pipeline, with no allow list or VEX file, so nothing is hidden, and updates the decisions file, `security/exceptions.yaml`, which is committed. It holds one entry per finding, grouped by image with the chart that brings it in, with:

- its title
- its description
- its packages
- its files
- its severity
- its fixed versions

On each run:

- a new finding comes in as `undecided`
- a decided one keeps its decision until its packages or files change, when it is `undecided` again with its reason kept and its earlier action in `previous_action`
- a finding that is gone is dropped

Its head comment explains each field and action.

The run prints what it added, reopened and dropped, and how many entries are kept and still undecided. For each undecided entry, fill in:

- its impact
- its risk
- its action
- its reason

Then write the exception files from the decisions file, and commit all three:
```sh
./scripts/exceptions.sh
```
Only two actions write an exception:

- `not-affected`, a VEX statement
- `accept`, an allow list entry

The others leave the finding to stop the run until its fix lands. The Desired-state check runs `./scripts/exceptions.sh --check`, which stops the run, showing the differences, when the exception files don't match the decisions file. Each script's header says the rest.

### Troubleshooting: Pipeline failure due to a scan finding
A run that stops at "Scan the images, high and critical findings" names each finding with its image and package. If a newer image or chart version has the fix, update to it. Otherwise, let the finding through with a decision in `security/exceptions.yaml`, not by editing `.trivyignore.yaml` or `vex.openvex.json`, which the Desired-state check refuses:
1. Run `./scripts/scan-review.sh`, which adds the finding as an `undecided` entry with its packages and files filled in. To scan only the one image, copy an existing entry instead, and take its package IDs from `trivy image --format json <image>` (each finding's `PkgIdentifier.PURL`, without the part from `?`).
2. Fill in its impact, risk, action and reason, with a justification for `not-affected` or an end date for `accept`.
3. Run `./scripts/exceptions.sh`, then commit the decisions file and both exception files.

### Troubleshooting: Pipeline failure due to config drift
Config drift is a chart setting changed in the cluster by hand, such as a memory cap set with `kubectl set resources`. Helm applies its settings server-side, so it stops on any setting another tool owns with a different value: the run fails at "Install the charts" with a conflict naming the field and its owner, such as `kubectl-set`, and Helm's rollback stops on the same conflict. Running the pipeline again doesn't help, and neither does clearing the object's managed fields, because the cluster hands them to `before-first-apply`, which still conflicts.

To put the chart's settings back, take the fields over for the release that holds the changed object, from a folder on `main`:
```sh
helmfile --kube-context kind-calendar-notes --selector name=<release> sync --args=--force-conflicts
```
`<release>` is a release name in `helmfile.d/20-observability.yaml.gotmpl`, such as `prometheus`, which includes kube-state-metrics. This installs straight into the real stack and goes around the pipeline's checks, so use it only to clear the conflict; the next pipeline run then passes as usual. Setting the field back by hand to the value the chart applies also clears the conflict. To avoid drift, change chart settings only in the settings files, through a pipeline run.

## Commit messages

Every commit message follows [Conventional Commits](https://www.conventionalcommits.org/): a type, then `: ` and a short summary, such as `feat: add the week view`. A scope in brackets and a `!` for a breaking change are optional, such as `fix(form): keep the date on edit` or `feat!: drop the old storage`. Only the first line is checked; the body below it is free.

| Type | Use it for | Changelog heading |
|---|---|---|
| `fix(security)` | A security fix | Security |
| `feat` | A new feature | Added |
| `fix` | A bug fix | Fixed |
| `refactor`, `perf` | A code change that adds no feature and fixes no bug, or one that makes it faster | Changed |
| `docs`, `test`, `ci`, `chore`, `build`, `style`, `revert` | Docs, tests, the pipeline and other upkeep | Other |

`scripts/commit-message.sh` holds the rule. The `commit-msg` hook refuses a message without a type as you commit, and the pipeline's branch check refuses a test branch holding one, which also catches commits made with the hooks off. Git's own merge messages, which start with `Merge `, are let through. To check a branch before its run: `./scripts/commit-message.sh --range main..HEAD`.

### Changelog

`CHANGELOG.md` gets a section for each passed run, named by its date and the tested commit, such as `2026-12-06 (abc1234)`, newest first, as this repo has no versions. [git-cliff](https://git-cliff.org/) builds it from the commit messages since the last changelog commit, grouped under the headings above, as `cliff.toml` sets out. The pipeline commits it with the hooks off, so it starts no run, and `main` moves forward to that commit. A failed run adds no section.

The pipeline needs git-cliff 2.14 or later. Download it from its [releases page](https://github.com/orhun/git-cliff/releases) and point this copy at it once; the setting stays in `.git/config`, which is never committed:
```sh
git config pipeline.gitCliff <tools-dir>/git-cliff
```
A run started by a hook takes `CLIFF` from that setting (see [Starting on a test branch](#starting-on-a-test-branch)). Without either, the pipeline uses the git-cliff on the PATH.

## Proxy

Traefik sits in front of the web app and handles https for every stack. It is installed by this repo's pipeline, like the observability stack, but from its own file, `helmfile.d/10-proxy.yaml`, in its own `traefik` namespace, so switching the observability stack off leaves it running.

- **Routes:** Traefik reads routes written with Gateway API. This repo installs the Gateway API definitions and one shared Gateway, `traefik-gateway`, and `calendar-notes-gitops` gives each stack its own route to it. Each stack has its own https listener on the Gateway, which takes routes only from that stack's namespace:
  - `websecure-live`, from `calendar-notes`
  - `websecure-test`, from `calendar-notes-test`
- **Addresses:** the real app on node port 30080 (`websecure-live`) and the test stack on node port 30081 (`websecure-test`), which the cluster that `calendar-notes-infra` builds maps to `https://localhost:8080` and `https://localhost:8081`. Plain http stays inside the cluster. The real app's address must never change: browser data is tied to it.
- **Certificate:** one self-signed certificate covers `localhost` and the pipelines' test address, `calendar-notes-control-plane`, for one year. It is trusted by hand on the local machine, and stored in the cluster as the `calendar-notes-tls` secret in the `traefik` namespace, before the first run and again after each cluster rebuild. Its private key never goes into a repo. Without the secret, the Gateway has no certificate and serves nothing.

> **Note: moving from the plain http address.** Older setups served the real app at `http://localhost:8080`, from node port 30080 on the web service itself. A run here can take that port only after `calendar-notes-gitops` has promoted the release set that frees it, so follow the move in its README, which also carries the app's events across.

### Making the certificate

Keep the certificate and its key in a folder outside every repo, `<cert-dir>`. The steps need a Unix shell and openssl: macOS and Linux have both. On Windows, run them in Git Bash, which comes with Git for Windows and includes openssl, or in WSL, the same shells the pipeline needs there.

1. Write the certificate's settings: its two names, and that it is a website certificate for https only, not an authority that could sign others. Every system accepts these settings, and some, such as macOS, refuse a self-signed certificate without the last two:
   ```sh
   cat > <cert-dir>/calendar-notes.cnf <<'CNF'
   [req]
   distinguished_name = dn
   x509_extensions = ext
   prompt = no
   [dn]
   CN = localhost
   [ext]
   basicConstraints = critical, CA:FALSE
   keyUsage = critical, digitalSignature, keyEncipherment
   extendedKeyUsage = serverAuth
   subjectAltName = DNS:localhost, DNS:calendar-notes-control-plane
   CNF
   ```
2. Make the key and the certificate, valid for 365 days, and make the key readable by its owner only:
   ```sh
   openssl req -x509 -newkey rsa:2048 -nodes -days 365 -config <cert-dir>/calendar-notes.cnf -keyout <cert-dir>/calendar-notes.key -out <cert-dir>/calendar-notes.crt
   chmod 600 <cert-dir>/calendar-notes.key
   ```
3. Check its names and end date:
   ```sh
   openssl x509 -in <cert-dir>/calendar-notes.crt -noout -enddate -text | grep -E 'notAfter=|DNS:'
   ```

### Trusting the certificate

Add the certificate to the local machine's trust store, so browsers open the app with no warning. Firefox keeps its own list: import the certificate there under Settings, Privacy & Security, Certificates.

- **macOS**, in the System keychain, trusted for websites:
  ```sh
  sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain <cert-dir>/calendar-notes.crt
  ```
- **Windows**, in the Trusted Root store, from a terminal run as administrator. Git Bash takes the path as below, and Command Prompt or PowerShell take it with backslashes. With WSL, copy the certificate to a Windows folder and run this in Windows, as browsers on Windows don't read the store inside WSL:
  ```sh
  certutil -addstore -f Root <cert-dir>/calendar-notes.crt
  ```
- **Linux**, in the shared browser store that Chrome reads, with `certutil` from the NSS tools package:
  ```sh
  certutil -d sql:$HOME/.pki/nssdb -A -t "P,," -n calendar-notes -i <cert-dir>/calendar-notes.crt
  ```

### Storing the certificate

Before the first run, and again on a rebuilt cluster, make the `traefik` namespace and store the certificate and key in it as the `calendar-notes-tls` secret, with the admin login. Both commands also work when the namespace or secret already exists, and the second replaces the secret:

```sh
kubectl --kubeconfig <admin-kubeconfig> --context kind-calendar-notes create namespace traefik --dry-run=client -o yaml | kubectl --kubeconfig <admin-kubeconfig> --context kind-calendar-notes apply -f -
kubectl --kubeconfig <admin-kubeconfig> --context kind-calendar-notes -n traefik create secret tls calendar-notes-tls --cert <cert-dir>/calendar-notes.crt --key <cert-dir>/calendar-notes.key --dry-run=client -o yaml | kubectl --kubeconfig <admin-kubeconfig> --context kind-calendar-notes apply -f -
```

Once a run has installed Traefik, the Gateway picks the secret up within seconds, and a replaced secret too. To check, `PROGRAMMED` should say `True`, and `https://localhost:8080` and `https://localhost:8081` should open with no certificate warning:

```sh
kubectl --kubeconfig <admin-kubeconfig> --context kind-calendar-notes -n traefik get gateway traefik-gateway
```

### Renewing the certificate

The certificate ends a year after it was made. Before then:

1. Remove the old certificate from the trust store. On macOS, by its fingerprint, before the file is replaced:
   ```sh
   sudo security delete-certificate -Z "$(openssl x509 -in <cert-dir>/calendar-notes.crt -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)" /Library/Keychains/System.keychain
   ```
   On the other systems:

   - Windows, `certutil -delstore Root localhost`, in a terminal run as administrator, in Windows itself with WSL
   - Linux, `certutil -d sql:$HOME/.pki/nssdb -D -n calendar-notes`
2. [Make a new one](#making-the-certificate), [trust it](#trusting-the-certificate), and [store it again](#storing-the-certificate), which replaces the secret.

If the key ever leaks, do the same at once: a leaked key can fake only the names in the certificate, and only to a machine that trusts it.

## Observability
What runs beside the web app to watch it, in the real stack only:

- the metrics collector
- the log store with its collector
- the image scanner
- the dashboards

They are five Helm charts, listed in `helmfile.d/20-observability.yaml.gotmpl`, with their settings and the dashboard views in `observability/`. The [pipeline](#pipeline) installs them, and the sync agent never touches them. Each chart is pinned to one exact version in that file, which also pins its images; to update one, raise its release's `version` there. The web app itself runs in the browser and sends nothing out, so what happens after the page loads shows only in the browser's own developer tools.

### Metrics
The metrics collector is Prometheus. It gathers numbers over time from the cluster, the sync agent and the web server. It runs in the real stack only, so the test stack stays small and fast.

- Its settings are in `observability/metrics-values.yaml`. Only the Prometheus server and kube-state-metrics run.
- It keeps 3 days of numbers on a 2 GiB disk in the cluster. Rebuilding the cluster loses them.
- The cluster's memory use and restarts, and the sync agent's sync results and times, come from the chart's default scrape jobs and kube-state-metrics, following Flux's monitoring guide.
- The web server's requests, errors and response times come from the web pod's log reader, which is part of the web app in `calendar-notes-gitops`. The pod's `prometheus.io/scrape` annotations let the default `kubernetes-pods` job collect them, and the log reader's field names must match the `event` format in the web repo's `nginx.conf`.
- It has no address outside the cluster.

A mistake in its settings that Helm can't catch shows up after the install, and is fixed with a new change, not a rollback.

#### Check the metrics collector
See whether the pipeline installed it:
```sh
helm list -n calendar-notes
```

`deployed` under `STATUS` for `prometheus` means it is installed.

Open it by hand. This links `localhost:9090` to it until you stop the command:
```sh
kubectl -n calendar-notes port-forward svc/prometheus-server 9090:80
```

Then open `localhost:9090` and go to Status, then Target health. The `prometheus` target should show `UP`.

Reference: https://helm.sh/docs/helm/helm_list/

#### Check the cluster's health
With the collector open as above, go to Query and run these.

Memory use of each pod in `calendar-notes`, in bytes:
```
sum by (pod) (container_memory_working_set_bytes{namespace="calendar-notes", container!=""})
```

Restarts of each container in `calendar-notes`:
```
kube_pod_container_status_restarts_total{namespace="calendar-notes"}
```

Why each container last stopped, such as `OOMKilled` (it ran out of memory) or `Error`:
```
kube_pod_container_status_last_terminated_reason{namespace="calendar-notes"} == 1
```

A restart count belongs to one pod. A new release starts new pods, whose counts start at zero, so it does not raise the count.

To see a restart counted, stop the web app inside its pod. Kubernetes starts it again in the same pod, and its count goes up by one within a minute:
```sh
kubectl -n calendar-notes exec deploy/calendar-notes-web -c web -- kill 1
```

Deleting the pod does not count as a restart, because it is replaced by a new pod.

Reference: https://github.com/kubernetes/kube-state-metrics/blob/main/docs/metrics/workload/pod-metrics.md

#### Check the sync agent
With the collector open as above, go to Query and run these.

The state of each Flux item. `ready` is `True` when its last sync worked, `False` when it failed and `Unknown` while it runs. `revision` is what it last applied:
```
gotk_resource_info
```

How long syncs take, in seconds, on average over the last 10 minutes, for each item:
```
sum by (kind, name) (rate(gotk_reconcile_duration_seconds_sum[10m])) / sum by (kind, name) (rate(gotk_reconcile_duration_seconds_count[10m]))
```

After a promotion of a release set in `calendar-notes-gitops`, the `calendar-notes-prod` Kustomization's `revision` changes to the new commit, and its `ready` stays `True`.

To see a failed sync, add a throwaway Kustomization that reads a folder missing from the promoted desired state. The real stack keeps syncing:
```sh
kubectl -n flux-system apply -f - <<'EOF'
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: failure-check
spec:
  interval: 1m
  prune: false
  path: ./missing
  sourceRef:
    kind: GitRepository
    name: calendar-notes-gitops
EOF
```

Within two minutes, `gotk_resource_info{name="failure-check"}` shows `ready="False"`. Then delete it:
```sh
kubectl -n flux-system delete kustomization failure-check
```

Reference: https://fluxcd.io/flux/monitoring/metrics/

#### Check the web server's numbers
Link `localhost:4040` to the log reader until you stop the command:
```sh
kubectl -n calendar-notes port-forward deploy/calendar-notes-web 4040:4040
```

Then open `localhost:4040/metrics`. It shows:

- `nginx_http_requests_total`: requests, counted by method and status code. Errors are the `4xx` and `5xx` counts.
- `nginx_http_response_time_seconds`: response times, grouped into time ranges.

A line that is not a valid event is dropped, so if requests stop showing up while the app is in use, the formats in `nginx.conf` (in `calendar-notes-web`) and `prod/log-reader.yaml` (in `calendar-notes-gitops`) no longer match. The numbers appear only after the first request since the log reader started.

The health check's requests are left out by nginx, so with no visitors the counts stay still.

`https://localhost:8080/metrics` shows the app's own page, not these numbers: the web service only opens port 80.

With the collector open as in [Check the metrics collector](#check-the-metrics-collector), go to Status, then Target health. Under `kubernetes-pods`, the web pod's port 4040 should show `UP`. Then go to Query and run these.

Requests per second over the last 5 minutes, for each status code:
```
sum by (status) (rate(nginx_http_requests_total[5m]))
```

Errors, the `4xx` and `5xx` requests, as a share of all requests over the last 5 minutes:
```
sum(rate(nginx_http_requests_total{status=~"4..|5.."}[5m])) / sum(rate(nginx_http_requests_total[5m]))
```

Response time in seconds that 95% of requests stay under, over the last 5 minutes:
```
histogram_quantile(0.95, sum by (le) (rate(nginx_http_response_time_seconds_bucket[5m])))
```

A made-up page address gets the app, not an error, so a page reload always works. To see an error counted, ask for a missing built file, which gets a `404`:
```sh
curl -s --cacert <cert-dir>/calendar-notes.crt -o /dev/null -w '%{http_code}\n' https://localhost:8080/assets/missing.js
```

Within a minute, `nginx_http_requests_total{status="404"}` goes up by one.

Reference: https://docs.fluentbit.io/manual/data-pipeline/filters/log_to_metrics

### Logs
The log store is [Loki](https://grafana.com/oss/loki/), and the log collector is [Fluent Bit](https://fluentbit.io). One collector runs on each node, reads what every container in the cluster writes, and sends it to the log store:

- the web server
- the observability stack
- the sync agent
- the cluster's own parts

The pipelines' output is not sent there; it stays with each run. They run in the real stack only.

- Their settings are in `observability/logs-values.yaml` and `observability/log-collector-values.yaml`.
- Entries older than 3 days are removed, on a 2 GiB disk in the cluster. Loki has no size limit of its own, so if the disk ever fills, it stops taking new entries until old ones are removed. Rebuilding the cluster loses the entries.
- Each entry is labelled with where it came from: `namespace`, `pod` and `container`.
- The collector uses the same Fluent Bit image as the web server's log reader in `calendar-notes-gitops`, so both share one version and one set of reviewed scan findings. To update it, raise the `fluent-bit` release's `version` and the image `tag` in `observability/log-collector-values.yaml`, keeping the tag the same as `prod/log-reader-patch.yaml` in `calendar-notes-gitops`.
- Grafana's Loki plugin is switched on, so its known finding is on the pipeline's allow list (`.trivyignore.yaml`), not a "not affected" statement.

#### Check the logs
See whether the pipeline installed them:
```sh
helm list -n calendar-notes
```

`deployed` under `STATUS` for `loki` and `fluent-bit` means both are installed.

Searching is for the admin: viewers see logs on dashboard views. Sign in as `admin` (see [Check the dashboards](#check-the-dashboards)), go to Explore, and pick `Loki` as the data source. Then search, for example:

```
{namespace="calendar-notes", container="web"}
```

shows the web server's lines, and

```
{namespace="flux-system"}
```

shows only the sync agent's. Each line shows its `namespace`, `pod` and `container` labels.

The web server writes each request as a JSON event, so its fields can be searched. For example,

```
{namespace="calendar-notes", container="web"} | json | status="404"
```

shows only the requests that got a 404. The other fields are:

- `time`
- `method`
- `path`
- `bytes`
- `request_time`

Reference: https://grafana.com/docs/loki/latest/operations/storage/retention/

### Image scanner
The image scanner is [Trivy Operator](https://aquasecurity.github.io/trivy-operator/). It keeps checking every image running in the cluster for known security problems:

- the app's
- the metrics stack's
- its own
- the sync agent's
- the cluster's system parts

It catches problems found after an image passed the pipeline's scan, without waiting for a new run. Its findings stop nothing: they are read by hand. It runs in the real stack only.

- Its settings are in `observability/scanner-values.yaml`. Only image scanning is on.
- Each scan job reads the image's root folder on the node (Trivy's `rootfs` mode), as the web image's `localhost:5001` address only works for the node, not from inside a pod. `rootfs` mode also reads compiled programs, as the pipeline's scan does, and needs Trivy to run as root in the scan jobs.
- One scan job runs at a time, and each image is scanned again after 24 hours.
- The settings raise the chart's Trivy to a newer version for security fixes. When the chart version is raised, check whether the chart's own Trivy is newer, and drop the override if so.
- It reports each image's findings as a VulnerabilityReport, and Prometheus gathers the counts.
- It shows every finding, including those on the pipeline's allow list and in its VEX file, because those only decide what stops a pipeline run.
- Some ratings show as UNKNOWN although Trivy rates them, such as HIGH, when Trivy takes the rating from another vendor (upstream issues https://github.com/aquasecurity/trivy-operator/issues/3022 and https://github.com/aquasecurity/trivy-operator/issues/3147). Read UNKNOWN as "check its rating with the pipeline's scan or `trivy image`" until a fixed release is out.

Helm creates the chart's own item types, such as VulnerabilityReport, on its first install, but never updates them. If a new chart version's release notes change them, apply them from the chart's `crds/` folder before the run, with the admin login:
```sh
helm pull aquasecurity/trivy-operator --version <version> --untar --untardir <scratch-dir>
kubectl --context kind-calendar-notes apply --server-side -f <scratch-dir>/trivy-operator/crds/
```

#### Check the image scanner
See whether the pipeline installed it:
```sh
helm list -n calendar-notes
```

`deployed` under `STATUS` for `trivy-operator` means it is installed.

List the findings report of every running image. The first round of scans takes a few minutes, one image at a time:
```sh
kubectl get vulnerabilityreports --all-namespaces --output wide
```

Each row is one container's image, with its counts of critical, high, medium and low findings. The sync agent's images are in `flux-system`, and the cluster's own parts are in `kube-system` and `local-path-storage`.

With the collector open as in [Check the metrics collector](#check-the-metrics-collector), go to Query and run this. It shows the findings per image and severity:
```
sum by (namespace, image_repository, image_tag, severity) (trivy_image_vulnerabilities)
```

Reference: https://aquasecurity.github.io/trivy-operator/latest/

### Dashboards
The dashboards are [Grafana](https://grafana.com/oss/grafana/). They show the metrics collector's numbers at `localhost:8082`, which only the local machine can reach. They run in the real stack only.

- Its settings are in `observability/dashboards-values.yaml`, including its two data sources, the metrics collector and the log store, with the fixed uids `prometheus` and `loki` that the views use.
- No login: visitors see the dashboards as viewers, who can't change anything. The admin's password is in the `grafana` secret (see [Check the dashboards](#check-the-dashboards)).
- Four views, in the Calendar Notes folder, each one JSON file in `observability/dashboards/`:
  - Web server
  - Sync agent
  - Cluster
  - Image findings
- No disk: everything Grafana shows comes from the repo's files, so a restart brings it all back, and changes made in the browser are lost.
- To add a view, add its JSON file to `observability/dashboards/` and to the `grafana-dashboards` list in `observability/kustomization.yaml`. Give it a fixed `uid`, and name its data source by uid. A view can be built in the browser as the admin, then saved with Export, Export as JSON.
- Grafana's bundled data source plugins that aren't used here are never loaded (`disable_plugins`), and their known findings are "not affected" statements in `vex.openvex.json`. To use one, remove it from `disable_plugins` and remove its statements, so the pipeline's scan checks it again.
- Its memory cap, 512 MiB, is Grafana's own minimum. With less, it starts too slowly to pass its liveness check, and the cluster keeps restarting it.

#### Check the dashboards
See whether the pipeline installed it:
```sh
helm list -n calendar-notes
```

`deployed` under `STATUS` for `grafana` means it is installed.

Open `localhost:8082` in a browser. The home page opens with no login.

Viewers can't see the data source settings, so check the link to the collector as the admin. The chart makes a random admin password and keeps it in the `grafana` secret:
```sh
kubectl -n calendar-notes get secret grafana -o jsonpath='{.data.admin-password}' | base64 -d
```

Sign in as `admin` with it, go to Connections, Data sources, open `Prometheus`, and select Test. A success message means the dashboards can read the collector's numbers.

Still signed in, go to Connections, Add new connection, and search for MySQL or Tempo. None of the seven disabled plugins should be offered.

Go to Dashboards, then the Calendar Notes folder. It holds the four views:

- Web server
- Sync agent
- Cluster
- Image findings

To see that they come back by themselves, restart Grafana, wait until its pod is ready, and open them again:
```sh
kubectl -n calendar-notes rollout restart deployment grafana
kubectl -n calendar-notes rollout status deployment grafana
```

Reference: https://grafana.com/docs/grafana/latest/setup-grafana/configure-access/configure-authentication/grafana/#anonymous-authentication

### Turning the stack off and on
The observability stack takes about half the cluster's memory. When it isn't needed, Helmfile turns it off with its off settings, and later back on with its usual ones, with the same admin login as the pipeline. Both commands run only the observability stack's file, from the root of this repo on `main`:
```sh
KUBECONFIG=<admin-kubeconfig> helmfile --file helmfile.d/20-observability.yaml.gotmpl --environment off sync
KUBECONFIG=<admin-kubeconfig> helmfile --file helmfile.d/20-observability.yaml.gotmpl sync
```
With a Helm that is not on the PATH, add `--helm-binary <tools-dir>/helm` after `helmfile`. With no internet, add `--skip-deps` after `sync`, so Helm uses the charts it fetched before.

- Off adds each chart's off settings from `observability/off/`: the metrics collector (with kube-state-metrics), the image scanner (with its scan server) and the dashboards go to zero pods. The log store's chart ignores a pod count of zero, and the log collector runs one pod per node, so both get a node rule that no node matches (`calendar-notes/stack: off`). The log store's pod then waits as Pending, using no memory, and the log collector's pod goes away. Off takes a few seconds.
- On installs the usual settings again, and waits until every pod is up, about a minute.
- Nothing is uninstalled, so the stored numbers and logs stay on their disks and show again once the stack is back. The web app and its own log reader, in `calendar-notes-gitops`, and the proxy, in its own file, keep running.
- While the stack is off, there are no dashboards at `localhost:8082`, no new numbers or logs are collected, and no new images are scanned. What happened while it was off is not recorded.
- A pipeline run installs the usual settings, so it turns the stack back on. Run the off command again afterwards to keep it off.
- A chart upgrade can quietly stop an off setting from working, as Helm ignores a setting name a chart doesn't know. The pipeline catches it: it fills in the charts with the off settings, and fails the run, naming each part, unless every part comes out at zero pods or with the node rule. Fix that chart's file in `observability/off/`.

To check, list the stack's pods. Off leaves only the web app's own, and the log store's Pending pod:
```sh
kubectl -n calendar-notes get pods
```

## License

MIT, see [LICENSE](LICENSE).
