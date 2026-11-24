# Cloning repositories: read vs write

Companion to section 3b of `SKILL.md`. Covers consuming code you do not own, and the
one distinction that explains most confusion: **read access is free, write access is
decided server-side.**

## The rule

Cloning is read access. For a public repository it works with no grant, no collaborator
invite, and no authorization of your key on that repository. Your SSH key proves *who
you are*; it does not ask the target owner for permission.

Write access is different. Pushing is authorized per repository by GitHub, based on
your account's role there. No local configuration can create it.

## Read operations

All of these work on any public repository without authorization:

```bash
git clone git@github.com:<owner>/<repo>.git
git clone --depth 1 git@github.com:<owner>/<repo>.git        # shallow: history truncated
git clone --filter=blob:none --sparse git@github.com:<o>/<r>.git   # partial: fastest for browsing
git clone --branch <tag-or-branch> --depth 1 git@github.com:<o>/<r>.git
```

After cloning, `fetch` and `pull` also work:

```bash
git fetch origin
git pull --ff-only
```

Clone strategies, when to use each:

| Flag | Effect | Use when |
| --- | --- | --- |
| `--depth 1` | Only the latest commit | You want the code, not the history |
| `--filter=blob:none` | Commits and trees, blobs on demand | You want history but not every file version |
| `--filter=blob:none --sparse` | Partial clone + sparse checkout | Large repo, you need a few directories |
| `--single-branch` | One branch only | You only care about `main` |
| (none) | Full history | You will branch, blame, or bisect |

## Write operations

Requires a role on that repository. Absent it, the push fails **server-side**:

```
ERROR: Permission to <owner>/<repo>.git denied to <you>.
fatal: Could not read from remote repository.

Please make sure you have the correct access rights
```

This is correct behavior. Three things follow from it:

1. **Your key is not the problem.** The server authenticated you successfully — the
   message names *you* (`denied to <you>`), which it could only do after identifying
   you. An auth failure looks different (`Permission denied (publickey)`).
2. **Do not re-check `~/.ssh/config`.** The transport already worked.
3. **The fix is on GitHub's side**: become a collaborator, join the team, or fork.

### Telling the two failures apart

| Output | Layer | Meaning |
| --- | --- | --- |
| `Permission denied (publickey)` | SSH / auth | Key not accepted — key not on GitHub, or wrong key offered |
| `Permission to owner/repo.git denied to you` | GitHub / authorization | Key fine; you lack write role on that repo |
| `! [rejected] main -> main (fetch first)` | Git / history | Permission fine; branch is behind, non-fast-forward |
| `Repository not found` | GitHub / visibility | Private repo you cannot see, or typo'd path |

The first two are commonly confused. The word `denied` appears in both, but one names
you and the other names the key.

## Contributing to a repository you cannot push to

The standard fork flow:

```bash
# 1. Fork via the GitHub web UI, then clone YOUR fork.
#    Your key already has write access to repositories under your own account.
git clone git@github.com:<your-user>/<repo>.git
cd <repo>

# 2. Add the original as a second remote, read-only by convention.
git remote add upstream git@github.com:<owner>/<repo>.git
git fetch upstream

# 3. Work on a branch, push to your fork.
git checkout -b fix-something
git commit -am "fix: describe the change"
git push -u origin fix-something

# 4. Open a pull request: your fork's branch -> upstream's default branch.
```

Conventions that avoid mistakes:

- **`origin` = your fork** (writable), **`upstream` = original** (fetch only).
- Never `git push upstream`. If you need to, you actually want a pull request.
- Sync before starting work so the PR has no unrelated divergence:

```bash
git fetch upstream
git checkout main && git merge --ff-only upstream/main
```

- Set the default push remote so a bare `git push` goes to your fork:

```bash
git config remote.pushDefault origin
```

## Private repositories

A private repository needs an explicit grant: collaborator invite, team membership, or
organisation role. SSH authentication alone never suffices — the server checks
authorization and, without it, reports the repository as absent:

```
ERROR: Repository not found.
```

`Repository not found` for a repo you know exists almost always means **missing
authorization**, not a wrong URL. GitHub reports both identically on purpose, so it does
not disclose whether a private repository exists.

Do not waste turns changing the URL, regenerating keys, or editing `~/.ssh/config` for
this error. Ask the owner for access, or fork if it is public.

## HTTPS is a valid choice for read-only work

SSH is not mandatory for cloning. Public read-only clones carry no credentials, so HTTPS
is often simpler — especially on a throwaway machine, a CI container, or somewhere you
would rather not install a key:

```bash
git clone https://github.com/<owner>/<repo>.git
```

| Situation | Prefer |
| --- | --- |
| You need to push | SSH |
| You clone the same repos daily and want no prompts | SSH |
| One-off read of a public repo | HTTPS |
| Ephemeral container / CI | HTTPS, or a deploy key scoped to one repo |
| Corporate network that inspects TLS | Whichever your policy permits |

Mixing both across different repositories is normal. Note that enabling
`url..insteadOf` rewrites applies the choice globally and removes the ability to mix.

## Reading does not require any setup from sections 1–3

If you are only consuming code, none of the migration steps apply. You can clone, read,
and delete without touching `~/.ssh/config`, `git config`, or any remote URL.

Sections 1–3 exist to fix **your own** repositories: to stop prompts on push, and to
retire HTTPS-era configuration that breaks TLS verification. They are not prerequisites
for reading other people's code.
