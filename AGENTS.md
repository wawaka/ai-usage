# AGENTS.md

Guidance for coding agents (Codex, Claude Code, Cursor, …) working in this repository.

AI Usage is a native macOS menu bar app (Swift 6.2+ package; AppKit + SwiftUI; runs on macOS 14+). It shows subscription and coding-plan usage for Claude, Codex, GLM, DeepSeek, MiniMax and Kimi.

## Delivery workflow

- Commit and push changes directly to `main` by default. Do not create pull requests unless the user explicitly asks for one.
- Run the checks appropriate to the change, locally only (`swift test`, Docker off a Mac). Never start GitHub Actions workflows: both are disabled in the repository settings so nothing runs on GitHub's (costly macOS) runners. Don't re-enable or dispatch them.

## Commands

```sh
swift test                                   # core tests (macOS or Linux)
swift test --filter PollingTests             # one test class
swift test --filter PollingTests/testRateLimitHonoursRetryAfterAndBlocksRequests   # one test
Scripts/dev_rebuild_and_relaunch.sh          # macOS: debug build, quit running app, replace build/AI Usage.app, sign (Apple Development cert if present, else self-signed), relaunch
SIGN_IDENTITY="…" Scripts/dev_rebuild_and_relaunch.sh  # same, signed with another identity
Scripts/package_app.sh                       # Apple Silicon release build → dist/AIUsage-<version>.zip (ARCHS="arm64 x86_64" for universal)
python3 Scripts/embed_marks.py               # regenerate Sources/AIUsage/ProviderIcons.swift from Assets/ProviderMarks/*.svg (needs rsvg-convert)
```

`dev_rebuild_and_relaunch.sh` builds with Xcode's toolchain (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, `--build-system swiftbuild`) and fails if Xcode is missing. With the Command Line Tools alone, `swiftbuild` takes about 18 s per incremental app rebuild, because they lack prebuilt SDK modules; with Xcode it takes about 1.3 s. The script's header lists the measured alternatives. Keep sources buildable with the Command Line Tools anyway (hence no `@State`).

Off a Mac (e.g. a Linux sandbox), only `AIUsageCore` and its tests build. Run them in Docker, and syntax-check the app sources:

```sh
docker run --rm -v "$PWD":/src -w /src swift:6.4-noble bash -c "swift test --build-path /tmp/build"
docker run --rm -v "$PWD":/src -w /src swift:6.4-noble swiftc -parse Sources/AIUsage/*.swift
```

`Package.swift` declares the `AIUsage` app target only inside `#if os(macOS)`. `AIUsageCore`, the CLI and the tests use the Swift 6 language mode (strict concurrency). The app target stays in Swift 5 mode, because it can't be compiled off a Mac to audit it. `.github/workflows/build.yml` (core tests on Linux, app packaging on macOS) and `release.yml` are kept for reference but disabled on GitHub; build and package locally instead.

## Architecture

There are three targets:
- **`AIUsageCore`** (Foundation only): all logic.
- **`AIUsage`**: the menu bar app UI.
- **`ai-usage-cli`** (`Sources/AIUsageCLI`): a diagnostic CLI on the same core. It is bundled at `Contents/Helpers/ai-usage-cli`.

The CLI source directory is not called `aiusage` because the repo sits on a case-insensitive filesystem, where `Sources/aiusage` and `Sources/AIUsage` collide.

