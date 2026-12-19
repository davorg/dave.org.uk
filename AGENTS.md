# Maintainer notes for agents

Read the [maintainer guide](README.md) for local setup, public URLs, browser integrations and deployment.

- Treat `docs/` as the Jekyll source and keep maintainer documentation at the repository root. Run Bundler and Jekyll from `docs/`.
- Preserve public URLs when editing page paths. Keep the review stubs and check the shared redirect layout before changing anything under `docs/reviews/`.
- Treat `docs/data/laststats.json` and `docs/data/date.dat` as workflow-generated files. The local Listening page fetches the production JSON. Inspect the served local file directly when verifying changes to the snapshot.
- A Jekyll build checks static output. For JavaScript changes, also check the affected page in a browser when possible. Report which checks ran and any integration you could not verify.
- Both Actions workflows publish to production. Use a local Jekyll build to verify routine changes.
