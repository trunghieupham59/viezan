# GitHub workflows after native cutover

- `ci.yml`: Swift package tests and macOS bundle build; Qt configure/build/test on
  Windows and Linux. The release workflow reuses the Qt test matrix.
- `docs.yml`: source/manifest/README consistency, generated resources and shared domain tests.
- `release.yml`: packages every platform on GitHub-hosted runners when a push to
  `develop` changes the version in `package.json`, or on manual dispatch.
  Before creating or updating a release, the `release` job waits for packaging,
  macOS installation checks, the Windows upgrade check and CTest on both
  Windows and Linux. The Qt tests run on the same commit as packaging.
  For an unpublished version, `develop` publishes a new release or updates and
  publishes the existing draft, creating the `vX.Y.Z` tag. Other refs create
  or update a draft.
  If the release is already public, reruns from every ref finish successfully
  and leave its assets and release notes intact. The tested packages are in
  the run's artifacts. Bump the version in `package.json` to publish them.
  With a Developer ID identity, both macOS packages require Apple notarization.
  When both the Developer ID certificate and its password are absent, every ref,
  including `develop`, uses the project's pinned Apple Development identity for Preview.
  Each Mac runner opens the installed app in an empty profile and after
  replacing releases 2.4.2, 2.5.2 and 2.6.0.
  Windows signing remains optional.
- `codeql.yml`, `dependency-review.yml` and `pr-checks.yml`: source/dependency and PR
  governance. `pages.yml` publishes documentation, not the desktop application.
- `auto-tag.yml`: inspect its explicit manual inputs before using it; native
  cutover does not imply permission to create a tag or publish.
- Dependabot tracks GitHub Actions.
  Labels and ownership map to `apps/`, `native/`, `contracts/` and design assets.

### macOS release credentials

Configure these GitHub Actions repository secrets for notarized macOS distribution.

| Secret | Required value |
| --- | --- |
| `MACOS_DEVELOPER_ID_P12` | Base64 of a password-protected PKCS#12 export containing one valid Apple **Developer ID Application** certificate and its matching private key. |
| `MACOS_DEVELOPER_ID_PASSWORD` | Password used for that export. |
| `APPLE_ID` | Apple Account with access to notarization for the certificate's team. |
| `APPLE_APP_SPECIFIC_PASSWORD` | App-specific password for that account. |

Set the manual dispatch input `preview_only` to build both Mac architectures, run the installation tests, and download the DMGs from the workflow artifacts. This mode skips the Qt tests and release publication.

Preview requires both `MACOS_PREVIEW_DEVELOPMENT_P12` and
`MACOS_PREVIEW_DEVELOPMENT_PASSWORD` on CI, or the signing identity in the local
macOS keychain. The packager verifies the app and its helpers against the leaf
fingerprint pinned in `scripts/native/verify_macos_dmg.py`. For each architecture
(`arm64` and `x64`), `Viezan-<version>-preview-<arch>.dmg` and
`Viezan-<version>-darwin-<arch>.dmg` are hardlinks to the same verified image.
The release job checks that their contents match and signs the `darwin-<arch>`
manifest with Ed25519 for in-app updates from Viezan 2.6.0 and later.

Unless `preview_only` is set, supplying either Developer ID secret requires all
four distribution secrets listed above. For notarized builds the runner derives
the team ID from the signing identity and stores the notarization profile in
its temporary signing keychain. The release job waits
for Apple to accept the app and disk image and for both architectures to pass
the installation check.

For an optional prepared Windows Ollama runtime, set `VIEZAN_PATCHED_RUNTIME` on
its release runner. `package.py` verifies the full file inventory and SHA-256
manifest, including the pinned primary binaries, before copying it into the
installer. `.github/actions/stage-ollama-runtime` remains an explicit preparation
operation and invokes the native validator; it is not an implicit CI download.
No packaging hook imports an Electron packager context.

The retired pipeline description is preserved under
`docs/migration/legacy-reference/github-workflows.md` as historical evidence.
