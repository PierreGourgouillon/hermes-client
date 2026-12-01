# Hermes Client

Native iOS and macOS client for a self-hosted [Hermes Agent](https://github.com/NousResearch/hermes-agent) instance, for personal use. It replaces the web dashboard for chatting with the agent.

> Personal project released under the [GNU GPL v3](LICENSE). Copyright (C) 2026 Maxence Mottard.

## Planned features

See the [milestones](../../milestones): conversations stored as sessions on the Hermes instance (`/api/sessions`, streamed replies), chat screen, secure settings (Keychain), system integrations (MenuBarExtra, App Intents), polish.

## Structure

```
App/                iOS/macOS app sources, resources and tests (UI only)
Project.swift       Tuist manifest (the .xcodeproj is generated, not committed)
Tuist.swift         Tuist configuration
mise.toml           project tools (tuist) and tasks
ci_scripts/         Xcode Cloud scripts
HermesKit/          Local SPM package: business logic, testable without UI
  Sources/
    HermesAPI/        HTTP client for the session endpoints, SSE parsing, Codable models, typed errors
    HermesChat/       Conversation logic: every conversation is a session on the instance
    HermesSecurity/   Keychain wrapper
  Tests/
```

## Requirements

- Xcode 27.0 with the iOS 27.0 / macOS 27.0 SDKs.
- Swift 6 (strict concurrency enabled).
- No third-party dependencies in the app: Apple frameworks only.
- [mise](https://mise.jdx.dev) to install the tooling (Tuist), version pinned in `mise.toml`.

## Getting started

```sh
mise install          # installs Tuist
cp .env.example .env  # the settings of your installation: bundle id, team, push notifications
mise run generate     # generates Hermes.xcworkspace with those settings
open Hermes.xcworkspace
```

Nothing specific to an installation is in the code: the bundle id, the Apple team and the push notifications switch come from `.env` (see [`.env.example`](.env.example)), which mise loads and Tuist reads when it generates the project. The Hermes URL, the sidecar URL and the API key are typed in the app.

`mise run build` and `mise run build-mac` build the iOS and macOS apps from the command line, `mise run test-app` runs its tests on a simulator.

The GitHub Actions CI (`.github/workflows/ci.yml`) runs the HermesKit tests and builds the app on every PR. App tests do not run in CI: the business logic is tested in HermesKit.

Xcode Cloud runs `ci_scripts/ci_post_clone.sh` after cloning: it installs mise and Tuist, then generates the Xcode project. Both read the settings of `.env.example` from their own variables: repository variables in GitHub, workflow environment variables in Xcode Cloud.

## Tests

```sh
mise run test
```

## Security

The instance API key grants shell access to the server. It is stored only in the Keychain, never logged, and must never appear in the repository. The base URL and the key are never hard-coded.

## Documentation

- [CLAUDE.md](CLAUDE.md): conventions, architecture, commands.
- [CONTRIBUTING.md](CONTRIBUTING.md): issue → branch → PR workflow.

## License

Copyright (C) 2026 Maxence Mottard.

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It is distributed without any warranty. See [LICENSE](LICENSE).
