# Vendored OSCAL fixtures

This directory is a vendored snapshot of the
[OSCAL](https://github.com/usnistgov/OSCAL) repository at commit
`61507e06abdb2ae68094d015c2ec3ab8ce48694a`.

Vendored paths:

- `LICENSE.md`
- `src/metaschema/`
- `src/specifications/profile-resolution/requirement-tests/catalogs/`

The upstream repository declares nested submodules under `build/`, including
`build/metaschema-xslt/support/schxslt`, which is hosted on codeberg.org.
The specs never use those submodules, so this snapshot removes the recursive
checkout dependency on codeberg.org.

Refresh the snapshot with `bin/update_oscal_fixture.rb`. Verify that the
files match the pinned commit with `bin/update_oscal_fixture.rb --check`.
The vendored files are in the public domain; see `LICENSE.md`.
