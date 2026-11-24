# Security: SSH key permissions and lifecycle

The private key is the credential. Everything below exists to keep it readable by
exactly one identity — the owner — and to limit the damage when something goes
wrong.

## The one rule

**The private key's bytes never leave the file.** Not into shell output, not into a
skill, not into a script, not into a commit, not into a chat message. Only the
`.pub` file is ever displayed.

When generating a key for a user, print the public key and stop there. If a task
seems to require reading the private key, the task is wrong — redesign it around
`ssh-agent` instead.

## Permission targets

| Path | Unix mode | Windows equivalent |
| --- | --- | --- |
| `~/.ssh/` | `700` (`drwx------`) | owner-only, inheritance disabled |
| `~/.ssh/id_ed25519` | `600` (`-rw-------`) | owner-only, read+write |
| `~/.ssh/id_ed25519.pub` | `644` | readable is fine |
| `~/.ssh/config` | `600` | owner-only |
| `~/.ssh/known_hosts` | `644` | readable is fine |

## Why `chmod` is not enough on Windows

Under Git for Windows' MSYS layer, `chmod` maps onto a synthetic mode that does not
authoritatively control NTFS access. A file can display `-rw-r--r--` while its real
NTFS ACL still grants other local accounts full control — or the reverse.

The authoritative check is the ACL:

```powershell
icacls "$env:USERPROFILE\.ssh\id_ed25519"
```

A healthy result names the owning user and SYSTEM/Administrators only:

```
id_ed25519 NT AUTHORITY\SYSTEM:(F)
           BUILTIN\Administrators:(F)
           DESKTOP-XXXX\user:(F)
```

SYSTEM and Administrators are local-machine principals that already have equivalent
power (they can take ownership), so leaving them is conventional and not a
significant exposure. **Other user accounts are the problem.**

## Hardening recipe

Remove inherited permissions first, then grant only the owner.

```powershell
$key  = "$env:USERPROFILE\.ssh\id_ed25519"
$cfg  = "$env:USERPROFILE\.ssh\config"
$dir  = "$env:USERPROFILE\.ssh"

# 1. Break inheritance and drop inherited entries
icacls $dir /inheritance:r
icacls $key /inheritance:r
icacls $cfg /inheritance:r

# 2. Grant the current user full control, SYSTEM and Admins read
$me = "$env:USERDOMAIN\$env:USERNAME"
icacls $dir /grant:r "${me}:(OI)(CI)F"
icacls $key /grant:r "${me}:F"
icacls $cfg /grant:r "${me}:F"

# 3. Verify
icacls $key
```

Caveat: `SSH_AUTHORIZED_KEYS`-style flows and some backup tools run as SYSTEM. If
file-level backup fails afterward, re-add `NT AUTHORITY\SYSTEM:(F)`.

A one-liner audit that flags other-user access:

```powershell
$acl = (Get-Acl "$env:USERPROFILE\.ssh\id_ed25519").Access
$me  = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$acl | Where-Object { $_.IdentityReference -notin @($me,'NT AUTHORITY\SYSTEM','BUILTIN\Administrators') } |
  ForEach-Object { "UNEXPECTED: " + $_.IdentityReference + " = " + $_.FileSystemRights }
```

Empty output means only expected principals can read the key.

## Empty passphrase: the trade-off

`ssh-keygen -N ""` produces a key usable without interaction, which is what makes
`git push` promptless. The cost: anyone who can read the file can use the key.
That cost is only acceptable when the file permissions above actually hold.

If a passphrase is required, use an agent with a bounded cache rather than a prompt
on every operation:

```bash
eval "$(ssh-agent -s)"
ssh-add -t 3600 ~/.ssh/id_ed25519     # cached for one hour, then forgotten
```

On Windows with the OpenSSH client, the `ssh-agent` service provides the same:

```powershell
Get-Service ssh-agent | Set-Service -StartupType Automatic
Start-Service ssh-agent
ssh-add $env:USERPROFILE\.ssh\id_ed25519
```

Note: adding a key to the agent does not remove the benefit of `IdentitiesOnly` —
keep it, so only the intended key is offered.

## Key lifecycle

### One key per machine

Sharing one key across machines means revoking it revokes all of them, and the
audit log cannot tell them apart. Generate per machine, name them clearly:

```
~/.ssh/id_ed25519          # default, fine for a single-identity machine
~/.ssh/id_ed25519_work     # if you also commit as an organisation identity
```

GitHub allows multiple keys per account; both added keys are separately revocable.

### Rotation

Rotate when: a machine is decommissioned, a backup containing `~/.ssh` leaves your
control, or on a schedule you set (annually is reasonable).

```bash
ssh-keygen -t ed25519 -N "" -C "you@host-2026" -f ~/.ssh/id_ed25519.new
cat ~/.ssh/id_ed25519.new.pub            # add to GitHub
# update IdentityFile in ~/.ssh/config to the new key, test, then remove the old one
```

Order matters: **add the new key before removing the old.** Reversing it locks you
out mid-rotation.

### Compromise response

If the private key may have leaked:

1. Revoke it on GitHub immediately — <https://github.com/settings/keys>. Deletion is
   instant and global.
2. Generate a replacement, add it, verify.
3. Review the account audit log for pushes you did not make.
4. Assume the machine is compromised only if the file perms were wrong or the
   machine itself is untrusted — a correctly permissioned key on a trusted machine
   that was merely displayed in a screenshot is a false alarm, but rotating costs
   little.

## Threat model boundaries

This setup protects against:

- Other local users on the same machine reading the key
- Accidental commits of the private key blocking git operations
- Credentials appearing in shell history or `git remote -v` output (unlike
  token-in-URL)

This setup does **not** protect against:

- Malware or an attacker already running as your user account
- A compromised machine
- Someone with administrative access taking ownership of the file

Those are outside what file permissions can do. If they are in scope, the answer is
hardware-backed keys (FIDO2/`sk-ssh-ed25519`), not software keys.
