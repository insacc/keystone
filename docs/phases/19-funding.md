# Phase 19 — Funding and release notes

Help › Buy Me a Coffee and the command bar open a new Keystone tab for a
one-time tip. The README and GitHub Sponsor configuration use the same
[Stripe Payment Link](https://buy.stripe.com/fZu5kEaikeInaE22mM4AU00). Stripe suggests US$5
and lets supporters edit the amount. Checkout may also offer local currency.
Keystone needs no Stripe API key.

## What’s New

Extras opens a native window when the first browser window becomes main.
It records the marketing version in user defaults only after the changelog
appears. Rebuilds and previously seen versions do not reopen it. The UI tour
skips automatic presentation. Help › What’s New in Keystone and command bar
search for “changelog” reopen the window. Its coffee button runs the same
command as Help › Buy Me a Coffee.

When preparing a release, move the previous highlights to a numbered entry
in `Packages/Extras/Sources/Extras/ChangelogView.swift` and write the new
highlights there. The header reads the app version from the bundle.

## Verification

Run `swift test --package-path Packages/Extras`
and `scripts/check.sh`.

1. Open a page, choose Help › Buy Me a Coffee and confirm the original tab stays open.
2. Search for “donate” in the command bar and run the same command.
3. Follow the README link. Confirm each route opens “Support Keystone” with
   an editable US$5 preset. No payment is required for this check.
4. Once the default branch contains `.github/FUNDING.yml`, confirm the GitHub
   Sponsor button opens the same checkout. Check Settings › General › Features ›
   Sponsorships if the button is missing.
5. Start a previously unseen version. Check the changelog in light and dark
   appearances, then dismiss it and relaunch. It should stay closed. Open it
   again through Help or the command bar and test the coffee button.
6. Launch a different, unseen marketing version. Confirm the window opens
   once. Returning to the earlier version should leave it closed.

## Remaining work

Verify the published GitHub button and the first launch of the packaged update after release.
No shared API requests.
