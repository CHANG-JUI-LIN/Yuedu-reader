# Contributing to yuedu

Thanks for contributing! Here is how to get started.

## Pull Request Process

1. Fork the repo and create a feature branch from `main`.
2. Make your changes. Follow the project conventions below.
3. Build and verify locally. `scripts/sim.sh` picks a working Xcode and simulator on your machine
   (`bash scripts/sim.sh doctor` explains its choice); run tests through `scripts/xctest.sh`:
   ```bash
   export DEVELOPER_DIR="$(bash scripts/sim.sh xcode)"
   xcodebuild -project Yuedu-Reader.xcodeproj -scheme Yuedu-Reader -destination "$(bash scripts/sim.sh dest)" build
   scripts/xctest.sh -- -only-testing:'yuedu appTests/<TestClass>'
   ```
4. Open a PR with a clear title and description.
5. Keep PRs focused — one logical change per PR.

## Code Conventions

- **SwiftUI views**: Use `DSColor`, `DSFont`, `DSSpacing` design tokens.
- **Localization**: Every user-facing string must use `localized("Key")`. Add the key to every `Resources/*.lproj` folder (`zh-Hant`, `zh-Hans`, `en`, `ja`, `ko`): `Localizable.strings` for app text, `InfoPlist.strings` for `Info.plist` text such as permission prompts. On macOS, `ruby scripts/check_localizations.rb` reports any key a language is missing; CI runs it on pull requests that change `.strings` files.
- **Source layout**: Swift sources live under `Modules/` (`Core/` domain logic, `Services/`, `Features/` SwiftUI screens, `SharedUI/`) and `Targets/`; dropping a file into a folder adds it to the target. `AGENTS.md` has the full map and the project rules.
- **Singletons**: Prefer dependency injection via `@Environment` and `AppDependencies`. Only use singletons for caches and shared managers.
- **File size**: Split files that exceed ~800 lines. Extract reusable components.
- **Comments**: Comment *why*, not *what*. Use `// MARK: - Section` for organization.
- **Language**: Commit messages and documentation in English. Comments may be in Chinese where domain terms are clearer.

## Licensing of contributions

By submitting a contribution, you agree to license it under the Mozilla Public License 2.0 and confirm that you have the right to do so. Do not submit code, assets, or other material whose license is incompatible with this project. Third-party material must retain its original notices.

The official Yuedu names, app icon, logo, screenshots, and other brand assets are not licensed for reuse by publicly redistributed modified builds. See [TRADEMARKS.md](TRADEMARKS.md).

## You do not need to know CoreText to contribute

Yuedu has several contribution areas that do not require working on the rendering engine:

- UI polish: SwiftUI screens, Settings, Library, Table of Contents, reader controls.
- Documentation: README, screenshots, usage notes, EPUB compatibility notes.
- EPUB testing: try different EPUB files and report rendering issues with screenshots.
- Localization: improve Traditional Chinese, Simplified Chinese, English, Japanese, and Korean strings.
- Sync and import workflows: WebDAV, OPDS, file import, and error messages.
- Accessibility: VoiceOver labels, Dynamic Type, contrast, and larger touch targets.

CoreText-related changes are welcome, but they should be small, focused, and tested with EPUB regression samples.

## Reporting EPUB rendering bugs

Please use the [EPUB rendering bug template](.github/ISSUE_TEMPLATE/epub_rendering_bug.yml) when reporting layout issues. Include:

- Screenshot from Yuedu Reader
- Screenshot from Apple Books if possible
- EPUB version or type if known
- Chapter/page/spine location
- Expected behavior and actual behavior

Do not upload copyrighted books publicly. A minimal sample EPUB is preferred.

## Areas That Need Help

- Test coverage (unit + UI tests)
- Accessibility (VoiceOver, Dynamic Type)
- iPad multi-window and Stage Manager support
- EPUB CSS property support (shorthand margins, margin-right)
- Vertical writing improvements (selection, link interaction)
- EPUB regression samples
- EPUB rendering bug reports
- UI polish for Settings / TOC / reader controls
- Localization
- WebDAV / OPDS testing
- Documentation and screenshots

## Questions?

Open an issue or start a pull request discussion.
