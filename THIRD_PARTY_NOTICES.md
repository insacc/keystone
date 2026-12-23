# Third-party notices

Keystone's own code is under the [Mozilla Public License 2.0](LICENSE). It
builds on the projects below, each under its own license. Versions are the
ones pinned in this repository.

## Bundled in the app

| Project | Version | License | Used for |
|---|---|---|---|
| [Chromium Embedded Framework](https://bitbucket.org/chromiumembedded/cef) (CEF) | 158.0.7 (`cef.version`) | BSD 3-Clause | Renders web pages (EngineKit) |
| [Chromium](https://www.chromium.org/) | 158.0.8127.108, inside CEF | BSD 3-Clause, plus the licenses of its own third-party code | The browser engine |
| [Sparkle](https://sparkle-project.org/) | 2.11.0 | MIT | Updates (Release builds) |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | 7.12.1 | MIT | SQLite storage (BrowserCore) |
| [adblock-rust](https://github.com/brave/adblock-rust) | 0.13.7 | MPL-2.0 | Ad and tracker blocking (Protection) |

**Chromium's own notices.** Chromium includes hundreds of third-party
components. CEF's binary distribution lists them all in `CREDITS.html`: after
`scripts/fetch-cef.sh` it is at `Vendor/cef/current/CREDITS.html`.

**In the app.** Every build carries these notices in
`Keystone.app/Contents/Resources/Acknowledgements`, opened from
Help › Open-Source Licenses. `scripts/bundle-licenses.sh` copies them there:
the index page and license texts in `App/Licenses/`, Keystone's `LICENSE`,
and CEF's `LICENSE.txt` and `CREDITS.html`. When a dependency changes, update
`App/Licenses/` with it.

**Codecs.** Keystone uses CEF's official Standard build, unmodified, which
contains only royalty-free codecs. Its FFmpeg is under the LGPL 2.1, inside
the separate CEF framework. AAC audio is decoded by macOS (AudioToolbox), not
by code shipped with Keystone.

### Rust crates compiled into the adblock library

From `Packages/Protection/AdblockFFI/Cargo.lock`, normal and build
dependencies only:

| License | Crates |
|---|---|
| MIT or Apache-2.0 | addr, arrayvec, base64, bitflags, displaydoc, either, idna, idna_adapter, itertools, itoa, percent-encoding, proc-macro2, psl, psl-types, quote, regex, regex-automata, regex-syntax, rustc-hash, rustc_version, semver, serde, serde_core, serde_derive, serde_json, smallvec, stable_deref_trait, syn, thiserror, thiserror-impl, utf8_iter, utf_types |
| MIT or Apache-2.0, and Unicode-3.0 | unicode-ident |
| MIT | seahash, synstructure, zmij |
| Apache-2.0 | flatbuffers |
| Unicode-3.0 | icu_collections, icu_locale_core, icu_normalizer, icu_normalizer_data, icu_properties, icu_properties_data, icu_provider, litemap, potential_utf, tinystr, writeable, yoke, yoke-derive, zerofrom, zerofrom-derive, zerotrie, zerovec, zerovec-derive |
| Unlicense or MIT | aho-corasick, memchr |
| MPL-2.0 | adblock |

To list them again after a dependency change:

```sh
cd Packages/Protection/AdblockFFI && cargo metadata --format-version 1 --locked
```

## Downloaded at runtime, not bundled

| Data | License |
|---|---|
| [EasyList and EasyPrivacy](https://easylist.to/) filter lists | GPL-3.0-or-later or CC BY-SA 3.0-or-later (dual) |

Keystone downloads these lists on first use and keeps them in the user's
data folder; they are not part of the source or the app.

## Trademarks

Keystone is an independent project and is not affiliated with The Browser
Company, Google or the Chromium project. "Arc", "Chrome" and "Chromium" are
trademarks of their owners; Keystone uses the names only to describe
compatibility, such as importing from Arc and Chrome.
