# Third-party parts

The MIT licence in [LICENSE](../LICENSE) covers the code of Athren Recall. These parts have their own licence.

## In this repository

| Part | Files | Licence |
| --- | --- | --- |
| Inter and JetBrains Mono, Latin cuts as Google Fonts serves them | `Resources/Fonts/*.woff2` | SIL Open Font License 1.1, [OFL.txt](../Resources/Fonts/OFL.txt) |
| Interface icons: Lucide, some of them from Feather, as re-exported by Rune Icons | `Resources/Rune/*.svg` | ISC and MIT, [LICENSE-lucide](../Resources/Rune/LICENSE-lucide). Rune Icons: Apache 2.0, [LICENSE](../Resources/Rune/LICENSE) |
| Website marks from Simple Icons 13.21.0 | `Resources/Sites/*.svg` | CC0, [LICENSE.md](../Resources/Sites/LICENSE.md). The marks belong to their owners. [SOURCES.md](../Resources/Sites/SOURCES.md) |
| The Rust logo, © Rust Foundation | `Resources/Sites/rust.svg` | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |

Doug, the mascot in `App/DougPoses.swift`, was designed by Athren. His outlines were rendered with [bible-strong-avatar-lab](https://github.com/smontlouis/bible-strong-avatar-lab), a program under AGPL-3.0. Its README says that what you make with it is yours and that exported pictures carry no licence obligation. None of its code is here or in the app.

`docs/demo.webp` was drawn for this page. The people, messages, posts and pages in it are made up. App icons, system symbols and the system font belong to Apple or to the makers of those apps, and the names and marks of WhatsApp, Gmail, LinkedIn, Chrome, Ghostty, X, Figma and Claude Code to their owners. They show where the app works. None of these companies made or endorsed it. Material icons in the drawn pages: Apache 2.0.

## Downloaded by the app

| Part | Licence |
| --- | --- |
| The ranking model, named by its hash in `Resources/Rerank.json`: [syntriq/lupe-multilingual-reranker-small](https://huggingface.co/syntriq/lupe-multilingual-reranker-small), fine-tuned to pick references for a draft and converted to Core ML | Apache 2.0, [LICENSE-reranker](../Resources/LICENSE-reranker). It builds on [jhu-clsp/mmBERT-small](https://huggingface.co/jhu-clsp/mmBERT-small), under MIT |

The model's weights are not in this repository.

## Built into the app from source

Cargo downloads the crates named in `Cargo.lock`. `Scripts/build.sh` collects the licence text of each of them into `ThirdParty.txt` inside the app (`Scripts/notices.py`) and stops when one has none.

| Part | Licence |
| --- | --- |
| SQLCipher Community Edition, © Zetetic LLC | BSD style, [LICENSE-sqlcipher](../Resources/LICENSE-sqlcipher) |
| SQLite, inside SQLCipher | Public domain |
| LibTomCrypt, inside the SQLCipher crate | Public domain |
| Rust crates | MIT, Apache 2.0, BSD, Unicode and others, each in `ThirdParty.txt` |
