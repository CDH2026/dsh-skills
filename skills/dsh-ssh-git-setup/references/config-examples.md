# `~/.ssh/config` examples

Annotated variants. Pick the one that matches your network, then delete the rest.

## Minimal: direct connection, port 443

No proxy. The right starting point — add a proxy only after proving direct access
fails.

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

## With a proxy (HTTP CONNECT bridge)

Only when TCP to `ssh.github.com:443` fails. Requires a bridging binary because SSH
does not speak HTTP proxies.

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
    # Native path required: ProxyCommand runs outside a shell, so MSYS paths such
    # as /usr/bin/connect.exe do not resolve.
    ProxyCommand "C:/Program Files/Git/mingw64/bin/connect.exe" -H 127.0.0.1:7810 %h %p
```

Common bridge binaries:

| Binary | Typical location | Invocation |
| --- | --- | --- |
| `connect.exe` | Git for Windows MSYS `mingw64/bin` or `usr/bin` | `-H host:port %h %p` |
| `ncat` | Nmap install | `--proxy host:port --proxy-type http %h %p` |
| `socat` | standalone | `- PROXY:host:port:%h:%p,proxyport=PORT` |

## Both blocks (alias + explicit test target)

Lets `ssh -T git@github.com` and `ssh -T git@ssh.github.com` behave identically,
which makes isolation testing simpler.

```sshconfig
Host github.com
    HostName ssh.github.com
    Port 443
    User git
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
    PreferredAuthentications publickey
    StrictHostKeyChecking accept-new

Host ssh.github.com
    HostName ssh.github.com
    Port 443
    User git
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
    PreferredAuthentications publickey
    StrictHostKeyChecking accept-new
```

## Multiple identities (work + personal)

Order matters: OpenSSH keeps the **first** obtained value for each parameter, and
matching stops at the first `Host` block whose pattern matches.

```sshconfig
# Personal: default
Host github.com
    HostName ssh.github.com
    Port 443
    User git
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes

# Work: separate host alias, separate key
Host github-work
    HostName ssh.github.com
    Port 443
    User git
    IdentityFile ~/.ssh/id_ed25519_work
    IdentitiesOnly yes
```

Use the work alias in the remote URL:

```bash
git clone git@github-work:org/repo.git
```

`IdentitiesOnly yes` is essential here — without it the client offers the personal
key to the work account and GitHub may pick the wrong one or refuse.

## Verify what OpenSSH actually resolved

```bash
ssh -G github.com | grep -E '^(hostname|port|user|identityfile|proxycommand)'
```

Sample correct output:

```
hostname ssh.github.com
port 443
user git
identityfile ~/.ssh/id_ed25519
```

If `hostname` shows `github.com`, the block is not matching. Typical causes:

- A `Host *` block appears earlier in the file and wins
- The block is inside an `Include`d file that is not reachable
- Windows line endings (CRLF) — OpenSSH on Windows tolerates them, but some older
  builds mis-parse the first line after a CRLF; save as LF if parsing looks odd

## Where the config lives

| Platform | Path |
| --- | --- |
| Windows | `C:\Users\<user>\.ssh\config` |
| macOS / Linux | `~/.ssh/config` |

On Windows, `~` in `IdentityFile` is expanded by OpenSSH to the user profile, so
`IdentityFile ~/.ssh/id_ed25519` works regardless of the shell.

## Testing without editing the file

Override per-invocation instead of editing:

```bash
# bypass the proxy for one call
ssh -T -o ProxyCommand=none git@github.com

# test port 22 through the github.com alias
ssh -T -o HostName=github.com -o Port=22 git@github.com

# point at a different key
ssh -T -o IdentitiesOnly=yes -o IdentityFile=~/.ssh/id_ed25519_work git@github.com
```

These make it possible to isolate a cause without risking a broken config file.
