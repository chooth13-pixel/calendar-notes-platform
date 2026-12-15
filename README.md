# calendar-notes-platform

The shared services that run in the cluster for everything, not for one app: the observability stack, and the proxy, which handles https for every stack. It holds their Helm charts, their settings and the dashboard views, and its own pipeline, which checks a change and installs it in the real stack.

What the web app runs is in `calendar-notes-gitops`, and how the cluster is built is in `calendar-notes-infra`.

## Contents
- [Build-time choices](#build-time-choices)
- [Setup](#setup)
- [Pipeline](#pipeline)
  - [Starting on a test branch](#starting-on-a-test-branch)
  - [Script tests](#script-tests)
  - [Third-party image scan](#third-party-image-scan)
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

## Build-time choices
- Delivery: [Helm](https://helm.sh), through [Helmfile](https://helmfile.readthedocs.io), which lists every chart, its pinned version and its settings in `helmfile.d/`, one file per group of shared services: `10-proxy.yaml`, the proxy, and `20-observability.yaml.gotmpl`, the observability stack. The sync agent doesn't manage this stack: it changes about once or twice a month, mostly to renew the scan's allow list or to raise a chart version, so a passed pipeline run installs it directly.
- Tools: kubectl v1.37.2 (client), Helm 3.8 or newer, which can fetch charts kept in OCI registries, Helmfile v1, [Trivy](https://trivy.dev) for the third-party image scan, and [yq](https://github.com/mikefarah/yq) v4.55.1, which reads the filled-in charts for the off settings check and the image list.
- Cluster: the real stack in the kind cluster built by `calendar-notes-infra`, in the `calendar-notes` namespace, which the web app's desired state in `calendar-notes-gitops` makes. The proxy has its own `traefik` namespace, made by hand with its certificate before the first run; Helm makes it only if it is missing.
- Pipeline: a plain local script in this repo. It has no test stack: a change runs for the first time when it is installed in the real stack.
- Versions: none. A passed run is the record of what's installed: `main` always matches the real stack.
- Metrics: Prometheus, from the official Helm chart 29.49.0 (Prometheus v3.16.0).
- Image scanner: Trivy Operator v0.37.0, from Aqua Security's Helm chart 0.39.0.
- Dashboards: Grafana 13.4.0, from the Grafana community's Helm chart 14.9.0, at `localhost:8082` on the local machine only.
- Logs: Loki 3.7.10, from the Grafana community's Helm chart 21.6.0, collected by Fluent Bit 5.2.1 from Fluent Bit's Helm chart 0.58.3.
- Proxy: Traefik v3.8.2, from Traefik's Helm chart 43.2.0 with its image raised from v3.8.1 for security fixes, with routes written with [Gateway API](https://gateway-api.sigs.k8s.io) v1.7.0, Kubernetes' current routing standard. The chart no longer ships the Gateway API definitions, so the pipeline applies them, pinned, before the charts.
- Certificate: one self-signed certificate, made with openssl and trusted by hand on the local machine. No certificate service runs in the cluster.

## Setup
Run these from the root of this repo.

1. Build the cluster with `calendar-notes-infra`, and promote a first release set in `calendar-notes-gitops`, which makes the `calendar-notes` namespace. Follow their READMEs first.
2. Fetch the script tests' bats, kept as git submodules in `scripts/tests/`. Clone with `git clone --recurse-submodules <url>`, or, in an existing copy:
   ```sh
   git submodule update --init
   ```
3. Switch the git hooks on, and name the real cluster's admin login, the kubeconfig file kind wrote when `calendar-notes-infra` built the cluster (see Starting on a test branch):
   ```sh
   git config core.hooksPath .githooks
   git config pipeline.kubeconfig <admin-kubeconfig>
   ```
4. Make the https certificate, trust it on the local machine, and store it in the cluster, which makes the `traefik` namespace (see Proxy).
5. Put the stack in place with a first run: make a test branch from `main` and commit on it (see Pipeline). The run installs every chart.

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
`pipeline.sh` is this repo's pipeline. It starts on its own on a test branch (see Starting on a test branch below), and can also be run by hand, from any folder, with a test branch checked out. The install needs the real cluster's admin login in `PIPELINE_KUBECONFIG`:
```sh
PIPELINE_KUBECONFIG=<admin-kubeconfig> ./scripts/pipeline.sh
```

> **Note: tools not on the PATH.** The pipeline finds kubectl, helm, helmfile, trivy and yq on the PATH. To use copies kept elsewhere, name them in `KUBECTL`, `HELM`, `HELMFILE`, `TRIVY` and `YQ`:
> ```sh
> KUBECTL=<tools-dir>/kubectl HELM=<tools-dir>/helm HELMFILE=<tools-dir>/helmfile TRIVY=<tools-dir>/trivy YQ=<tools-dir>/yq PIPELINE_KUBECONFIG=<admin-kubeconfig> ./scripts/pipeline.sh
> ```

Its script conventions are in [SCRIPTS.md](SCRIPTS.md).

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

Stages run fastest first, and a failing step stops the run with a `FAILED` line naming the stage and step. It has five stages:

- **Branch check:** the run claims the lock (see below), finds yq, and is on a test branch, everything is committed, `main` has not moved past it, and every commit on the branch has a typed message (see Commit messages). Any other branch is refused. Uncommitted or untracked files are refused too, because the stages install the files on disk but `main` moves to the commit. If `main` has moved since the branch began, bring the branch up to date with `main` and run again.
- **Desired-state check:** the script tests pass (see Script tests below); then the dashboard views in `observability/` build with Kustomize, and every chart in `helmfile.d/` fills in with its settings file. The observability stack is then filled in with its off settings too, and yq checks that every part comes out at zero pods or with the node rule that parks it (see Turning the stack off and on). It needs the internet to fetch the charts, but no cluster.
- **Third-party image scan:** every image the charts run is scanned with Trivy for known security problems. See Third-party image scan below.
- **Install:** with the admin login, the dashboard views are applied first, because Grafana reads them at start-up, then the Gateway API definitions the proxy needs, pinned in `pipeline.sh`, then `helmfile sync` installs or upgrades each chart in turn. A chart counts as installed once its pods are up. One that fails, or isn't up within 5 minutes, is rolled back to its last working release, and the run fails, so the stack stays as it was before the change. Charts installed before it in the same run keep their new version. The run installs the usual settings, so a stack that was turned off comes back on.
- **Main:** the run's changelog section is committed (see Changelog), and `main` moves forward to that commit. The folder then switches to `main`, which holds the same commit, so no file changes, and the test branch is deleted. A failed run never gets here, so it leaves `main` alone and keeps its test branch.

Runs go one at a time. A run takes a lock folder in the system's temp folder as its first step, and a run that finds another one going fails at once and changes nothing. A lock left by a run that is no longer running, such as after a crash, is cleared by the next run. The lock is removed when the run ends: pass, fail or Ctrl-C. It is not the `calendar-notes-gitops` pipeline's lock, so the two pipelines can run at the same time.

A passing run ends with `Pipeline passed`, and a run that failed or was stopped ends with `Pipeline failed or was stopped`. A run's output shows only in the terminal that started it.

A fault found after a pass is fixed forward, with a new change: there are no versions to roll back to. `git revert` on a test branch undoes a change the same way.

Nothing installs the stack on a new or rebuilt cluster until a run does. A rebuilt cluster needs the certificate stored again first (see Storing the certificate). With nothing to change, start one from a test branch with an empty commit:
```sh
git switch -c test/reinstall main
git commit --allow-empty -m "chore: install the stack on a rebuilt cluster"
```

### Starting on a test branch
Git hooks in `.githooks/` start the pipeline on their own whenever a test branch changes: a commit, a merge (fast-forward or not) or a rebase. The command waits for the run and shows its output. A change on any other branch starts nothing. A commit on `main`, including a merge commit, is refused, because `main` only moves when a run passes. Make the test branch from `main`, named `test/<name>`, such as `test/grafana-14.7.0`.

A run started by a hook takes `PIPELINE_KUBECONFIG`, `KUBECTL`, `HELM`, `HELMFILE`, `TRIVY` and `YQ` from this copy's own git config when they are not already set. Set them once. They stay in `.git/config`, which is never committed. To check that the hooks are on, `git config --get core.hooksPath` should print `.githooks`.

> **Note: tools not on the PATH.** To use copies kept elsewhere, set them once in git config too:
> ```sh
> git config pipeline.kubectl <tools-dir>/kubectl
> git config pipeline.helm <tools-dir>/helm
> git config pipeline.helmfile <tools-dir>/helmfile
> git config pipeline.trivy <tools-dir>/trivy
> git config pipeline.yq <tools-dir>/yq
> ```

### Script tests
`./scripts/script-tests.sh` tests `pipeline.sh` itself, with no cluster, Helm or Trivy. It needs yq, which the off settings tests use to read their sample charts. It shows each test file's passed and failed counts, followed by only its failed tests, with why they failed, and last the total. `./scripts/script-tests.sh --formatter tap` lists every test. The pipeline runs them first in its Desired-state check, so a failing script test stops the run. Without the bats submodules, a run by hand skips them with a warning and passes, but a pipeline run fails, naming how to fetch them. The tests follow [TESTS.md](TESTS.md).

The behavioral tests (`scripts/tests/pipeline-run.bats`) run the whole script in a throwaway platform repo. Mock tools in `scripts/tests/fakes/` take the place of `kubectl`, `helmfile` and `trivy`: they record each call and pass. The real yq reads what the mocks print. The mock `helmfile` fills in the charts as one third-party image, fills in the off settings as sample charts that each test can set or fail, and its install passes or fails as each test sets; the mock `trivy` finds a finding or not, as each test sets. They check that a run on a test branch applies the dashboard views, then the Gateway API definitions, and then installs the charts with the admin login, scans each image with the allow list and the VEX file, moves `main` forward and deletes the test branch; that a chart that fails to install fails the run, with `main` and the test branch kept; that off settings that leave a part running, or don't fill in, fail the run before anything is installed, naming only the parts left running; that a finding stops the run before anything is installed; that a run without yq is refused before any check; and that a run on another branch is refused. The throwaway repo's `scripts/script-tests.sh` is a mock, so a test run never starts the script tests inside itself.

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
Every image the charts run is listed from the charts as Helmfile fills them in, with the same settings files the install uses. Only the parts the settings switch on are listed. A chart or image added later is picked up on its own. The web app's images, and the log reader beside it, are scanned by `calendar-notes-gitops`'s own pipeline, and the sync agent's and the cluster's own images by the image scanner in the cluster (see Image scanner).

Each image is scanned once, for high and critical findings, whether or not a fix exists. The run stops on any such finding, after every image has been scanned, so one run shows all of them. Unknown, low and medium findings are not shown, so the output holds only what needs action; the image scanner in the cluster records them for running images (see Image scanner). An image that can't be fetched or scanned stops the run too. The first scan downloads Trivy's list of known problems, so it takes longer.

A reviewed high or critical finding with no fixed image yet can be let through in one of two ways, depending on whether its risky code runs here.

**Not affected:** the risky code never runs here, such as an SSH flaw in a program that runs no SSH server. These are statements in `vex.openvex.json`, an [OpenVEX](https://openvex.dev) document, with the status `not_affected`, a standard justification such as `vulnerable_code_not_in_execute_path`, and the reason in `impact_statement`. Each statement names the image as its product and the vulnerable package, at its exact version, as a subcomponent. So it only covers that image, and it stops matching by itself when the package version changes, which brings the finding back for a fresh review. It has no end date:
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

The image product is `pkg:oci/<image name>?repository_url=<registry>/<repository>`, with Docker Hub images under `index.docker.io`. The package is the purl Trivy reports for it, such as `pkg:golang/...`, `pkg:deb/debian/...` or `pkg:apk/alpine/...`. A statement that doesn't match leaves the finding in place, so a mistake shows up as a stopped run.

**Accepted for now:** the risky code does run here, but the risk is accepted until a fixed image exists. These go on the allow list, `.trivyignore.yaml`. Each entry names the finding's ID, why it is accepted, where it was found, and the date its skip ends. For a program's own libraries, that is the file in the image, under `paths` (the first column of Trivy's findings, such as `bin/prometheus`); for a system package, it is the package and its exact version, under `purls` (such as `pkg:deb/debian/libzstd1@1.5.7%2Bdfsg-1`). The same ID in another file still stops the run, and after the end date the finding stops the run again:
```yaml
vulnerabilities:
  - id: CVE-2026-12345
    statement: Reachable only from inside the cluster. No fixed release yet.
    paths:
      - bin/prometheus
    expired_at: 2026-12-31
```

Before an allow list entry ends, check whether a newer image or chart version has the fix. If one does, update to it and remove the entry. If not, review the finding again and move its date.

References: https://trivy.dev/latest/docs/supply-chain/vex/file/ and https://trivy.dev/latest/docs/configuration/filtering/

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

`CHANGELOG.md` gets a section for each passed run, named by its date and the tested commit, such as `2026-12-06 (abc1234)`, newest first. The pipeline writes it as its last step before `main` moves: [git-cliff](https://git-cliff.org/) builds it from the commit messages since the last changelog commit, grouped under the headings above, as `cliff.toml` sets out. The pipeline commits it as `docs: changelog for <name>` with the hooks off, so it starts no run, and `main` then moves forward to that commit, right after the tested one. A failed run adds no section.

The pipeline needs git-cliff 2.14 or later. Download it from its [releases page](https://github.com/orhun/git-cliff/releases) and point this copy at it once; the setting stays in `.git/config`, which is never committed:
```sh
git config pipeline.gitCliff <tools-dir>/git-cliff
```
A run started by a hook takes `CLIFF` from that setting when it is not already set. Without either, the pipeline uses the git-cliff on the PATH.

## Proxy

Traefik sits in front of the web app and handles https for every stack. It is installed by this repo's pipeline, like the observability stack, but from its own file, `helmfile.d/10-proxy.yaml`, in its own `traefik` namespace, so switching the observability stack off leaves it running.

- **Routes:** Traefik reads routes written with Gateway API. This repo installs the Gateway API definitions and one shared Gateway, `traefik-gateway`, and `calendar-notes-gitops` gives each stack its own route to it. Each stack has its own https listener on the Gateway, which takes routes only from that stack's namespace: `websecure-live` from `calendar-notes`, and `websecure-test` from `calendar-notes-test`.
- **Addresses:** the real app on node port 30080 (`websecure-live`) and the test stack on node port 30081 (`websecure-test`), which the cluster that `calendar-notes-infra` builds maps to `https://localhost:8080` and `https://localhost:8081`. Plain http stays inside the cluster. The real app's address must never change: browser data is tied to it.

> **Note: moving from the plain http address.** Older setups served the real app at `http://localhost:8080`, from node port 30080 on the web service itself. A run here can take that port only after `calendar-notes-gitops` has promoted the release set that frees it, so follow the move in its README, which also carries the app's events across.
- **Certificate:** one self-signed certificate covers `localhost` and the pipelines' test address, `calendar-notes-control-plane`, for one year. It is trusted by hand on the local machine, and stored in the cluster as the `calendar-notes-tls` secret in the `traefik` namespace, before the first run and again after each cluster rebuild. Its private key never goes into a repo.

Without the secret, the Gateway has no certificate and serves nothing.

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
   On Windows, `certutil -delstore Root localhost`, in a terminal run as administrator, in Windows itself with WSL; on Linux, `certutil -d sql:$HOME/.pki/nssdb -D -n calendar-notes`.
2. Make a new one (see Making the certificate), trust it (see Trusting the certificate), and store it again (see Storing the certificate), which replaces the secret.

If the key ever leaks, do the same at once: a leaked key can fake only the names in the certificate, and only to a machine that trusts it.

## Observability
What runs beside the web app to watch it, in the real stack only: the metrics collector, the log store with its collector, the image scanner and the dashboards. They are five Helm charts, listed in `helmfile.d/20-observability.yaml.gotmpl`, with their settings and the dashboard views in `observability/`. The pipeline installs them (see Pipeline), and the sync agent never touches them. The web app itself runs in the browser and sends nothing out, so what happens after the page loads shows only in the browser's own developer tools.

### Metrics
The metrics collector is Prometheus. It gathers numbers over time from the cluster, the sync agent and the web server. It runs in the real stack only, so the test stack stays small and fast.

- `helmfile.d/20-observability.yaml.gotmpl` installs the official Prometheus chart (`prometheus`), pinned to one exact chart version, which also pins the images it runs, with the settings in `observability/metrics-values.yaml`. The pipeline gives the same file to Helm for the third-party image scan. Only the Prometheus server and kube-state-metrics run: the chart's alert, push gateway and node collectors are switched off. The server's memory is capped at 512 MiB, and it keeps 3 days of numbers, at most 1.5 GB, on a 2 GiB disk in the cluster. Rebuilding the cluster loses them.
- The cluster's basic health is memory use and restarts. Memory use comes from the chart's default scrape jobs, which read it from the cluster. Restart counts come from kube-state-metrics, which turns each pod's state in all namespaces into numbers. Its memory is capped at 128 MiB.
- The sync agent's numbers are sync results and how long syncs take. Flux's own pods report how long each sync takes, and the chart's default scrape jobs read them. kube-state-metrics turns each Flux item into one `gotk_resource_info` number, with its ready state and revision, following Flux's monitoring guide. It covers the Kustomization, the item type the sync agent applies the web app with (`calendar-notes-prod`, in `calendar-notes-gitops`).
- The web server's numbers are requests, errors and response times. nginx sends one structured event per request, a JSON object, over syslog to a log reader, [Fluent Bit](https://fluentbit.io), which runs as a second container in the web pod, in the real stack only. It is part of the web app, in `calendar-notes-gitops`: `prod/log-reader.yaml` holds its settings, and `prod/log-reader-patch.yaml` adds it to the pod, pinned to one exact version, with its memory capped at 64 MiB. It removes the syslog header, reads the event's fields with a JSON parser, and turns them into numbers with its `log_to_metrics` filter. It serves the numbers on port 4040, which the web service does not open. Its field names must match the `event` format in the web repo's `nginx.conf`. The log store gets the same events from the web server's console output, through the log collector (see Logs). The patch also gives the web pod the `prometheus.io/scrape` and `prometheus.io/port` annotations, so the chart's default `kubernetes-pods` scrape job collects these numbers.
- It has no address outside the cluster.

A change to it goes through this repo's pipeline, which installs it (see Pipeline). It is never part of an app release set. A mistake in its settings that Helm can't catch shows up after the install, and is fixed with a new change, not a rollback.

To update it, change the `prometheus` release's `version` in `helmfile.d/20-observability.yaml.gotmpl` to a newer chart version.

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

With the collector open as in "Check the metrics collector", go to Status, then Target health. Under `kubernetes-pods`, the web pod's port 4040 should show `UP`. Then go to Query and run these.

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
The log store is [Loki](https://grafana.com/oss/loki/), and the log collector is [Fluent Bit](https://fluentbit.io). One collector runs on each node, reads what every container in the cluster writes, and sends it to the log store: the web server, the observability stack, the sync agent and the cluster's own parts. The pipelines' output is not sent there; it stays with each run. They run in the real stack only.

- `helmfile.d/20-observability.yaml.gotmpl` installs the `loki` chart from the Grafana community's Helm repository, pinned to one exact chart version, which also pins its image. `observability/logs-values.yaml` holds its settings, read the same way as the metrics collector's.
- Loki runs as one process (monolithic mode), with its data on a 2 GiB disk in the cluster. Rebuilding the cluster loses the entries.
- Log rotation: entries older than 3 days are removed, the same window as the collector's numbers. Loki has no size limit of its own, so the 2 GiB disk is the cap; at this setup's log volume, 3 days stay well under it. If the disk ever fills, Loki stops taking new entries until old ones are removed.
- Its memory is capped at 1 GiB, with Go's own limit (`GOMEMLIMIT`) a little under it.
- Left out to save memory and images: the gateway, the caches, the canary, the chart's test pod and the rules sidecar. Grafana talks to Loki directly.
- `helmfile.d/20-observability.yaml.gotmpl` installs the `fluent-bit` chart from Fluent Bit's Helm repository. `observability/log-collector-values.yaml` holds its settings. It uses the same Fluent Bit image as the web server's log reader in `calendar-notes-gitops`, so both share one version and one set of reviewed scan findings. Its memory is capped at 128 MiB.
- Each entry is labelled with where it came from: `namespace`, `pod` and `container`. The line itself keeps the format its program wrote, such as JSON from the sync agent or `key=value` pairs from Grafana and Prometheus; Loki reads either when searching.
- Grafana's Loki plugin is switched on, so its known finding is on the pipeline's allow list (`.trivyignore.yaml`), not a "not affected" statement.

To update the log store, change the `loki` release's `version` in `helmfile.d/20-observability.yaml.gotmpl`. To update the collector, change the `fluent-bit` release's `version` in `helmfile.d/20-observability.yaml.gotmpl` and the image `tag` in `observability/log-collector-values.yaml`, keeping it the same as `prod/log-reader-patch.yaml` in `calendar-notes-gitops`.

#### Check the logs
See whether the pipeline installed them:
```sh
helm list -n calendar-notes
```

`deployed` under `STATUS` for `loki` and `fluent-bit` means both are installed.

Searching is for the admin: viewers see logs on dashboard views. Sign in as `admin` (see Check the dashboards), go to Explore, and pick `Loki` as the data source. Then search, for example:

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

shows only the requests that got a 404. The other fields are `time`, `method`, `path`, `bytes` and `request_time`.

Reference: https://grafana.com/docs/loki/latest/operations/storage/retention/

### Image scanner
The image scanner is [Trivy Operator](https://aquasecurity.github.io/trivy-operator/). It keeps checking every image running in the cluster for known security problems: the app's, the metrics stack's, its own, the sync agent's and the cluster's system parts. It catches problems found after an image passed the pipeline's scan, without waiting for a new run. Its findings stop nothing: they are read by hand. It runs in the real stack only.

- `helmfile.d/20-observability.yaml.gotmpl` installs the `trivy-operator` chart from Aqua Security's Helm repository, pinned to one exact chart version, which also pins its images. The chart's own item types, such as VulnerabilityReport, are created on its first install. Helm never updates them after that, so a chart upgrade that changes them needs them applied by hand (see To update it below).
- `observability/scanner-values.yaml` holds its settings, read the same way as the metrics collector's. Only image scanning is on: its settings, access rules, secrets and compliance checks are switched off to save memory.
- Each scan job starts on the node from the image it scans and reads its root folder (Trivy's `rootfs` mode), so no image is fetched from a registry. The web image's `localhost:5001` address only works for the node, not from inside a pod. `rootfs` mode reads compiled programs and system packages, as the pipeline's image scan does; `filesystem` mode is for source folders and skips compiled programs, so it would miss every Go library finding. Both need Trivy to run as root in the scan jobs.
- One scan job runs at a time. A shared Trivy server keeps the list of known problems on a 2 GiB disk in the cluster, so the jobs don't each download it. Each image is scanned again after 24 hours.
- Memory caps: 256 MiB for the scanner, 500 MB for each scan job and 1 GiB for the shared server.
- The chart pins Trivy 0.76.1, and `observability/scanner-values.yaml` raises it to 0.77.0, which updates the trivy program's libraries and the image's Alpine packages. When the chart version is raised, check whether the chart's own Trivy is newer, and drop the override if so.
- It reports each image's findings as a VulnerabilityReport, and serves the counts per image as numbers on port 8080. Its pod has the `prometheus.io/scrape` and `prometheus.io/port` annotations, so the collector's default `kubernetes-pods` scrape job gathers them.
- It shows every finding, including those on the pipeline's allow list and in its VEX file, because those only decide what stops a pipeline run.
- Some ratings show as UNKNOWN in its reports although Trivy rates them, for example HIGH. Trivy Operator v0.32.0 and newer rebuild each rating from the source Trivy names for it, and when Trivy takes a rating from another vendor it names no source, so the rating is lost (upstream issues https://github.com/aquasecurity/trivy-operator/issues/3022 and https://github.com/aquasecurity/trivy-operator/issues/3147). This hits most Go library and Alpine package findings. The findings themselves, with their IDs and versions, are all there. Read UNKNOWN as "check its rating with the pipeline's scan or `trivy image`" until a fixed release is out.

To update it, change the `trivy-operator` release's `version` in `helmfile.d/20-observability.yaml.gotmpl` to a newer chart version. If the new chart's release notes change its item types, apply them from the chart's `crds/` folder first, with the admin login:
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

With the collector open as in "Check the metrics collector", go to Query and run this. It shows the findings per image and severity:
```
sum by (namespace, image_repository, image_tag, severity) (trivy_image_vulnerabilities)
```

Reference: https://aquasecurity.github.io/trivy-operator/latest/

### Dashboards
The dashboards are [Grafana](https://grafana.com/oss/grafana/). They show the metrics collector's numbers at `localhost:8082`, which only the local machine can reach. They run in the real stack only.

- `helmfile.d/20-observability.yaml.gotmpl` installs the `grafana` chart from the Grafana community's Helm repository, pinned to one exact chart version, which also pins its image.
- `observability/dashboards-values.yaml` holds its settings, read the same way as the metrics collector's. The pipeline gives the same file to Helm for the third-party image scan.
- No login: visitors see the dashboards as viewers (Grafana's Viewer role), who can't change anything. `auth.anonymous.org_role` sets that role.
- Its data sources are the metrics collector and the log store, read through the `prometheus-server` and `loki` services inside the cluster. It is set in the settings file, not in the browser. Each has a fixed uid, `prometheus` and `loki`, which the views use.
- Four views, in the Calendar Notes folder, each one JSON file in `observability/dashboards/`:
  - Web server: requests per second by status, the share of errors (`4xx` and `5xx`), response time (typical and slowest 5%), and its recent request events from the log store. The boxes at the top narrow the events by method, path or status, each a regular expression, or by any text in the event.
  - Sync agent: each item's ready state, last applied revision and sync time, for the web app's item (`calendar-notes-prod`). The observability stack has no sync agent item, so it isn't shown.
  - Cluster: memory use and restarts of each pod, and why each container last stopped, for the namespaces picked at the top.
  - Image findings: the image scanner's findings for each running image, counted by severity.
- Kustomize turns the view files into the `grafana-dashboards` ConfigMap (`observability/kustomization.yaml`), which the pipeline applies before the charts, and `dashboardsConfigMaps` in the settings mounts it as a folder that Grafana reads at start-up and checks again every 30 seconds. Its name has no hash, because the settings file names it, so a changed view updates it in place. The views can't be changed in the browser.
- To add a view, add its JSON file to `observability/dashboards/` and to the `grafana-dashboards` list in `observability/kustomization.yaml`. Give it a fixed `uid`, and name its data source by uid. A view can be built in the browser as the admin, then saved with Export, Export as JSON, but the copy in the browser is lost on restart.
- No disk: everything Grafana shows comes from the repo's files, so a restart brings it all back. Changes made in the browser are lost on restart. Grafana keeps no numbers itself; they stay with the collector.
- Grafana's bundled data source plugins that aren't used here (PostgreSQL, Pyroscope, Jaeger, MSSQL, MySQL, OpenTSDB and Tempo) are never loaded (`disable_plugins`). Their known findings are "not affected" statements in `vex.openvex.json`. To use one, remove it from `disable_plugins` and remove its statements, so the pipeline's scan checks it again.
- It doesn't check for updates or send usage reports, because the stack works offline.
- Its memory is capped at 512 MiB, Grafana's own minimum. With less, it starts too slowly to pass its liveness check, and the cluster keeps restarting it.

To update it, change the `grafana` release's `version` in `helmfile.d/20-observability.yaml.gotmpl` to a newer chart version.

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

Go to Dashboards, then the Calendar Notes folder. It holds the four views: Web server, Sync agent, Cluster and Image findings. To see that they come back by themselves, restart Grafana, wait until its pod is ready, and open them again:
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
