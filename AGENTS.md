# Crossonic (mai/crossonic fork)

Flutter/Dart client for Subsonic/OpenSubsonic servers. Fork of `juho05/crossonic`;
the fork stays at upstream standards so `upstream/main` merges stay trivial.
Dart SDK pinned by CI: Flutter 3.51.0-1.0.pre-528 (master, rev `d64d553a878`). App entry: `lib/main.dart`.

## Gate (run before reporting done — no exceptions)

```bash
source ~/bin/crossonic-dev-env.sh
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter analyze
flutter test
```

Pass = `flutter analyze` prints 0 errors (the lint count must not exceed the previous
commit's) and `flutter test` prints "All tests passed!" (baseline ~995 tests).
`dart analyze` alone is meaningless here (~31k false errors, Flutter SDK not resolved);
`flutter analyze` before `build_runner` reports ~620 phantom "undefined" errors because
generated code is missing. Always run the full sequence above.

## Rules

- **Never commit, push, reset or check out branches.** The orchestrator reviews the diff
  and commits. Work lands on branch `dev`; `main` moves only through the release gate.
- Stay inside this repo. Never read or write `.env*`, `*.key`, `*.pem`, `.ssh/`.
- Minimal diff: never reformat or reorder untouched lines. Do not run `dart format` on
  repo files (the 3.47.9 formatter is the "tall" style and adds churn to untouched lines).
- Never hand-edit generated files (`*.g.dart`, `*.gr.dart`,
  `lib/data/services/database/database.steps.dart`): change the source and re-run
  `dart run build_runner build`.
- No new dependency, no version bump, no pin swap. The `dependency_overrides/` web
  (vendored `flutter_system_integration`, forked `path_provider_linux`, pinned
  `auto_route`/`audio_service` forks) is load-bearing. Adding one needs a comment and a
  reason in the final message.
- New behaviour gets a test next to the existing tests: `test/` mirrors `lib/`
  (`test/ui/album/album_viewmodel_test.dart` ↔ `lib/ui/album/album_viewmodel.dart`),
  viewmodel tests mock repositories with `mocktail`. A feature with 0 new tests is not done.
- New files: snake_case name, MPL 2.0 header block copied from an existing file
  (keep the `Julian Hofmann` copyright line), 80-col style, `const` constructors where possible.

## Architecture — where code goes

```
lib/config/                DI wiring only (providers.dart creates all repositories)
lib/data/services/         platform/infra wrappers (opensubsonic, upnp, database, media_integration)
lib/data/repositories/     business logic, one dir per domain (audio, auth, cover, playlist, ...)
lib/routing/               auto_route config only (router.dart + generated router.gr.dart)
lib/ui/<feature>/          exactly two files per feature: <feature>_page.dart + <feature>_viewmodel.dart
lib/ui/common/           shared widgets only — no feature imports, no repository imports
lib/utils/               cross-cutting helpers (Result, FetchStatus, Throttle, exceptions)
test/                    mirrors lib/ paths exactly
scripts/release-fork.sh    the pipeline: gate, web deploy, tag, Forgejo release (run by the orchestrator, never here)
```

- Viewmodels extend `ChangeNotifier`; pages receive dependencies through `provider`, never
  call a repository from `build()`.
- Errors as values: repository/service methods return `Result<T>` (`Ok`/`Err` from
  `lib/utils/result.dart`), consumed with `switch (result)`. Never `throw` for expected
  failures (network, server error, missing data); exceptions are for programmer errors.
- New table in the database: add to `drift_schemas`, bump the schema version in
  `lib/data/services/database/`, add the migration to `database.steps.dart` via drift
  tooling, and add a migration test in `test/drift/db/` (every schema version has one).
- auto_route matches in declaration order: a param route (`playlist/:id`) declared above a
  literal one (`playlist/create`) swallows it. Keep literal routes first.
- `kIsWeb` is only the web/other split — a desktop build takes the full native path.
  Gate filesystem and plugin work per platform, not per web/non-web.

## Gotchas that cost someone a day

- A row's Download menu entry is `Download`; a grid tile's menu opens on long-press
  (`ContextMenuInkWell`), not on a caption `find.text`.
- Stub a generic mock method with the explicit type: `store.store<String>(any(), any())`,
  else mocktail returns null and the failure points at the mock class line.
- A widget test that pumps a real list row needs `ChangeNotifierProvider.value` for the
  notifying deps, and every `MockSongDownloader` needs `syncProgress()` stubbed.
- `pumpAndSettle` after playback starts never settles (the equalizer animates forever).
- Any transcode is a SERVER feature (`/rest/stream?id=&format=mp3&maxBitRate=320`): never
  build a client-side transcoder. `maxBitRate` is a ceiling, so label transcoded audio `MP3`.
