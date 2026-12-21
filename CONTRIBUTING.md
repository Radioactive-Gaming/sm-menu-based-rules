# Contributing to Menu Based Rules

Thank you for contributing to RG's **Menu Based Rules**. Please follow the guidelines below so all changes remain 64-bit
compliant, portable across Source Engine games, and clean to review.

## Repository Layout

- `src/scripting/` — SourcePawn 1.12 source files (`.sp`).
- `src/translations/` — SourceMod translation phrase files (`.phrases.txt`).
- `scripts/` — Local validation and build helper scripts (`build.sh`, `lint_sourcepawn.py`, `validate_translations.py`).
- `Doxyfile` — Doxygen configuration for SourcePawn documentation generation.
- `.github/` — GitHub Actions CI/release workflows, pull request template, and issue templates.

## Coding Standards

1. **SourceMod & SourcePawn 1.12 (64-Bit) Compliance:**
    - All plugins must use `#pragma semicolon 1` and `#pragma newdecls required`.
    - Compile all changes locally using `spcomp64 -E` (64-bit SourcePawn compiler with warnings treated as errors)
      before opening a pull request.
    - Run `./scripts/build.sh` on your GNU/Linux development host to execute line-ending, translation, Doxygen,
      `spcomp64 -E`, and archive checksum verification in one step.
    - Do not compile on production servers; build artifacts on your development host and package them for deployment.
2. **Open-Source Dependencies Only:**
    - Plugins and extensions must not depend on closed-source Valve Source Engine libraries.
3. **Encapsulation (`enum struct`):**
    - Never reference global variables inside `enum struct` member functions. Pass required state explicitly via
      parameters or struct fields.
4. **Doxygen Documentation:**
    - Document all functions, `enum struct` definitions, fields, ConVars, and global variables using standard Doxygen
      (`/** ... */`) docblocks.
    - Verify documentation builds cleanly without warnings by running `doxygen Doxyfile`.
    - Add concise inline comments explaining *why* non-obvious logic or safety guards are required.
5. **Line Endings & Versioning:**
    - All files in the repository must strictly use **Unix line endings (`LF`)**.
    - Do not bump `PLUGIN_VERSION` in pull requests unless explicitly requested by a maintainer.

## Translations

- Keep phrase keys synchronized across `src/translations/showrules.phrases.txt` and
  `src/translations/showrulesdata.phrases.txt`.
- Validate key and format-specifier parity locally by running
  `python3 scripts/validate_translations.py src/translations`.
- Escape literal percent signs inside formatted translation strings as `%%` where applicable, and preserve UTF-8
  encoding without a byte-order mark (UTF-8 without BOM).

## Pull Request & Commit Workflow

1. Fork the repository and create a focused branch from `main`.
2. Keep each commit atomic and write commit messages using **Conventional Commits** (`feat:`, `fix:`, `docs:`,
   `refactor:`, `chore:`).
3. Update `README.md` and `CHANGELOG.md` whenever ConVars, commands, or player-facing behaviors change.
4. Fill out all sections of `.github/PULL_REQUEST_TEMPLATE.md` when submitting your pull request.
