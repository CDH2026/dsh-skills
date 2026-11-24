# Troubleshooting: SSH + Git on Windows/DSH

Symptom-first lookup. Error strings are quoted verbatim so they can be matched
exactly against what the terminal prints.

## Diagnostic order

Stop at the first layer that explains the failure. Skipping straight to the last
step wastes turns.

1. **Effective config** — `ssh -G github.com` prints what OpenSSH actually resolved
   after reading `~/.ssh/config`. Most "my config is ignored" reports end here.
2. **TCP reachability** — is the port open at all?
3. **Handshake** — `ssh -T -v git@github.com`, read where it stops.
4. **Bypass the proxy** — `ssh -T -o ProxyCommand=none git@github.com`. Splits
   "GitHub is unreachable" from "the proxy bridge is broken".

## Error → cause → fix

### `git@ssh.github.com: Permission denied (publickey).`

**Cause:** the transport works and GitHub rejected the key. Either the public key is
not registered on the account, or the wrong key was offered.

This is a *good* error: it proves the network path is healthy.

**Fix:**

```bash
ssh -T -v git@github.com 2>&1 | grep -i 'offering\|accepted\|identity'
ssh-keygen -lf ~/.ssh/id_ed25519.pub    # fingerprint must match github.com/settings/keys
```

Check `IdentitiesOnly yes` is present. Without it the client offers every key in
the agent and GitHub disconnects after too many attempts.

### `Connection closed by UNKNOWN port 65535` + `failed to begin relaying via HTTP`

Full output often looks like:

```
ERROR: Unexpected http response: ''.
FATAL: failed to begin relaying via HTTP.
Connection closed by UNKNOWN port 65535
```

**Cause:** `ProxyCommand` (`connect.exe`) ran, connected to the proxy port, sent
`CONNECT`, and received an empty response. The proxy port has no live service.

**This error is about the proxy, never about SSH or GitHub.**

**Fix:** prove whether anything is listening.

```bash
netstat -ano | grep ':7810'
```

Read carefully:

- A line with `LISTENING` → service is up; the problem is the protocol (wrong port,
  wrong proxy type).
- Only `TIME_WAIT` / `ESTABLISHED` lines and **no** `LISTENING` → nothing is
  serving that port. The proxy is down.

A `TIME_WAIT` entry can make a naive TCP connect *appear* to succeed, which is why
the error says "unexpected response" rather than "connection refused". Do not
conclude the proxy works from a successful `TcpClient.Connect` alone.

**Resolution:** start the proxy, or remove the `ProxyCommand` line and go direct.

### `ssh: connect to host ssh.github.com port 443: Connection timed out`

**Cause:** port blocked by a firewall, or the host is unreachable.

**Fix:** try the alternative ports.

```bash
# port 22 via the github.com alias
ssh -T -o "HostName=github.com" -o "Port=22" git@github.com
```

If 443 fails and 22 works, prefer 22. If both fail, a proxy is genuinely required —
see section 5 of the main skill.

### `ssh: Could not resolve hostname <name>`

**Cause:** `HostName` typo, or a `Host` alias used inconsistently.

**Fix:**

```bash
ssh -G github.com | grep -E '^(hostname|port|user)'
```

The output shows the resolved values. If `hostname` is not `ssh.github.com`, the
`Host github.com` block is not matching — usually a typo or an earlier overriding
`Host *` block.

Watch for ordering: **OpenSSH uses the first obtained value for each parameter.**
A `Host *` block placed above your specific block silently wins.

### Git still prompts for username/password

**Cause:** at least one remote is still an HTTPS URL, or a credential helper is
intercepting.

**Fix:**

```bash
git -C <repo> remote -v
git config --global --list | grep -i credential
git config --global --get-regexp 'url\..*\.insteadOf'
```

Every `origin` must read `git@github.com:...`. If any shows `https://`, convert it
(main skill section 3).

### `Bad owner or permissions on ~/.ssh/config` (Unix/macOS)

**Cause:** the file or directory is group/world-writable.

**Fix:**

```bash
chmod 700 ~/.ssh
chmod 600 ~/.ssh/config ~/.ssh/id_ed25519
chmod 644 ~/.ssh/id_ed25519.pub ~/.ssh/known_hosts
```

On Windows this specific message does not appear — OpenSSH for Windows is more
lenient — but the underlying permission problem still exists. See `security.md`.

### `Warning: Permanently added 'ssh.github.com' (ED25519) to the list of known hosts.`

**Not an error.** First-contact host key recording under
`StrictHostKeyChecking accept-new`.

If `known_hosts` line 1 previously held a different key for that name, OpenSSH
aborts with `REMOTE HOST IDENTIFICATION HAS CHANGED`. That is a genuine warning:
verify the fingerprint against GitHub's published values before removing the stale
entry.

### `fatal: could not read Username for 'https://github.com'`

**Cause:** an HTTPS remote is being used in an environment with no credential
helper and no TTY.

**Fix:** convert the remote to SSH. If HTTPS is unavoidable, inject a token
non-interactively:

```bash
AUTH=$(printf 'x-access-token:%s' "$TOKEN" | base64 -w0)
git -c http.extraHeader="Authorization: Basic $AUTH" push origin main
```

Token-in-URL (`https://TOKEN@github.com/...`) works but leaks into shell history and
`git remote -v` output. Avoid it.

### `schannel: the certificate chain is incomplete`

**Cause (HTTPS only):** git is pinned to a MITM proxy's self-signed CA via
`http.<url>.sslcainfo`, but the proxy's MITM mode is off, so the server presents its
real certificate.

**This error cannot occur under SSH** — SSH does not use the TLS trust store. Its
presence means an HTTPS remote or HTTPS fetch is still in play.

List and remove the pins:

```bash
git config --global --list | grep -i sslcainfo
git config --global --unset http.https://github.com/.sslcainfo
```

### `schannel: the revocation status is unknown`

**Cause (HTTPS only):** the revocation check cannot complete through the current
network path.

**Workaround, not a fix:** `git -c http.sslBackend=openssl ...`. Under SSH this is
moot.

## Verifying a fix actually fixed it

A single `ssh -T` success does not prove repositories work. Run all three:

```bash
ssh -T git@github.com                              # auth
git -C <repo> ls-remote --heads origin             # remote resolution
git -C <repo> fetch origin                         # real transfer
```

`fetch` is the safe one to run with a dirty tree — it does not touch the working
copy.
