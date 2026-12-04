# Release 0.1.0

| Field | Value |
|---|---|
| URL | https://github.com/Rohitkk432/MeowTerm/releases/tag/v0.1.0 |
| Tag | v0.1.0 |
| Target commit | 08d5ca9022ba9b698285ea5387d11105b33b34c4 (tag ref resolves to the same sha) |
| Draft / prerelease | no / no |
| Created by | the repository owner (the release existed before this task ran; it was not created or edited here) |

## Assets on GitHub

| Name | Size (bytes) | sha256 |
|---|---|---|
| MeowTerm-0.1.0.dmg | 14436536 | 0cec6190a9a6f0f860a151bb6a0adf317c6c940155abbf97170cd81b5705f2c7 |
| MeowTerm-0.1.0.dmg.sha256 | 85 | 50a468d89fe1eab84ff77c389fb60c10119ea7b7c672d87628275e4e7472b1fe |

The downloaded DMG matches the published digest and size, and the downloaded .sha256 file matches the DMG.

## Local dist/ differs from the published DMG

The published DMG was built at 14:14 from the tree before the Kore wording cleanup. Its binary still contains the user-visible strings "Import from Kore", "Kore's files were not changed" and "No Kore history data was found". During this task `scripts/release.sh` was run on the clean tree at 08d5ca9, so `dist/MeowTerm-0.1.0.dmg` now has sha256 b789e34a3878b9ac2d91addba4467dc4652f2d3a7344eee407a8e0d12b00c9d2 (14436484 bytes, build number 2) and no longer matches the published asset. The release was left unchanged.
