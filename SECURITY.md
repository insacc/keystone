# Security policy

Keystone is a web browser, so security problems matter even in pre-alpha.
Thank you for reporting them responsibly.

## Reporting a vulnerability

Report it privately through GitHub:
[Security → Report a vulnerability](https://github.com/insacc/keystone/security/advisories/new).
Do not open a public issue, pull request or discussion for it.

Please include:

- the Keystone version (Keystone → About Keystone) and macOS version;
- what an attacker can do, and what they need (a malicious page, a local
  account, a crafted file);
- steps or a proof of concept to reproduce it.

You can expect an acknowledgement within a week. We will keep you updated
while we work on a fix, and credit you in the release notes unless you would
rather stay anonymous.

## What is in scope

- Keystone's own code: the app, its modules under `Packages/` and its
  release and update pipeline (signing, notarization, Sparkle updates).
- How Keystone uses Chromium (CEF), for example settings that weaken site
  isolation or the sandbox.

Bugs in Chromium itself go to the
[Chromium security team](https://www.chromium.org/Home/chromium-security/reporting-security-bugs/).
Keystone picks up their fixes by moving to a newer CEF build; tell us if a
fixed Chromium issue still affects the current Keystone release.

## Supported versions

Only the latest release gets security fixes. Installed copies update
themselves through Sparkle.
