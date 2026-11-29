# Security policy

## Report a vulnerability

Please report security problems privately, through GitHub private
vulnerability reporting:

1. Open the [Security tab](https://github.com/suppakorn-tae/cre-website/security) of this repository.
2. Choose **Report a vulnerability** (or go straight to
   [the new advisory form](https://github.com/suppakorn-tae/cre-website/security/advisories/new)).
3. Say what you found, how to reproduce it, and what an attacker could do with it.

Do not open a public issue or pull request for a vulnerability, and do not
put details in a commit message. Only the maintainers can read a private
report.

Please test only against your own local copy of the stack
([docs/runbooks/dev.md](docs/runbooks/dev.md)), never against
`conriskexpert.com` or other people's data.

## What happens next

| Step | Within |
| --- | --- |
| We confirm we got your report | 5 working days |
| We tell you whether we accept it, and its severity | 10 working days |
| We fix or mitigate it | the time frames in [policies.md](docs/security/policies.md#time-frames): 7 days for critical, 14 for high, 30 for medium, 90 for low |

We keep you updated in the advisory until it is fixed, then publish the
advisory with credit to you, unless you ask us not to name you.

## Supported versions

Only the latest release gets security fixes. Releases are the `v*` tags of
this repository, listed under
[Releases](https://github.com/suppakorn-tae/cre-website/releases). A fix
ships as a new patch release; older releases are not patched.

## Scope

In scope: the api, worker and migrate binaries (`backend/`), the web app
(`web/`), the OpenAPI contract (`contracts/`), the deploy files (`deploy/`)
and the CI and release workflows (`.github/`).

Out of scope: problems in third-party services (Google sign-in, Brevo, the
hosting provider), denial of service by flooding, and reports from automated
scanners with no working example.
