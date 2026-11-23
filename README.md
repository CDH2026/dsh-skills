# dsh-skills

Reusable [Agent Skills](https://agentskills.io) for **DeepSeek Harness (DSH)**.

Each skill is a self-contained folder with a `SKILL.md` that tells an agent *how* to
approach a class of task — not *what tool* to call. Skills load on demand, so they cost
nothing until a task matches.

## Skills

| Skill | What it solves |
| --- | --- |
| [`github-work-combo`](skills/github-work-combo/SKILL.md) | Reading vs. writing GitHub in the same task. Reads go through the `github_*` tools (host-side, sandbox-TLS-proof); writes go through shell `git`. Covers prerequisites (plugin + proxy), the fact that the two channels never share configuration, TLS certificate failures from MITM proxies, non-interactive push, and read-only mirrors. |

## Install

Skills live in your DSH skills directory. Copy a skill folder there:

```bash
# Linux / macOS
cp -r skills/github-work-combo ~/.dsh/skills/

# Windows (PowerShell)
Copy-Item -Recurse skills\github-work-combo "$env:USERPROFILE\.dsh\skills\"
```

Restart DSH, then the skill appears in the session catalog and can be invoked by name.

## Layout

```
skills/
  <skill-name>/
    SKILL.md          # required: frontmatter (name, description) + instructions
    references/       # optional: long-form docs split out of the body
    scripts/          # optional: helper scripts
    assets/           # optional: templates, images
```

`name` must be kebab-case and match the directory name.

## Notes on scope

These skills encode workflows validated on a specific DSH setup (Windows, DSH `0.2.1-rc.2`).
Where a step depends on the environment — a proxy, a plugin version, a CLI — the skill says so
rather than assuming it. Treat paths, ports, and package versions as defaults to verify, not
as constants.

## License

MIT — see [LICENSE](LICENSE).
