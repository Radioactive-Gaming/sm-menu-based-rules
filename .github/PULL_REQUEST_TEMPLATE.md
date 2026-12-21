## Summary

> Provide a clear, concise summary of what this pull request changes and why.

## Changes

> List key behavioral, ConVar, translation, or documentation updates.

## Verification

> Describe how you compiled and tested these changes (SourceMod 1.12, spcomp64, game/mod tested).

- [ ] Compiled cleanly with `spcomp64` (SourceMod 1.12 / SourcePawn 1.12) with zero warnings or errors.
- [ ] Validated translation key and format-specifier parity via
  `python3 scripts/validate_translations.py src/translations`.
- [ ] Generated documentation cleanly with `doxygen Doxyfile` without warnings.
- [ ] Verified in-game behavior on a 64-bit Source dedicated server.

## Compliance Checklist

- [ ] Code is fully compliant to SourceMod 1.12 and SourcePawn 1.12 standards.
- [ ] Code is 64-bit compliant.
- [ ] All modified and added files use **Unix line endings (`LF`)**.
- [ ] All SourcePawn code is fully **Doxygen commented**.
- [ ] No global variables are referenced inside `enum struct` member functions.
- [ ] Translation phrases in `src/translations/` remain synchronized across supported languages.
- [ ] `README.md` and `CHANGELOG.md` are updated if ConVars, commands, or user-facing behavior changed.
