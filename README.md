# dsh-skills

Reusable [Agent Skills](https://agentskills.io) for **DeepSeek Harness (DSH)**.

Each skill is a self-contained folder with a `SKILL.md` that tells an agent *how* to
approach a class of task — not *what tool* to call. Skills load on demand, so they cost
nothing until a task matches.

## Active skills

| Skill | What it solves |
| --- | --- |
| [`dsh-ssh-git-setup`](skills/dsh-ssh-git-setup/SKILL.md) | Passwordless GitHub access for git by decoupling **transport** (network/proxy) from **authentication** (SSH keys). Eight areas: key generation and permissions, `ssh.github.com:443` configuration, HTTPS→SSH remote migration, retiring HTTPS-era config, proxy interaction, three-stage verification, symptom-first troubleshooting, and key lifecycle security. Detail lives in `references/`. |
| [`dsh-git-health`](skills/dsh-git-health/SKILL.md) | Read-only health audit for every Git repository on a Windows machine: D1–D24 dimensions (activity, dirty tree/stash, dangling and merged branches, sync, integrity, large blobs, secret leaks, hooks, config conflicts, remote credentials, `index.lock`, …), L1/L2 tiering, incremental cache. **Three physically separated surfaces**: machine surface (`report.json` / `skipped.json` / `plan-*.json` / `apply-result-*.json` / `*.log`), a render bridge (`render/` — PS adapter + stdlib-only Python renderer, the single place an external interpreter is ever started), and one human surface (`report.html`, single file, offline, zero JS). The human surface follows a versioned presentation spec (`references/human-surface-spec.md`): **verdict first** (a one-sentence call plus six numbers above the fold), **charts before tables** (donuts for composition, horizontal bars for comparison, all pure CSS), **details folded** (every collapsed section carries a numeric summary line), and drill-down data — raw paths, command strings, before/after snapshots, per-line logs — deliberately left in the JSON and the `.log` instead of being rendered. Templates and theme CSS are separable from all business code, so changing the visuals touches no `.ps1`/`.py`; twelve machine checks (`tools/check_reading.py`) enforce the spec in CI. Also ships an optional rollback-able cleanup pipeline (plan → apply → rollback, Saga-style per-repo transactions, quarantine). Sample of all four links in [`examples/dsh-git-health/`](examples/dsh-git-health/README.md). |

## Retired skills

Kept for reference only — **do not use**. Each carries a `RETIRED.md` explaining what
replaced it and which of its advice is now wrong.

| Skill | Why retired |
| --- | --- |
| [`github-work-combo`](retired/github-work-combo/RETIRED.md) | Taught HTTPS-based git operations (proxy config, certificate pinning, token injection). Superseded by SSH authentication, which makes that entire half obsolete. Its read-only-tools reasoning remains valid. |

## Install

Skills live in your DSH skills directory. Copy a skill folder there:

```bash
# Linux / macOS
cp -r skills/dsh-ssh-git-setup ~/.dsh/skills/

# Windows (PowerShell)
Copy-Item -Recurse skills\dsh-ssh-git-setup "$env:USERPROFILE\.dsh\skills\"
```

Include the `references/` directory — the skill body points into it.

Restart DSH, then the skill appears in the session catalog and can be invoked by name.

## Layout

```
skills/
  <skill-name>/
    SKILL.md          # required: frontmatter (name, description) + instructions
    references/       # optional: long-form docs split out of the body
    scripts/          # optional: helper scripts
    assets/           # optional: templates, images

examples/
  <skill-name>/       # optional: real artifacts produced by running the skill
    README.md         # what each artifact is and how to read it

retired/
  <skill-name>/
    SKILL.md          # the retired skill, unchanged
    RETIRED.md        # why it was retired, what replaced it, what is now wrong
```

`name` must be kebab-case and match the directory name.

## Scope

These skills encode workflows validated on a specific DSH setup (Windows, DSH
`0.2.1-rc.2`). Where a step depends on the environment — a proxy, a plugin version, a
CLI — the skill says so rather than assuming it. Treat paths, ports, and package
versions as defaults to verify, not as constants.

**No skill here contains a private key, token, or credential.** Skills describe *how*
to generate and protect a key; they never embed one. Only public-key fingerprints may
appear, and only as placeholders.

## Third-party tools

This repository does not bundle, redistribute, or endorse any third-party proxy,
accelerator, or network utility. Where a proxy appears in a skill it is described
abstractly — "an HTTP CONNECT proxy you have already configured and are authorized to
use" — without product names, download links, or setup instructions.

If you run such a tool on your own machine, its license, behavior, and legal status
are separate from this repository and are your responsibility. Read its license
before relying on it.

## Risk policy

Skills grade every technique T0–T3 and bind agent behavior to the grade, so risk is
handled before it becomes an incident:

| Tier | Meaning | Agent behavior |
| --- | --- | --- |
| **T0** | Vendor-documented local config | Proceed silently |
| **T1** | Only infrastructure you are authorized to use | Proceed silently |
| **T2** | Expands the trust surface, or relies on an opaque third party | State the risk **once**, then help |
| **T3** | May violate law, contract, or binding policy; defeats a deliberate control | Name the rule class, withhold *new* circumvention technique |

Two rules make this enforceable:

- **Personal use is not obstructed.** The user is an adult acting on their own machine
  under their own agreements. The agent states a concrete T2/T3 risk once, factually,
  and then cooperates — no repeated warnings, no moralizing, no conditions.
- **Publishing is the hard line.** An agent must refuse to publish, redistribute,
  mirror, or package T2/T3 material publicly. The reason is not paternalism toward the
  requester: publishing moves the risk onto unknown third parties, some in
  jurisdictions where the act is criminal, who never read the license or their own
  network policy.

The full policy is normative and lives in
[`skills/dsh-ssh-git-setup/references/legal.md`](skills/dsh-ssh-git-setup/references/legal.md).
Forks must keep or strengthen it, never weaken it.

## Compliance

Network access rules, acceptable-use policies, and import/export regulations vary by
jurisdiction, employer, and institution. These skills assume the reader is authorized
to access the hosts they configure and is permitted to use whatever network path they
choose. Nothing here is legal advice or a guarantee of lawfulness in any particular
environment.

Where an institution's policy conflicts with anything in these documents, follow the
policy.

## License

**MIT** — one of the most permissive open-source licenses: use, modify, merge,
publish, distribute, sublicense, and sell, provided the copyright and permission
notices are retained. No copyleft, no `NOTICE`-file obligation, no
patent-termination clause.

SPDX identifier: `MIT`. Full text in [LICENSE](LICENSE).

Provided "as is", without warranty of any kind — see the license text.
