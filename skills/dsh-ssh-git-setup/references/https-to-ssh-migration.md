# HTTPS → SSH migration checklist

A reproducible sequence, derived from migrating real machines. Each step has a
verification so a failure is caught at its source rather than at the end.

Run the steps in order. Do not batch them — the verification after each step is what
makes the migration debuggable.

## 0. Inventory before touching anything

```bash
git config --global --list | grep -iE 'proxy|credential|sslcainfo|url\.'
find ~ -maxdepth 5 -name .git -type d 2>/dev/null
```

For each repository found:

```bash
git -C <repo> remote -v
git -C <repo> status --porcelain | wc -l
```

Record both. The dirty-file count matters: you will verify at the end that it did
not change.

**Back up** the current values — a plain text file is sufficient:

```bash
mkdir -p ~/backups/migration
git config --global --list > ~/backups/migration/global-config.txt
git -C <repo> remote -v > ~/backups/migration/$(basename <repo>).remote.txt
cp ~/.ssh/config ~/backups/migration/ssh_config.bak
```

## 1. Keys

```bash
ls ~/.ssh/
```

- Key exists → reuse it, skip to step 2.
- No key → generate:

```bash
mkdir -p ~/.ssh && chmod 700 ~/.ssh
ssh-keygen -t ed25519 -N "" -C "you@host-ssh" -f ~/.ssh/id_ed25519
chmod 600 ~/.ssh/id_ed25519
chmod 644 ~/.ssh/id_ed25519.pub
cat ~/.ssh/id_ed25519.pub
```

**Human step:** the user adds the public key at
<https://github.com/settings/ssh/new>. The agent does not proceed past this point
until the user confirms — everything after depends on it.

Verify the fingerprint matches:

```bash
ssh-keygen -lf ~/.ssh/id_ed25519.pub
```

## 2. SSH config

Write `~/.ssh/config` with the `Host github.com` block from
`config-examples.md`.

Verify resolution — **before** testing the network, because a config typo and a
network failure look similar from the error message:

```bash
ssh -G github.com | grep -E '^(hostname|port|user|identityfile)'
```

Expect `ssh.github.com` / `443` / `git` / your key path.

## 3. Reachability

```bash
# Windows
powershell -NoProfile -Command "
foreach (\$p in @(22,443)) {
  \$t = New-Object Net.Sockets.TcpClient
  try { \$t.Connect('ssh.github.com',\$p); 'OK ' + \$p } catch { 'FAIL ' + \$p } finally { \$t.Close() }
}"
```

```bash
# Unix
for p in 22 443; do nc -z -w 5 ssh.github.com $p && echo "OK $p" || echo "FAIL $p"; done
```

Any port `OK` → skip the proxy entirely. All `FAIL` → add `ProxyCommand` per
`config-examples.md`, then re-verify.

## 4. Authentication

```bash
ssh -T git@github.com
```

Pass:

```
Hi <user>! You've successfully authenticated, but GitHub does not provide shell access.
```

Fail `Permission denied (publickey)` → the key is not on the account, or
`IdentitiesOnly` is missing and the wrong key is offered. Stop and fix before
continuing; converting remotes is pointless until auth works.

## 5. Convert remotes

For each repo from the inventory:

```bash
git -C <repo> remote set-url origin git@github.com:<owner>/<repo>.git
git -C <repo> remote get-url origin
```

Watch for mirror-prefixed remotes. A URL of the shape
`https://<mirror-host>/https://github.com/o/r.git` must become the canonical
`git@github.com:o/r.git` — the prefix is dropped, not preserved. The prefix routes
your traffic and repository paths through an operator you may not have chosen, so
dropping it is a privacy improvement as well as a correctness one. No host named in
this document is an endorsement.

Optional, to prevent future HTTPS clones:

```bash
git config --global url."git@github.com:".insteadOf "https://github.com/"
```

## 6. Retire HTTPS configuration

```bash
git config --global --unset http.proxy
git config --global --unset https.proxy
git config --global --unset credential.helper
```

Then the per-host CA pins, if a MITM proxy wrote any:

```bash
git config --global --list | grep -i sslcainfo
git config --global --unset http.https://github.com/.sslcainfo
# repeat per host shown above
```

Verify nothing remains:

```bash
git config --global --list | grep -iE 'proxy|credential|sslcainfo'
```

Empty output is the goal.

## 7. Verify transfers

Per repo, in increasing strength:

```bash
git -C <repo> ls-remote --heads origin     # remote resolution, no working-tree risk
git -C <repo> fetch origin                 # real transfer, still safe
```

Only where a pull is genuinely wanted and the tree is dirty:

```bash
git stash push -m "temp-during-verify"
git pull --ff-only
git stash pop
```

## 8. Confirm nothing was lost

Re-run the inventory and compare against step 0:

```bash
git -C <repo> status --porcelain | wc -l    # must equal the step-0 count
git -C <repo> remote -v                     # must be git@github.com:...
```

The dirty-file count matching is the proof that the migration touched configuration
only.

## Rollback

If anything is wrong, restore from the backups taken in step 0:

```bash
cp ~/backups/migration/ssh_config.bak ~/.ssh/config
git -C <repo> remote set-url origin <original URL from the .remote.txt file>
```

Restoring the global config is a line-by-line re-add of what was recorded, since
`git config --list` is not directly re-importable:

```bash
git config --global http.proxy <value from backup>
```

## Common migration mistakes

| Mistake | Consequence |
| --- | --- |
| Converting remotes before auth works | Every operation fails; harder to isolate which layer broke |
| Forgetting a mirror-prefixed remote | Still routes through a third party, and looks converted |
| Deleting the old key before the new one works | Locked out mid-rotation |
| Leaving `credential.helper` set | Harmless under SSH, but re-introduces prompts if any HTTPS path remains |
| Assuming `chmod` secured the key on Windows | ACL may still grant other users; verify with `icacls` (see `security.md`) |
| Trusting a successful TCP connect as "proxy is up" | `TIME_WAIT` residue fakes it; require a `LISTENING` line |
