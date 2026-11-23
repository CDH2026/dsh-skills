---
name: github-work-combo
description: GitHub read/write combo strategy for DSH agents. Reads use github_* tools, writes use shell git; the two channels are independent and must not be mixed. Covers prerequisites (github-router plugin and GitPort proxy setup), TLS certificate failures, proxy timeouts, sandbox curl/gh failures, non-interactive push, and read-only mirrors.
---

# GitHub Read/Write Combo

When a task needs both reading GitHub and changing GitHub, use two separate channels. Mixing them is the main cause of failure.

## Prerequisites — check these FIRST

Before any GitHub work, verify the environment. If something is missing, **ask the user for authorization** before installing anything.

### 1. The `github_*` tools (dsh-github-router plugin)

Check whether the tools exist (`github_probe`, `github_pr`, `github_issue`, `github_file`, `github_api`).

If absent, ask the user to authorize installing the plugin. It is read-only and published both on npm and GitHub:

```bash
# from npm
dsh plugin --profile <profile> add dsh-github-router

# or from the GitHub repo
dsh plugin --profile <profile> add github:AngelosZou/dsh-github-router
```

Upstream: https://github.com/AngelosZou/dsh-github-router

Installing requires a DSH restart, which the user performs manually.

### 2. Network route to GitHub (`gitport-github.exe`)

Test the route before blaming the plugin:

```bash
git ls-remote https://github.com/git/git.git HEAD
```

A returned SHA means the route works. On timeout or TLS error, the environment has no working path to GitHub and a proxy is required.

If no proxy is available, ask the user to authorize installing **GitPort** (`gitport-github.exe`). It is a third-party accelerator whose distribution page is not a fixed URL — ask the user to obtain it from its official release page rather than guessing.

### 3. GitPort configuration (guide the user)

GitPort is a tray application. Its settings must be as follows:

| Setting | Value | Why |
| --- | --- | --- |
| **Split tunneling** (分流接管) | **ON** | Routes only GitHub domains through the accelerator, leaving other traffic untouched |
| **MITM** | **OFF** | Split tunneling works without it; MITM installs a self-signed CA that later breaks `git` TLS verification |
| **System proxy / PAC** | ON | Provides the PAC file that browsers and tools read |

Two source lists must be configured in GitPort:

- **Plugin source** — `https://github.com/AngelosZou/dsh-github-router`
- **GitPort source** — the same repository page you downloaded `gitport-github.exe` from

Both are hosted on GitHub. If the user cannot reach GitHub to configure them, they have a bootstrap problem: obtain GitPort and the plugin through another channel first.

After configuring GitPort, wire `git` to its proxy port (default `7810`):

```bash
git config --global http.proxy http://127.0.0.1:7810
git config --global https.proxy http://127.0.0.1:7810
```

Then re-run the route test. If it returns a SHA, prerequisites are satisfied.

## Division of labor

| Goal | Use | Reason |
| --- | --- | --- |
| Read PR / issue / file / API | `github_*` tools | Runs in the host process, bypasses sandbox TLS, multi-route fallback |
| clone / pull / push / commit | shell `git` | `github_*` is read-only; no write verb exists |

The `github_*` tools have **no** push, commit, or comment capability. Never use them for writes, and never request sandbox escalation just to read GitHub.

## Reading: probe first, then fetch

On any network trouble, the **first** call is `github_probe`; it reports which routes are alive in one shot. Do not fire repeated `curl` retries.

- `github_probe` — route matrix plus a recommendation
- `github_pr` — metadata, discussion, reviews, commits, files, and diff in one call
- `github_issue`, `github_file`, `github_api` (read-only GET)

When a local clone exists, pass `localRepo` to `github_pr` so commits and diff come from local git with zero network.

Do not use shell `curl` / `gh` / `Invoke-WebRequest` to read GitHub. The sandbox side routinely fails on TLS, proxy, or permissions, and retrying is expensive.

## Writing: shell git, verify the route first

Before pushing, confirm the route with a single `git ls-remote <repo> HEAD`.

## The two channels do not share configuration

This is the most common trap:

- `github_*` tools read only the environment variables `HTTPS_PROXY` / `HTTP_PROXY`; they **never read `git config`**
- `git` reads only `git config` `http.proxy`; it **never reads environment variables**

So "git can push" does not imply "the tools can read", and vice versa. One working while the other fails is normal — diagnose each on its own side.

## Symptom → action

| Symptom | Cause | Action |
| --- | --- | --- |
| `schannel: the certificate chain is incomplete` | `git` is pinned to a MITM proxy's self-signed CA via `http.<url>.sslcainfo`, but MITM is off so the server presents its real certificate | Remove those `sslcainfo` entries so schannel uses the system trust store |
| `schannel: the revocation status is unknown` | Revocation check cannot complete | Temporarily `-c http.sslBackend=openssl` |
| `curl` / `gh` TLS errors but tools work | Sandbox-side problem | Switch to `github_*` tools; do not escalate |
| `github.com` times out but `codeload.github.com` works | Proxy split rules send it to a port that is not listening | Inspect the proxy's PAC / routes configuration |
| Push hangs with no output and there is no `/dev/tty` | Credential helper needs an interactive terminal | Inject a token via `http.extraHeader`, see below |

## Cleaning up MITM proxy certificate config

After installing a MITM accelerator (GitPort and similar), git's global config accumulates several `http.<host>.sslcainfo` entries. Once MITM is off those entries guarantee certificate errors.

List them first:

```bash
git config --global --list | grep -i sslcainfo
```

Then remove each one (**config only — leave the certificate in the system trust store alone** unless the user wants to uninstall the tool):

```bash
git config --global --unset http.https://github.com/.sslcainfo
```

Note: such tools **write these entries back on reinstall or restart**. If certificate errors return later, check here first.

## Pushing without an interactive terminal

Sandboxes have no `/dev/tty`, so the credential helper cannot prompt and `git push` waits forever. Use a one-shot auth header that is never written to disk:

```bash
AUTH=$(printf 'x-access-token:%s' "$TOKEN" | base64 -w0)
git -c http.extraHeader="Authorization: Basic $AUTH" push origin main
```

## Mirrors are read-only

Mirrors such as `gh-proxy.org` can clone and fetch tarballs but **cannot push**.

Use them only as a read channel when direct access is fully blocked; the address form is `https://gh-proxy.org/https://github.com/owner/repo.git`.

Mirrors expose the requested path to a third party — do not use them for sensitive operations on private work.
