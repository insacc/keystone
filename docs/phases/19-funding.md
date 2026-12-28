# Phase 19 — Funding

Once enabled, the Extras command opens the funding page in a new Keystone tab.
It shares the Help menu and command bar registration. No payment details pass
through the command.

## Remaining work

The command stays hidden until the maintainer supplies a public payment URL.
Use that URL in Extras and the README. Set `custom` in `.github/FUNDING.yml`
for a Stripe Payment Link or `buy_me_a_coffee` for a creator username.

## Verification

Run `swift test --package-path Packages/Extras --filter fundingOpensTheProfileInANewTab`
and `scripts/check.sh`.

1. Start with a page open. Choose Help › Buy Me a Coffee and check that the
   funding page opens in a new tab and the original page remains open.
2. Search for “donate” in the command bar and run the same command.
3. Check that the README link and GitHub Sponsor button lead to the same recipient.
   The Sponsor button requires Sponsorships enabled in the repository settings
   and the funding file on the default branch.

No shared API requests.
