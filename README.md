# dave.org.uk

Dave Cross’s personal site is built by Jekyll from [`docs/`](docs/) and published to [dave.org.uk](https://dave.org.uk/) by GitHub Actions. Jekyll renders Markdown, YAML front matter and Liquid into static files. The browser loads the feeds and other embedded content after the page renders.

## Run locally

Use Ruby 3.3 and Bundler. The [`Gemfile`](docs/Gemfile) uses the `github-pages` gem for Jekyll and its plugins. The build needs network access to download the remote theme from GitHub, and `bundle install` may need access to RubyGems.

```sh
cd docs
bundle install
bundle exec jekyll serve --baseurl ''
```

Open `http://127.0.0.1:4000/`. To check a production-mode build from the same directory, run `JEKYLL_ENV=production bundle exec jekyll build`. The local output is `docs/_site/` relative to the repository root. Leave build output, Jekyll caches and any locally generated `docs/Gemfile.lock` out of content commits. If Jekyll fails to load `csv` with a newer Ruby, retry with Ruby 3.3.

The preview uses the checked-in site files and needs no Last.fm credentials. The Listening page currently fetches its artist JSON from the production URL even in a local preview. To verify a change to that file, inspect the served `/data/laststats.json` directly.

## Edit pages and preserve URLs

- **Pages** live in `docs/`. A section such as `/coding/` comes from [`docs/coding/index.md`](docs/coding/index.md). Follow the surrounding front matter and use [`docs/_data/navigation.yml`](docs/_data/navigation.yml) to change the main menu.
- **Theme and site settings** live in [`docs/_config.yml`](docs/_config.yml). The site pins [Minimal Improvements](https://github.com/davorg/minimal-improvements/tree/v0.5.0), Dave’s fork of Minimal Mistakes, to `v0.5.0` and sets page defaults including the `single` layout, author profile, share buttons and header image. The theme supplies the standard layouts. Local overrides include the [sharing buttons](docs/_includes/social-share.html) and the [AdSense head script](docs/_includes/head/custom.html). The domain and public verification files live under `docs/`, including `CNAME`, `ads.txt` and `keybase.txt`.
- **Legacy review URLs** come from the front-matter-only files in [`docs/reviews/`](docs/reviews/). A scoped default selects the [review redirect layout](docs/_layouts/reviews-redirect.html). It strips `/reviews` and changes `.html` to a trailing slash on `reviews.davecross.co.uk`. For example, `/reviews/adv-webmet.html` goes to `/adv-webmet/` on that host, and `/reviews/` goes to its homepage. Keep the source files and test both types of URL when editing the layout.
- **Other legacy URLs** can use `redirect_from` in the destination page’s front matter. [`docs/emacs/index.md`](docs/emacs/index.md) uses `jekyll-redirect-from` for the old `/geekery/emacs` and `/geekery/emacs/` paths. Compare the generated destinations when moving a page.
- **404 reporting** comes from inline code in [`docs/404.md`](docs/404.md) and the site-wide footer script [`ga4-404.js`](docs/assets/js/ga4-404.js). Both can send a GA4 `page_404` event on the rendered 404 page. Check both when changing error reporting.

## Browser integrations

| Page | Where its dynamic content comes from |
| --- | --- |
| [Writing](docs/writing/index.md) | A shared `feed_widget.js` on `cdn.davecross.co.uk` renders the feeds listed in the page’s `FEEDS` array. |
| [Watching](docs/watching/index.md) | The same widget displays the film and TV feeds from `feeds.davecross.co.uk`. |
| [Listening](docs/listening/index.md) | The same widget displays recent tracks from `feeds.davecross.co.uk/music`. A separate fetch reads the weekly artist snapshot from `https://dave.org.uk/data/laststats.json`. |
| [Reading](docs/reading/index.md) and [Snapping](docs/snapping/index.md) | Goodreads and Juicer embeds, respectively. |
| [Travelling](docs/travelling/index.md) | The country list and the amCharts v3 map’s selected country codes are maintained separately in the same file. Check both when updating visited countries. |

The three feed pages call `make_feed_widget` after `DOMContentLoaded`. On Listening, the widget call comes before the weekly snapshot fetch in the same callback, so a widget error can prevent both sections from loading. When a dynamic section is missing, check the browser console and network panel for its script, feed or JSON request. Jekyll can build the page even when a browser integration fails.

## Refresh data and deploy

The default branch is `master`. Both workflows below publish to the `github-pages` environment. A push alone does not trigger either workflow.

| Workflow | When to use it |
| --- | --- |
| [Deploy site](.github/workflows/deploy-only.yml) | Run manually from GitHub Actions on `master` to publish with the committed data snapshot. |
| [Build weekly data and deploy site](.github/workflows/weekly-data-build.yml) | Runs on Saturdays at 00:00 UTC (`0 0 * * 6`). Run it manually on `master` when you need to refresh the snapshot and deploy immediately. |

The weekly workflow runs `laststats --format json` inside `davorg/laststats:latest` using the `LASTFM_API_KEY` and `LASTFM_API_SECRET` Actions secrets. It writes [`docs/data/laststats.json`](docs/data/laststats.json) and [`docs/data/date.dat`](docs/data/date.dat), then commits and pushes the generated changes as `github-actions[bot]`. The JSON is a public, ordered array of artist entries. The renderer uses `name` and `count`, links `url` when it starts with `http://` or `https://`, and displays the entries in array order without using `position`.

Both workflows check out the branch, run `git pull`, print `docs/data/date.dat`, build `./docs` into `./_site`, then upload and deploy the Pages artifact. The pull in the weekly workflow lets the build pick up the snapshot just pushed by the preceding job. Both workflows share the `pages` concurrency group, so an active deployment can finish while a run is queued. Dependabot checks the GitHub Actions dependencies weekly. See [`.github/dependabot.yml`](.github/dependabot.yml).

The timestamp tracks data generation. For stale stats, first check the weekly workflow’s data job and bot commit, then compare the date printed in the build log with the published `/data/date.dat`. For missing site changes, check the branch used by the run and that both build and deploy succeeded. After editing a page, preview the affected route and check navigation, redirects or browser integrations as applicable. The repository has no automated test suite.
