---
name: dsh-ssh-git-setup
description: Set up passwordless GitHub access for git on Windows/DSH by decoupling transport (network) from authentication (SSH keys). Covers key generation and permissions, ssh.github.com:443 configuration, migrating HTTPS remotes to SSH, retiring HTTPS-era config, proxy interaction, verification, troubleshooting, and security hygiene. Use when git prompts for credentials, when HTTPS to GitHub fails with TLS/proxy errors, or when hardening an existing SSH setup.
license: MIT
---

# DSH SSH + Git Setup

Configure git to reach GitHub over SSH so authentication never prompts again, and so
network acceleration (a proxy) is fully independent of identity (a key).

The design principle is one sentence: **transport and authentication are separate
concerns.** A proxy may change or disappear without touching keys; a key may rotate
without touching the proxy. Setups that conflate them break whenever either changes.

Read the relevant `references/` file before executing a step that depends on
environment specifics.

## When to use this skill

- `git push`/`pull` prompts for a username, password, or opens a browser window
- HTTPS to GitHub fails with TLS, certificate, or proxy errors
- You want a new machine or profile configured for passwordless git
- You are auditing an existing SSH setup for security problems

## The eight areas

Work through them in order. Each maps to a section below and, where detail is long,
to a reference file.

| # | Area | Section |
| --- | --- | --- |
| 1 | Key generation and file permissions | [Keys](#1-keys) |
| 2 | SSH client configuration (443, host aliasing) | [SSH config](#2-ssh-config) |
| 3 | Remote URL migration (HTTPS → SSH) | [Remotes](#3-remotes) |
| 3b | Cloning repositories you do not own (read vs write) | [Cloning](#3b-cloning-someone-elses-repository) |
| 4 | Retiring HTTPS-era config | [Cleanup](#4-cleanup) |
| 5 | Proxy interaction and decoupling | [Proxy](#5-proxy) |
| 6 | Verification (auth + real fetch) | [Verify](#6-verify) |
| 7 | Troubleshooting by symptom | [Troubleshoot](#7-troubleshoot) |
| 8 | Security hygiene and key lifecycle | [Security](#8-security) |

Areas 1–3 assume you are configuring **your own** repositories. If you only need to
read someone else's code, jump straight to [Cloning](#3b-cloning-someone-elses-repository) —
it needs none of the earlier setup.

Long-form detail lives in:

- `references/troubleshooting.md` — symptom → cause → fix table, error strings verbatim
- `references/security.md` — permission model, ACL hardening, rotation, audit checklist
- `references/config-examples.md` — annotated `~/.ssh/config` variants (with/without proxy)
- `references/https-to-ssh-migration.md` — the migration checklist used on real machines
- `references/cloning.md` — clone strategies, fork flow, private-repo diagnosis, HTTPS for read-only
- `references/legal.md` — license, risk tiers, agent conduct, jurisdiction

## 1. Keys

Check for an existing key before generating one. Never overwrite silently.

```bash
ls -la ~/.ssh/
```

If `id_ed25519` (or another key) exists, use it — skip generation. Otherwise:

```bash
mkdir -p ~/.ssh && chmod 700 ~/.ssh
ssh-keygen -t ed25519 -N "" -C "you@host-ssh" -f ~/.ssh/id_ed25519
chmod 600 ~/.ssh/id_ed25519
chmod 644 ~/.ssh/id_ed25519.pub
```

`ed25519` is the right default: shorter, faster, and not subject to the RSA
key-size arms race. `-N ""` sets an empty passphrase, which is what makes the
result non-interactive; accept that trade-off knowingly (see
`references/security.md` for how to offset it).

Print the public key for the user to add to GitHub:

```bash
cat ~/.ssh/id_ed25519.pub
```

They add it at <https://github.com/settings/ssh/new>. **The agent never handles the
private key's contents** — no reading it into output, no copying it, no embedding it
in a skill, script, or commit.

Verify the fingerprint matches what GitHub shows after adding:

```bash
ssh-keygen -lf ~/.ssh/id_ed25519.pub
```

On Windows, `chmod` from an MSYS shell may not fully restrict the file — the
authoritative control is the NTFS ACL. See `references/security.md` for the
`icacls` hardening recipe and why it matters here.

## 2. SSH config

`~/.ssh/config` routes all `github.com` SSH traffic to `ssh.github.com:443`. Port
443 is an HTTPS port and survives networks that block 22.

```sshconfig
Host github.com
    HostName ssh.github.com
    Port 443
    User git
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
    PreferredAuthentications publickey
    StrictHostKeyChecking accept-new
    ServerAliveInterval 30
    ServerAliveCountMax 3
```

Why each directive matters:

- `HostName ssh.github.com` — GitHub serves SSH on 443 only under this name; using
  `github.com:443` fails or serves the wrong endpoint.
- `IdentitiesOnly yes` — stops the client from offering every key in the agent;
  GitHub closes the connection after too many offers.
- `PreferredAuthentications publickey` — avoids pointless fallback attempts.
- `StrictHostKeyChecking accept-new` — records the host key on first sight, then
  enforces it. (Blanket `no` is a downgrade; avoid it.)
- `ServerAliveInterval` — keeps the tunnel alive through idle-killing middleboxes.

Add a second explicit `Host ssh.github.com` block if you want to test with
`ssh -T git@ssh.github.com` directly. See `references/config-examples.md`.

Confirm the client resolves what you intended before testing the network:

```bash
ssh -G github.com | grep -E '^(hostname|port|user|identityfile)'
```

## 3. Remotes

Find every repo with a remote, then convert. Convert `https://github.com/owner/repo`
(and any third-party mirror that fronts it) to `git@github.com:owner/repo.git`.

Locate repos:

```bash
find ~ -maxdepth 5 -name .git -type d 2>/dev/null
```

For each one:

```bash
git -C <repo> remote -v                      # record the current URL first
git -C <repo> remote set-url origin git@github.com:<owner>/<repo>.git
git -C <repo> remote get-url origin          # confirm
```

Back up the old URLs before changing them — a plain text list per repo is enough.

Two cautions:

1. **Mirror-prefixed URLs.** A remote whose URL carries a third-party mirror prefix
   (any `https://<mirror-host>/https://github.com/o/r.git` shape) must be converted to
   the canonical `git@github.com:o/r.git`, not preserved. Such prefixes route your
   requests and repository paths through an operator you did not choose.
   Do not treat the example forms in this document as endorsements of any host.
2. **Dirty working trees.** Changing a remote URL does not touch the working tree,
   but verify status first anyway so an unrelated `git pull` later does not surprise
   you.

To make the conversion permanent for future clones, rewrite HTTPS on the fly:

```bash
git config --global url."git@github.com:".insteadOf "https://github.com/"
```

Caveat before enabling this globally: `insteadOf` rewrites **every** matching URL,
including one-off clones you intended to keep on HTTPS. It also silently rewrites
URLs inside scripts and tooling, which can make a later failure hard to attribute.
Prefer explicit `git@github.com:` URLs in your own commands and add the rewrite only
once you are sure every tool on the machine should follow it.

## 3b. Cloning someone else's repository

Cloning is **read** access. It works for any public repository with no grant — your key
proves who you are; it does not ask the target owner for permission.

```bash
git clone git@github.com:<owner>/<repo>.git
git clone --depth 1 git@github.com:<owner>/<repo>.git    # shallow, faster
```

**Read is free; write is decided by GitHub:**

| Action | Public repo you do not own | Depends on |
| --- | --- | --- |
| `clone` / `fetch` / `pull` | Works | Nothing — public read |
| `push` | Denied server-side | Your write role on *that* repo |

Do not confuse the two failure layers:

| Output | Layer | Meaning |
| --- | --- | --- |
| `Permission denied (publickey)` | SSH / auth | Key not accepted |
| `Permission to owner/repo denied to <you>` | GitHub / authorization | Key fine; you lack a write role |

A push to a repository you do not own therefore fails correctly. **Do not re-check
keys or `~/.ssh/config`** — the transport already succeeded, which is why the message
can name you at all.

To contribute where you lack push access, fork, clone your fork (`origin`), add the
original as `upstream`, and open a pull request. For private repositories, `Repository
not found` almost always means missing authorization rather than a wrong URL.

Reading needs **no** setup from sections 1–3 — clone, read, delete. HTTPS is also a
fine choice for public read-only clones, especially in CI or on throwaway machines.

Full detail — clone strategies, the fork flow, private-repo diagnosis, and when to
prefer HTTPS — is in `references/cloning.md`.

## 4. Cleanup

HTTPS-era configuration is not merely unused under SSH — it can actively cause
failures. Remove it:

```bash
git config --global --unset http.proxy
git config --global --unset https.proxy
git config --global --unset credential.helper
git config --global --list | grep -iE 'proxy|credential|sslcainfo'
```

If a MITM accelerator wrote per-host CA pins, remove those too:

```bash
git config --global --list | grep -i sslcainfo
git config --global --unset http.https://github.com/.sslcainfo
# repeat per host
```

Do not delete certificates out of the operating system trust store as part of this
step — that is a separate decision belonging to whoever installed the tool.

Be aware that such tools **re-add** these entries when reinstalled or restarted. If
certificate errors return after a clean setup, check here first.

## 5. Proxy

Test whether a proxy is needed at all before adding one. Many networks reach
GitHub's SSH endpoints directly, and an unnecessary proxy is a new failure mode.

```bash
# TCP reachability, Windows
powershell -NoProfile -Command "
foreach (\$p in @(22,443)) {
  \$t = New-Object Net.Sockets.TcpClient
  try { \$t.Connect('ssh.github.com',\$p); 'OK ' + \$p } catch { 'FAIL ' + \$p } finally { \$t.Close() }
}"
```

If all ports fail, route SSH through an HTTP CONNECT proxy. SSH cannot speak HTTP
proxies itself, so a bridge is required:

```sshconfig
Host github.com
    # ... the block from section 2 ...
    ProxyCommand "C:/path/to/connect.exe" -H 127.0.0.1:7810 %h %p
```

`connect` (bundled with Git for Windows' MSYS environment) is the lightest option;
`ncat` and `socat` also work.

**Path gotcha:** `ProxyCommand` runs outside a shell, so MSYS paths like
`/usr/bin/connect.exe` do not resolve. Use the native path,
e.g. `C:/Users/<you>/scoop/apps/git/current/usr/bin/connect.exe`.

Verify the proxy is actually listening before blaming SSH:

```bash
netstat -ano | grep ':7810'
```

A port with only `TIME_WAIT` entries and no `LISTENING` line has no service behind
it — the proxy is down, not misconfigured.

Keep the `ProxyCommand` line **commented out by default** once you know direct
access works. That way a proxy outage cannot break git, and re-enabling is one
uncomment away.

## 6. Verify

Three tests, in increasing strength. Do not stop at the first.

### Authentication

```bash
ssh -T git@github.com
```

Expected success text:

```
Hi <user>! You've successfully authenticated, but GitHub does not provide shell access.
```

`Permission denied (publickey)` means the network is fine and the key is not
accepted — the public key is missing from GitHub or the wrong key is being offered.

### Remote resolution

```bash
git -C <repo> ls-remote --heads origin
```

Returns SHAs without any prompt.

### Real transfer

```bash
git -C <repo> fetch origin          # safe: does not touch the working tree
git -C <repo> pull --ff-only        # after stashing local changes if any
```

`Already up to date` is a pass. If the working tree is dirty, stash first and pop
after, so the user's edits survive:

```bash
git stash push -m "temp-during-verify"
git pull --ff-only
git stash pop
```

## 7. Troubleshoot

Symptom-first lookup; the full table with verbatim error strings is in
`references/troubleshooting.md`.

| Symptom | Likely cause | First action |
| --- | --- | --- |
| `Permission denied (publickey)` | Key not on GitHub, or not the one offered | `ssh-add -l`, check `IdentitiesOnly`, re-check the key on GitHub |
| `Connection timed out` | Port blocked | Try `ssh.github.com:443`; check TCP reachability |
| `Connection closed by UNKNOWN port 65535` + `failed to begin relaying via HTTP` | `ProxyCommand` bridge cannot reach a working proxy | Check the proxy port is `LISTENING`, not just `TIME_WAIT` |
| `ssh: Could not resolve hostname` | `HostName` typo | `ssh -G <host>` and read the effective config |
| Prompt still appears | A repo still points at an HTTPS remote | Audit every remote; check `insteadOf` |
| `Bad owner or permissions on .../.ssh/config` (Unix) | Overly permissive files | `chmod 600` config, `700` dir |

Diagnostic escalation order — stop as soon as one layer explains the failure:

1. `ssh -G github.com` — is the config what you think?
2. TCP reachability — is the port open?
3. `ssh -T` with `-v` — where does the handshake stop?
4. `ssh -T` bypassing the proxy (`-o ProxyCommand=none`) — is it the proxy or GitHub?

## 8. Security

Non-negotiable rules:

- The private key is never printed, copied, logged, or committed. Only the
  `.pub` file is ever displayed.
- A skill, script, or document may describe *how* to generate a key — never embed
  an actual key.
- The key file must be readable only by its owner. On Windows the NTFS ACL is what
  counts; `chmod` alone may not suffice.
- Use one key per machine. Never share a key across machines.

An empty passphrase is what makes git non-interactive. Where that is unacceptable,
use an agent with a short cache lifetime instead of a passphrase prompt:

```bash
eval "$(ssh-agent -s)"
ssh-add -t 3600 ~/.ssh/id_ed25519     # forgets the key after an hour
```

Audit an existing setup:

```bash
ls -la ~/.ssh/
ssh-keygen -lf ~/.ssh/id_ed25519.pub
git config --global --list | grep -iE 'proxy|credential|sslcainfo'
```

The full permission-hardening recipe, rotation procedure, and compromise-response
steps are in `references/security.md`.

## Interaction with `dsh-github-router`

These two are **complementary, not conflicting** — verified by reading the plugin
source:

- The plugin is read-only (`github_probe`, `github_pr`, `github_issue`,
  `github_file`, `github_api`). It cannot push, so it never competes with SSH for
  write access.
- It never invokes `ssh`, never reads or writes `~/.ssh/config`, and never modifies
  global `git config`. Its proxy settings are injected only into its own child
  processes.
- It already parses `git@github.com:owner/repo` URLs, so SSH remotes are understood
  rather than rejected.

Keep both: use `github_*` tools to read GitHub data (they bypass shell TLS issues),
and SSH for clone/push. The one thing to remember is that the two channels read
different configuration sources — the tools read `HTTPS_PROXY`/`HTTP_PROXY`
environment variables, while `git` reads `git config`. A failure in one says
nothing about the other.

## License

**MIT** — the default for every skill in this repository. Use, modify, merge, publish,
distribute, sublicense, and sell, conditioned only on keeping the copyright and
permission notices. No copyleft, no `NOTICE`-file obligation, no patent-termination
clause. SPDX: `MIT`.

MIT covers **this text**. It grants nothing for any third-party binary you choose to
run — that binary's license is separate and must be read on its own.

Full reasoning, including why MIT over Apache-2.0, is in `references/legal.md`.

## Risk tiers and agent conduct

Every technique here is graded. The tier decides what an agent does, not merely what
it writes. The authoritative version — with the publishing refusal spelled out in
full — is `references/legal.md`; this is the operative summary.

| Tier | Meaning | Agent behavior |
| --- | --- | --- |
| **T0** | Vendor-documented local config; no legal surface | Proceed silently |
| **T1** | Uses only infrastructure you are authorized to use | Proceed silently |
| **T2** | Expands the trust surface, or relies on an opaque third party | State the concrete risk **once**, factually, then help |
| **T3** | May violate law, contract, or binding policy; defeats a deliberate control | Name the implicated class of rule, do not claim either lawfulness or unlawfulness, withhold *new* circumvention technique |

**Personal use is not obstructed.** At T2 state the risk once and stop lecturing. At
T3, do not refuse local personal configuration and do not withdraw technical help the
user could carry out anyway — but do not develop or refine a method for defeating a
control, and never assert the outcome is lawful.

**Publishing is the hard line.** An agent must refuse to publish, redistribute,
mirror, or package T2/T3 material publicly — including into a public repo, skill,
post, package, or release, and including paraphrasing a method to launder a
"do not redistribute" obligation. Private local use is unaffected. The reason is not
paternalism toward the requester: publishing moves the risk onto unknown third
parties, some in jurisdictions where the act is criminal, who never read the license
or their own network policy. Offer the in-scope alternative instead — keep it private,
or point at the upstream project's own distribution channel.

## Scope boundaries

This skill is T0/T1 by construction:

- only OpenSSH, git, and GitHub documented behavior
- no circumvention technique, no traffic obfuscation, no credential bypass, no method
  for defeating a network control
- no third-party proxy or accelerator is installed, bundled, redistributed,
  configured, or recommended; proxy references stay abstract with no product name,
  download link, or setup steps
- no private key, token, or credential — only public-key fingerprints as placeholders

## Compliance

Network rules, acceptable-use policies, and import/export regulations vary by
jurisdiction, employer, and institution. This skill assumes you are authorized to
access the hosts you configure and permitted by your own agreements to use the network
path you choose. It is **not legal advice** and guarantees lawfulness nowhere.

Where an institution's policy prohibits a configuration, **follow the policy** over
this document.

Provided "as is", without warranty of any kind. SSH and git changes can cost access;
take the backups in `references/https-to-ssh-migration.md` first.