**Data flow.**
1. `LocalDiscovery` finds credentials other tools already have.
2. `UsageService` (an actor) merges them with accounts added in the app. It owns account state and polling.
3. `UsageFetcher` (`Providers.swift`) dispatches to a parser/fetcher for each provider. It turns HTTP JSON into a `UsageSnapshot` (5h/7d `UsageWindow`s, extra windows, or a `Balance`, plus Codex's saved `ResetCredits`: the `rate_limit_reset_credits` count, with expiry from `wham/rate-limit-reset-credits`, asked rarely by `UsageService`).
4. `AppModel` (`@MainActor`) publishes `[AccountStatus]` to the views, and the `UsageHistory` (`UsageHistory.swift`) that `UsageService` records from every successful fetch into `history.json` (`[seconds, percent, reset]` samples per account and window label; equal runs keep only their ends; pruned after 35 days). `WindowHistory.intervals()` splits a window's samples at each reset; `UsageChartView.swift` draws one interval when its bar is clicked in the popover. `WindowTrace.swift` pairs a short window with a long one (`WindowPair`: "5h" ↔ "7d"): the long chart shows each short interval as a band with the long usage it spent (`UsageInterval.blocks`), the short chart the long level meanwhile (`WindowHistory.trace`), and each links to the other.
5. `StatusItemController` + `TitleRenderer` draw the menu bar image natively. `PanelView` is the popover. Both draw time-dependent values (time left, pace cursor, data age) against one `Clock`, which ticks each whole minute, on wake/clock changes and when the popover opens; pass its `now` down rather than calling `Date()` in views. `AccountsView.swift` also contains the Accounts and Settings windows and the login sheets.

**Account sources.**
- **Local accounts** (`AccountOrigin.local`) are discovered read-only from these sources:
  - `~/.claude*/.credentials.json`, or the Keychain `Claude Code-credentials*` items
  - `~/.codex*/auth.json`
  - OpenCode and Pi `auth.json`
  - Claude Code `settings.json` env blocks
  - claude-lanes
- **Managed accounts** come from an OAuth login (`OAuth.swift` + `LoginController.swift`, a loopback NWListener with a paste fallback) or an API key. Their secrets are stored through `SecretStore`, which is `KeychainSecretStore` on macOS.

**Polling** is adaptive per account and lives in `UsageService`, not the app.
- Each account has a `PollState`. The interval doubles while `usageDiffers` is false and resets to `PollPolicy.minInterval` on a change. A poll is pulled forward to `PollPolicy.resetGrace` (10 s) after a window's reset (`AppModel` arms a one-shot timer for it); if that poll doesn't show the window counting down again (not started for lack of use, or still the old window), it's repeated once `resetRecheck` (60 s) later to catch the new countdown starting.
- `UsageError.rateLimited` comes from HTTP 429 with `Retry-After`, or from provider codes (GLM 1302/1303, MiniMax 1002). It sets `blockedUntil`, which refuses even manual refreshes.
- `AppModel` only ticks every 30 s, asking `dueAccounts()`. Opening the popover does not poll.
- The schedule is persisted in `schedule.json`, so launch and wake honour intervals and rate limits. Without an entry, an account is due `minInterval` after its saved snapshot's `observedAt`.

## Hard rules

- **Local credentials are strictly read-only.**
  - Never write, refresh or rotate another tool's token or file. Refreshing would rotate that tool's refresh token and log it out.
  - An expired or 401 local token becomes `UsageError.expiredLocalToken`.
  - Only managed tokens get refreshed.
  - `testPollingNeverWritesOrRefreshesLocalCredentials` checks that `$HOME` stays byte-for-byte unchanged.
- **The app writes only to its own state:** `~/Library/Application Support/ai-usage/` (`accounts.json`, `snapshots.json`, `schedule.json`, `history.json`; overridable with `AI_USAGE_HOME`), its own Keychain items (`dev.ai-usage.accounts`, `dev.ai-usage.borrowed`), and its UserDefaults.
- **Keychain access is built to prompt as rarely as possible** (`Keychain.swift`).
  - Each item is attempted once per run, and denials are persisted.
  - A borrowed token is copied into AI Usage's own item.
  - An expired borrowed token is re-read at most once ever (hash in `AccountsState.recheckedExpiredTokens`).
  - `UsageService.prepareCredentials()` runs at launch, so all prompts appear then rather than at each account's first poll.
  - Keep these properties when touching discovery or fetch code; a regression shows up as repeated macOS access prompts.
- **Paths:** use `AppPaths.userHome`, not `homeDirectoryForCurrentUser`, so tests can redirect `$HOME`.

## Conventions and gotchas

- **No `@State`:** the sources must still build with only the Command Line Tools, which lack the SwiftUI macro plugin (dev builds use Xcode, see Commands). Hold view state in small `ObservableObject` classes (`Flag`, `AccountsUIState`, …) with `@StateObject`/`@ObservedObject`.
- **Entry point:** `main.swift` starts the app inside `MainActor.assumeIsolated`.
- **Persisted state:** `AccountsState` uses a custom `init(from:)` with `decodeIfPresent`. Add new fields the same way so older `accounts.json` files still load.
- **Provider marks** are vector PDFs embedded as base64 in the generated `ProviderIcons.swift`. Don't edit that file by hand. The SVG sources and trademark notice are in `Assets/ProviderMarks/`.
- **Undocumented endpoints:** the Claude and Codex usage endpoints and OAuth clients are the ones the official CLIs use, so they may change without notice.
