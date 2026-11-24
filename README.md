# dsh-skills

Reusable [Agent Skills](https://agentskills.io) for **DeepSeek Harness (DSH)**.

Each skill is a self-contained folder with a `SKILL.md` that tells an agent *how* to
approach a class of task — not *what tool* to call. Skills load on demand, so they cost
nothing until a task matches.

## Active skills

| Skill | What it solves |
| --- | --- |
| [`dsh-ssh-git-setup`](skills/dsh-ssh-git-setup/SKILL.md) | Passwordless GitHub access for git by decoupling **transport** (network/proxy) from **authentication** (SSH keys). Eight areas: key generation and permissions, `ssh.github.com:443` configuration, HTTPS→SSH remote migration, retiring HTTPS-era config, proxy interaction, three-stage verification, symptom-first troubleshooting, and key lifecycle security. Detail lives in `references/`. |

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

retired/
  <skill-name>/
    SKILL.md          # the retired skill, unchanged
    RETIRED.md        # why it was retired, what replaced it, what is now wrong
```

`name` must be kebab-case and match the directory name.

## Notes on scope

These skills encode workflows validated on a specific DSH setup (Windows, DSH
`0.2.1-rc.2`). Where a step depends on the environment — a proxy, a plugin version, a
CLI — the skill says so rather than assuming it. Treat paths, ports, and package
versions as defaults to verify, not as constants.

No skill in this repository contains a private key, token, or credential. Skills
describe *how* to generate and protect a key; they never embed one.

## License

MIT — see [LICENSE](LICENSE).
