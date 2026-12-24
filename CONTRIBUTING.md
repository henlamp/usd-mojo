# Development

Develop on `development` and submit focused pull requests to `main`.

```sh
pixi install --locked
pixi run --locked check
```

A C++ compiler is required. See [validation](docs/VALIDATION.md) for full
acceptance, external assets and rendering checks.

`tools/value_types.json` defines the supported value layouts. Run
`pixi run python tools/generate.py --check` after SDK changes.

## Release checks

Release acceptance requires native macOS ARM64 and Linux x86-64, the external
corpus, installed consumers and matching report/artifact/log hashes. GPU claims
require backend-specific tests. `tools/api_coverage.py` fails if no
test reaches a public function. Run `tools/api_reference.py` after changing public
signatures or docstrings. `tools/release.py` builds and verifies the packages.
Uploads require the matching version tag and `--acceptance-root`; the release
workflow validates by default and publishes only when explicitly requested or
triggered by a published release. Published tags and artifacts are immutable.
Increment both recipe build fields for a rebuild of the same version.

`python tools/release.py community --output DIR` exports a pinned community recipe.
Community builds start at zero; use `--build-number N` for subsequent rebuilds.

`tools/update.py --detect` lists upstream releases; `--latest` prepares exact pins
and a recipe build increment. Resolve the lockfile and re-run acceptance before
merging. The update workflow proposes changes, not releases.
