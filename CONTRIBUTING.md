# Contributing

Thanks for taking a look. This repository holds the Android app
(`HermesGateway/`), the report file backend (`file-server/`), a sample nginx
proxy (`server/`) and helpers (`scripts/`). Keep changes focused.

Internal project notes (if present in a development checkout under `docs/`) are
not part of the public tree — do not put user-facing documentation there.

## Setup

**App** (Flutter 3.44.7 — the version CI pins; Dart `^3.12.2`, JDK 17, Android SDK platform 37):

```bash
cd HermesGateway
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

`android/local.properties` is generated locally and is not tracked.

**File server** (Python ≥ 3.10, [uv](https://docs.astral.sh/uv/)):

```bash
cd file-server
uv sync
uv run pytest -q
```

**Scripts:**

```bash
python3 -m py_compile scripts/hermes-qr.py
bash -n scripts/emulator.sh scripts/make_launcher_icons.sh
```

## Rules

- **Version:** the maintainers bump `version:` in `HermesGateway/pubspec.yaml`
  (`0.8.2+40` → `0.9.0+41`) when a release is cut; PRs should not touch it.
  The build number after `+` increments on every build; the semantic part
  changes for feature/fix releases.
- **Formatting/lint:** `dart format` on touched files and a clean
  `flutter analyze` before opening a change.
- **Tests:** `flutter test` (unit tests; live tests are skipped without
  `HERMES_BASE_URL` / `HERMES_API_KEY`) and `uv run pytest` in `file-server/`
  must stay green. Add a test for new pure logic.
- **Diffs:** change what the task needs; avoid drive-by refactors and
  comment-only churn.
- **Secrets:** never commit API keys, `.env`, `key.properties`, keystores or
  real tailnet addresses/hostnames. Use `100.x.y.z` / `192.0.2.x` in docs and
  tests.
- **Docs:** user-facing docs live in `README.md`, `SELF-HOSTING.md`,
  `HermesGateway/README.md` and component READMEs. Keep their claims in line
  with the code.

## Commits

[Conventional Commits](https://www.conventionalcommits.org/): `feat:`, `fix:`,
`docs:`, `chore:`, `refactor:`, `test:`. One logical change per commit; describe
the behaviour, not the file list.

## Pull requests

Describe the user-visible effect, how it was verified (device, emulator, unit
test), and anything still untested. Screenshots help for UI changes — use dummy
data, no real session titles or keys.
