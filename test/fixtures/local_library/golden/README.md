# Golden capture — local Subsonic read paths

Frozen output of every public read method of `LocalSubsonicService`
(`lib/data/repositories/local_library/local_subsonic_service.dart`) over the
deterministic fixture library built by
`test/data/repositories/local_library/local_library_fixture.dart`.

These files are the baseline the local-library read-path refactor must stay
byte-identical to. `local_subsonic_golden_capture_test.dart` compares the
current implementation against them on every normal `flutter test` run.

Regenerate (must be run twice to confirm identical bytes):

```bash
UPDATE_GOLDEN=1 flutter test \
  test/data/repositories/local_library/local_subsonic_golden_capture_test.dart
```

Serialization rules (see `golden_serialization.dart`): object keys sorted
recursively, ISO-8601 datetimes normalized to UTC `Z`, two-space indent,
trailing newline. `Err` results are captured as `{"error": {...}}` descriptors.