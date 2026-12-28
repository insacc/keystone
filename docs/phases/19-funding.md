# Phase 19 — Funding

Help › Buy Me a Coffee and the command bar open a new Keystone tab for a
one-time tip. The README and GitHub Sponsor configuration use the same
[Stripe Payment Link](https://buy.stripe.com/fZu5kEaikeInaE22mM4AU00). Stripe suggests US$5
and lets supporters edit the amount. Checkout may also offer local currency.
Keystone needs no Stripe API key.

## Verification

Run `swift test --package-path Packages/Extras --filter fundingOpensStripeInANewTab`
and `scripts/check.sh`.

1. Open a page, choose Help › Buy Me a Coffee and confirm the original tab stays open.
2. Search for “donate” in the command bar and run the same command.
3. Follow the README link. Confirm each route opens “Support Keystone” with
   an editable US$5 preset. No payment is required for this check.
4. Once the default branch contains `.github/FUNDING.yml`, confirm the GitHub
   Sponsor button opens the same checkout. Check Settings › General › Features ›
   Sponsorships if the button is missing.

## Remaining work

Verify the published GitHub button and the menu in a packaged build after release.
No shared API requests.
