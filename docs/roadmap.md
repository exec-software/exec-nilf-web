# NIL Web package qualification

The first source candidate is `v1-rc.1`.

- Reproduce the [Djinn package](djinn.md) in two clean checkouts at the same revision and compare SHA-256 digests.
- Verify that the archive contains the Matrix and Ny protocol modules, web assets, service manifest and scripts.
- Run the HTTP and isolated rendering fixtures in the source checkout with the selected SDK.

Advance the package version only after recording the results in the release review.
