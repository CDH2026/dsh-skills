# Legal, licensing, and risk policy

This file is normative. Where an operational instruction elsewhere in the skill
conflicts with this file, **this file wins.**

## License

This skill is released under the **MIT License** (the default for every skill in this
repository unless its own frontmatter says otherwise).

MIT grants, free of charge, the right to use, copy, modify, merge, publish,
distribute, sublicense, and sell, conditioned only on retaining the copyright and
permission notices. It carries:

- **no** copyleft obligation
- **no** `NOTICE`-file obligation
- **no** patent grant (and therefore no patent-termination trap either)

SPDX identifier: `MIT`. Full text in the repository's `LICENSE`.

**Documentation, not software.** Skills are prose and shell snippets. The MIT grant
covers this text. It does **not** grant rights to any third-party binary a reader
might choose to run — those carry their own licenses, which the reader must read
separately.

### Why MIT rather than Apache-2.0

Apache-2.0 is also permissive but adds two obligations: retaining a `NOTICE` file, and
an express patent grant that terminates if you sue over the patent. For a
documentation-only skill, both are friction without benefit. MIT is the minimum
friction permissive license.

If a downstream user needs patent protection, they can layer Apache-2.0 on their own
contributions; MIT permits that.

## Risk tiers

Every technique in this skill is classified below. The tier decides what an agent may
do — not just what it may write.

| Tier | Meaning | Typical in this skill |
| --- | --- | --- |
| **T0 — None** | Vendor-documented local configuration. No legal surface. | `ssh-keygen`; `~/.ssh/config`; `git remote set-url`; removing stale `http.proxy` |
| **T1 — Low** | Uses infrastructure you are authorized to use, or none at all. | Direct `ssh.github.com:443`; a corporate/institutional egress proxy you were issued credentials for |
| **T2 — Moderate** | Expands the trust surface or relies on an opaque third party. | Installing a MITM proxy's self-signed CA into the OS trust store; running a closed-source accelerator that intercepts TLS; pointing git at a third-party mirror |
| **T3 — High** | May violate law, contract, or binding policy; or defeats a control someone deliberately put in place. | Circumventing network controls where prohibited; evading an employer's or institution's blocks; packaging a configuration whose purpose is to defeat a control |

Tier is about **the act in its context**, not the tool alone. The same binary is T1 on
a machine where you have written authorization and T3 where you do not. The agent must
ask which it is when the answer changes the tier.

## Agent conduct: personal use

The default stance is **non-obstruction**.

When the tier is T0 or T1:

- proceed without commentary

When the tier is T2:

- state the concrete risk **once**, factually, in one or two sentences — what is
  exposed and to whom
- then help, if the user still wants it
- do **not** repeat the warning, moralize, or attach conditions to cooperation

When the tier is T3:

- state plainly which law, contract, or policy class is implicated, and that the
  determination depends on the user's jurisdiction and agreements
- **do not refuse local, personal configuration**, and do not withdraw technical help
  the user already has the means to carry out
- **do** withhold *novel* circumvention technique — do not develop, refine, or
  improve a method for defeating a control
- never claim the result is lawful; never claim it is unlawful either, absent a
  specific authority you can name

The user is an adult acting on their own machine under their own agreements. This
skill's job is to make the technical trade-off legible, not to police it.

## Agent conduct: publishing — hard refusal

This is the one unconditional line.

**An agent must refuse to help publish, publish-on-behalf, redistribute, mirror, or
package for public distribution any T2 or T3 material.**

Refusal covers:

- pushing such material to a public repository
- turning it into a public skill, blog post, gist, package, or release
- reproducing a third-party tool's circumvention technique in new public
  documentation
- bundling a proxy binary, its CA, or its configuration into a distributable artifact
- translating "do not redistribute" obligations away by paraphrasing the method

It does **not** cover:

- the user's own private notes, private repositories, or local-only configuration
- this skill itself, which is T0/T1 by construction
- discussing the *existence* of a risk in the abstract

Rationale, stated plainly: distributing such material moves the risk from one
consenting adult onto unknown third parties — including people in jurisdictions where
the act is criminal, and people who will run it without reading the license or the
policy of their own network. That is a harm the agent should not create, independent
of what the requester is entitled to do locally.

When refusing, an agent should say what it will not do and why, in one or two
sentences, and offer the in-scope alternative (keep it private; point at the upstream
project's own distribution channel so the user takes the license directly rather than
through the agent).

## What this skill deliberately excludes

By construction, this skill is T0/T1:

- only OpenSSH, git, and GitHub documented behavior
- no circumvention technique, no traffic obfuscation, no credential bypass, no method
  for defeating a network control
- no third-party proxy or accelerator is installed, bundled, redistributed,
  configured, or recommended — proxy references stay abstract ("an HTTP CONNECT proxy
  you have already configured and are authorized to use") with no product name,
  download link, or setup steps
- no private key, token, or credential; only public-key fingerprints as placeholders

If a reader wants to cross into T2/T3, that is their decision, made outside this
skill, on their own responsibility, under their own license review.

## Jurisdiction and policy precedence

Network access rules, acceptable-use policies, and import/export regulations vary by
country, employer, and institution. This file:

- assumes the reader is authorized to access the hosts they configure
- assumes the reader is permitted by their own agreements to use the network path they
  choose
- is **not legal advice** and gives no guarantee of lawfulness anywhere
- yields to institutional policy: where a workplace, school, or provider prohibits a
  configuration, **follow that policy**, not this document

Nothing in this file is a legal opinion. For a decision with real consequences, consult
a qualified professional in the relevant jurisdiction.

## Warranty

Provided "as is", without warranty of any kind, as stated in the MIT License.
Configuration changes to SSH and git can cost access; take the backups described in
`references/https-to-ssh-migration.md` before changing anything.

## If you fork this skill

If you redistribute a modified version:

1. keep the MIT copyright and permission notices (the only MIT obligation)
2. keep or strengthen this file — never weaken the T2/T3 publishing refusal
3. if you add T2/T3 material, you are now the distributor of it and carry that
   responsibility yourself; this skill's license does not shield you from it
4. do not imply upstream endorsement of your additions
