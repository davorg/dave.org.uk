# Maintain the Instagram gallery

The Snappin’ page uses [a Jekyll include](docs/_includes/photos.html) to render
the committed `docs/_data/photos.json` and JPEGs in `docs/images/instagram/`.
Before the first sync it links to the Instagram profile. The gallery itself
loads its images and CSS from this site.

## Run a sync

Use Perl 5.42.3, ImageMagick (`magick` or `convert`), and the Perl dependencies
declared in [cpanfile](cpanfile). With a read-only token in the
`DAVORGS_PHOTOS_TOKEN` environment variable, run from the repository root:

```sh
cpanm --installdeps .
perl -Ilib bin/get-photos
```

The [wrapper](bin/get-photos) configures @davorg, Graph API v27.0, a maximum
width of 960 px and the newest 30 posts with stills. The default allows
`IMAGE,CAROUSEL_ALBUM`. Add `VIDEO` to show video thumbnails:

```sh
perl -Ilib bin/get-photos --types IMAGE,CAROUSEL_ALBUM,VIDEO --limit 30
```

For a persistent change, update the wrapper’s defaults. Run
`bin/get-photos --help` for account, version, width and output overrides.
The public `--image-prefix` defaults to `/images/instagram` and also accepts
an HTTPS URL such as `https://images.dave.org.uk/instagram`. The JPEGs are
written to the directory configured by `--image-dir`.
Use a dedicated image directory because the sync removes unreferenced
media-ID JPEGs after it has validated new stills and written the new metadata.
An ordinary refresh failure keeps the previous gallery. Raising the width
limit reuses previously downsized images. Lowering it resizes cached files
from their existing JPEGs.

## Enable the scheduled refresh

Use the existing Meta Unified Login setup to obtain a token with
`instagram_basic` read access for the configured Instagram account. In the
GitHub repository’s **Settings → Secrets and variables → Actions**, create
the repository secret `DAVORGS_PHOTOS_TOKEN`.

Once the workflow is on `master`, choose **Actions → Instagram photos → Run
workflow**, select `master`, and verify the fetch, bot commit and Pages deploy
before checking `/snapping/`. Subsequent runs occur at minute 17 every six hours
(UTC). The workflow publishes only when gallery files change. It shares the
Pages concurrency group with manual site deployments and the weekly Last.fm
refresh. On a fetch failure, inspect the run log for the failing step or HTTP
status and check the token or API version if the Graph request failed. If
the commit succeeded and deployment failed, rerun the failed deploy or run
**Deploy site** on `master` to publish the committed snapshot.

## Verify locally

```sh
prove -Ilib -lr t
(cd docs && bundle install && bundle exec ruby ../t/photos-render.rb)
```

The Perl tests use synthetic Graph responses and stills. The Ruby test builds
Jekyll with and without a synthetic snapshot and verifies the generated HTML
and image URLs. It needs network access to download the configured Jekyll theme.
Both checks run on pull requests without a Meta token.
