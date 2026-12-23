---
phase: phase-3-ci-release-automation
plan: 01
type: execute
status: ready, gated on Phase 2 completion (R-04..R-06)
waves: 3
depends_on:
  - Phase 2 (Engine Controls & Process Split) fully complete — PO gate, do not start earlier
requirements: [R-07, R-08, R-09, R-10, R-11]
ui_phase: omitted (no UI surface — PO decision 2026-12-23)
sketch: omitted (no UI surface — PO decision 2026-12-23)
autonomous: false
user_setup:
  - Gitea repo secret RELEASE_TOKEN (token with write:repository on Grevire/citri-dashboard)
  - Gitea repo secret GH_MIRROR_TOKEN (GitHub PAT, contents: write on brocasm/citri-dashboard)
  - Gitea Actions runner labeled ubuntu-latest must exist (verify on first dev PR)
  - cachyos-ia deploy step must run the frontend build before `gem build` (see R-6)
files_modified:
  - .gitignore
  - lib/citri/dashboard/build/** (untracked, 25 tracked files deleted from index)
  - test/dashboard_build_test.rb (wording only)
  - README.md
  - .gitea/workflows/ci.yml
  - .gitea/workflows/release.yml
  - .github/workflows/release.yml
---

# Phase 3 — CI Release Automation

**Execution gate (PO, 2026-12-23): this plan is ready but MUST NOT be executed
until Phase 2 (R-04..R-06) is fully complete.** Wait for the PO green light;
nothing in this file may start before that.

**PO decisions already locked (do not re-ask):**
- ui-phase and sketch are officially omitted — no UI surface in this phase.
- Version bump is AUTOMATIC on every merge to `main` (patch bump by the Gitea
  workflow). No manual-bump flow is planned.
- Distribution channel: GitHub Releases artifact (`citri-dashboard.gem`), one
  `gem install <url>` one-liner. RubyGems.org is an optional later add-on.
- Gitea Actions is enabled on gitea.grevire.dev.
- Merge on `main` IS the publish authorization: a PO merge produces a public
  release. Accepted consequence, stated explicitly.
- cachyos-ia production keeps `gem build` + `gem install --local` from the
  `live` checkout (see R-6 — this constrains Wave 1).

## 1. Goal & success criteria

Goal: CI builds the SvelteKit frontend and the gem at release time, so the
published gem installs with `gem install <url>` and needs no local build step.
`lib/citri/dashboard/build/` stops being tracked; README install/development/
release docs reflect the new flow.

Success criteria (all verified by the PO checklist in §9):
1. A PO merge into `main` on Gitea automatically commits a patch version bump
   (`chore(release): vX.Y.Z [skip ci]`), tags `vX.Y.Z`, pushes both to Gitea,
   and mirrors `main` + the tag to GitHub.
2. GitHub Actions, triggered by the tag, runs `npm ci`, `npm test`,
   `npm run build`, copies `frontend/build/.` into
   `lib/citri/dashboard/build/`, runs `gem build`, and creates a GitHub Release
   with the asset `citri-dashboard.gem`.
3. `gem install https://github.com/brocasm/citri-dashboard/releases/latest/download/citri-dashboard.gem`
   on a clean Ruby >= 3.2 environment succeeds; the installed gem serves
   `/monitor` (i.e. `lib/citri/dashboard/build/index.html` is packaged).
4. `git ls-files lib/citri/dashboard/build` is empty; the directory is ignored.
5. Every PR to `dev` (and the `dev → main` PR) runs frontend tests + Ruby
   tests (Docker `ruby:3.3` equivalent) on Gitea and is green.
6. README: Installation = one-liner release URL; build recipe lives in
   Development; new Release section describes the automation.

## 2. Locked decisions and accepted consequences

| Decision | Consequence / note |
|---|---|
| No ui-phase, no sketch | Phase has zero UI surface. Do not run those steps. |
| Auto patch bump on every main merge | Every push to `main` (any merge, including the PO's `dev → main`) publishes a new version. There is no "merge without release". |
| Main merge = publish (irreversible) | The PO's merge gate IS the release gate. No extra confirmation step; no draft release. |
| Build dir untracked | Fresh checkouts have no build; `/monitor` 404 until built, and the Ruby contract tests need the build present (see §6). CI builds it before running Ruby tests. |
| Bump commit on `main` | Deliberate exception to "main is never committed directly": the only direct commit to `main` is the bot's `chore(release)` commit, guarded by `[skip ci]`. |
| GitHub Releases primary, RubyGems optional later | Release workflow keeps the publish step isolated so adding `gem push` later is one step + one secret. |
| cachyos-ia keeps local `gem build` | Requires a frontend build step on cachyos before `gem build` once the build dir is untracked — R-6, PO checkpoint before the untrack lands on `main`. |

## 3. Repo facts (verified, read-only)

- `lib/citri/dashboard/version.rb`: `Citri::Dashboard::VERSION = '0.1.0'` (single
  version source; gemspec line 7 reads it via `require_relative`).
- `citri-dashboard.gemspec` line 13:
  `spec.files = Dir['lib/**/*', 'LICENSE', 'README.md'].select { |f| File.file?(f) }`
  — cwd-relative. `gem build` must run from the repo root.
- `lib/citri/dashboard/build/` is tracked: 25 files (glob shows 25 on this
  checkout; the ~10 stale orphan assets are among them). A fresh frontend build
  emits ~15 files.
- `frontend/vite.config.js`: `adapter-static` pages/assets → `build`, base
  `/monitor`, relative:false; `npm ci`, `npm test` (57 tests), `npm run build`
  work with `package-lock.json` committed. `frontend/build/` and
  `frontend/.svelte-kit/` already gitignored (`.gitignore` lines 6-7).
- `test/dashboard_build_test.rb` is a CONTRACT test over the build tree:
  asserts `BUILD_ROOT` (= `lib/citri/dashboard/build`) exists, index.html text,
  asset references resolve, serving through `Middleware` (lines 10, 27-44,
  95-157). `test/proxy_test.rb:12,88` and `test/support/visual_harness.rb:82`
  also point at that directory. **The Ruby suite therefore requires the build
  to exist on disk** — CI must run the frontend build before `rake test`.
- `Rakefile`: only `rake/testtask` (test files `test/*_test.rb`). No Ruby on
  the host; tests run in Docker `ruby:3.3` (AGENTS.md). Node is on the host.
- Remotes: `origin` = `https://gitea.grevire.dev/Grevire/citri-dashboard.git`,
  `github` = `https://github.com/brocasm/citri-dashboard.git`. No `.github/` or
  `.gitea/` workflows exist yet; no mirror automation exists in the repo (the
  mirror is a manual push or a Gitea server-side push-mirror — PO verifies at
  W3 checkpoint, see §7 R-4).
- `README.md` structure: `## Installation` (lines 47-53) currently shows
  `gem 'citri-dashboard'`; `## Dashboard frontend` (167-183) says the build is
  committed + rebuild commands; `## Development` (201-208) is the Docker Ruby
  command; `## Upstream proposal`, `## License`. Line 19-20 says "committed
  static dashboard build".
- `.gitignore`: `.worktrees/`, `.planning/`, node_modules/, .env,
  frontend/build/, frontend/.svelte-kit/.

## 4. Pipeline design (data flow)

```
PO merges PR into main (Gitea)                          [publish gate]
        │  push: main
        ▼
Gitea Actions  .gitea/workflows/release.yml
  skip if head_commit message contains "[skip ci]"
  cur = VERSION from lib/citri/dashboard/version.rb
  new = patch+1, fail if tag v<new> already exists
  edit version.rb → git commit "chore(release): v<new> [skip ci]"
  git tag v<new>
  push origin main → push github main → push origin tag → push github tag
        │  tag v<new> arrives on GitHub
        ▼
GitHub Actions  .github/workflows/release.yml   (on: push tags v*)
  if github.server_url == 'https://github.com'   (Gitea also reads .github/)
  checkout → npm ci → npm test → npm run build (frontend/)
  rm -rf lib/citri/dashboard/build; cp -R frontend/build/. lib/citri/dashboard/build/
  version.rb == tag check
  gem build citri-dashboard.gemspec
  gem spec <gem> files | grep 'lib/citri/dashboard/build/index.html'   (guard)
  cp citri-dashboard-<ver>.gem citri-dashboard.gem
  gh release create v<new> citri-dashboard.gem --title v<new> --generate-notes
        │
        ▼
https://github.com/brocasm/citri-dashboard/releases/latest/download/citri-dashboard.gem
   → `gem install <url>` → installed gem serves /monitor from lib/citri/dashboard/build/
```

PR gate (`.gitea/workflows/ci.yml`, on `pull_request` → `dev` and `main`):
checkout → setup node 22 → `cd frontend && npm ci && npm test && npm run build`
→ copy `frontend/build/.` into `lib/citri/dashboard/build/` → setup ruby 3.3 →
`gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test`
→ assert `git ls-files lib/citri/dashboard/build` is empty.

Public API / data-flow changes: **no Ruby API change**. `Citri::Dashboard::VERSION`
stays the single version source (mutated by CI). `spec.files` glob unchanged.
New artifacts/inputs: `.gitea/workflows/*.yml`, `.github/workflows/release.yml`,
GitHub Release asset `citri-dashboard.gem`, two Gitea secrets. Gem contents are
now built from source at release instead of checked in.

## 5. Waves and tasks

Single-slot coding model: **waves run strictly in order W1 → W2 → W3**; tasks
inside a wave are sequential in that wave's single worktree (one worktree per
wave, per doctrine). All branches cut from `dev`; PRs back to `dev`; PO merges.

### Wave 1 — repo hygiene + docs (worktree `../wt-ci-release-1`, branch `feat/ci-release-1` from `dev`)

Files touched: `.gitignore`, `test/dashboard_build_test.rb`, `README.md`, and the
index removal of `lib/citri/dashboard/build/**`. No workflow files.

#### Task 1.1 — Untrack the build dir, ignore it, fix test wording (R-07)

1. `.gitignore`: add a line `lib/citri/dashboard/build/` (after
   `frontend/.svelte-kit/`). Keep all existing lines untouched (the `.planning/`
   line belongs to `dev` only — do not remove or reason about it).
2. `git rm -r --cached lib/citri/dashboard/build` (index removal only; leave the
   working-tree files so local tests/visual harness still pass). Do NOT delete
   the files on disk and do NOT commit any build output afterwards.
3. `test/dashboard_build_test.rb` wording only (assertions unchanged):
   - comment lines 6-8: "Contract test for the committed static build" →
     "Contract test for the built static dashboard (produced from frontend/ by
     the build recipe; not tracked in git)".
   - line 28 message `'lib/citri/dashboard/build must be committed'` →
     `'lib/citri/dashboard/build must exist — build frontend/ first (see README Development)'`.
   - do not change `BUILD_ROOT`, setups, or any assertion.
4. Commit in the wave worktree: `.gitignore`, `test/dashboard_build_test.rb`,
   and the 25 deleted-from-index entries under `lib/citri/dashboard/build/`
   (one commit, e.g. `chore(build): untrack lib/citri/dashboard/build and ignore it`).

Verify (all in the worktree):
- `git ls-files lib/citri/dashboard/build` prints nothing.
- `git check-ignore -v lib/citri/dashboard/build/index.html` prints the new
  `.gitignore` rule.
- `git status --short` after rebuild attempts shows no build files as untracked
  (ignored).
- Build present on disk (it is, locally) → full Ruby suite green in Docker:
  `docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"`.
- `git show --stat HEAD` shows only `.gitignore`, `test/dashboard_build_test.rb`
  and deletions under `lib/citri/dashboard/build/`.

Done when: index has zero build files, ignore rule active, suite green.

#### Task 1.2 — README restructure (R-10)

Files: `README.md` only. Edits:

1. Line 19-20 ("What it serves"): `committed static dashboard build` →
   `static dashboard build shipped in the release gem (rebuilt by CI from \`frontend/\`)`.
2. `## Installation` (lines 47-53) replaced by:
   ```md
   ## Installation

   ```sh
   gem install https://github.com/brocasm/citri-dashboard/releases/latest/download/citri-dashboard.gem
   ```

   Version-pinned form (same asset name in every release):

   ```sh
   gem install https://github.com/brocasm/citri-dashboard/releases/download/v0.1.0/citri-dashboard.gem
   ```

   Requires Ruby >= 3.2 and `rack ~> 3.0`. The gem ships the dashboard static
   build; no local Node build step is needed. The gem is not published to
   RubyGems.org (yet), so a Gemfile `gem 'citri-dashboard'` will not resolve
   from RubyGems.
   ```
3. `## Dashboard frontend` (lines 167-183): state that the build is **not
   committed** (`.gitignore`d), that `/monitor` answers 404 until you build, and
   keep the build recipe:
   ```sh
   cd frontend
   npm ci && npm test && npm run build
   rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
   cp -R build/. ../lib/citri/dashboard/build/
   ```
   Keep the `NPM_CONFIG_CACHE` note (only needed where `/root/.npm` is
   read-only) and the visual-harness paragraph unchanged. Remove the sentence
   "The committed build is packaged in the gem".
4. `## Development` (lines 201-208): keep the Docker Ruby suite command, and
   prepend the prerequisite: the Ruby contract tests
   (`test/dashboard_build_test.rb`, `test/proxy_test.rb`, visual harness) read
   `lib/citri/dashboard/build/`, so run the frontend build recipe first (or
   `cd frontend && npm ci && npm run build` + copy).
5. New `## Release` section (before `## Upstream proposal`): describe the flow
   from §4 in prose — merge to `main` = publish authorization; Gitea auto patch
   bump → commit `chore(release): vX.Y.Z [skip ci]` → tag `vX.Y.Z` → mirror
   main+tag to GitHub; GitHub Actions on tag builds frontend, packages gem, and
   creates the GitHub Release asset `citri-dashboard.gem`; every push to `main`
   creates a release. Also add a "Production (cachyos-ia)" paragraph with the
   from-source recipe used there:
   ```sh
   cd citri-dashboard            # live branch checkout
   cd frontend && npm ci && npm run build
   rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
   cp -R build/. ../lib/citri/dashboard/build/
   cd .. && gem build citri-dashboard.gemspec && gem install --local citri-dashboard-*.gem --no-document
   ```
   (The `node` requirement on cachyos is R-6; the PO confirms it before the
   untrack reaches `main`.)
6. Keep the engine-gem MODE wording at lines 84-86 (about `examples/run_citri.sh`)
   unchanged — it does not concern this gem.

Verify: run the exact build recipe from the README on the host (node available),
then from the repo root in Docker:
`docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc "gem build citri-dashboard.gemspec && gem spec citri-dashboard-*.gem files | grep -q lib/citri/dashboard/build/index.html && echo OK"`
— prints OK. Check every command in the README literally matches what you ran.
Done when README has Installation one-liner, Development prerequisite + recipe,
Release section, no "committed build" claims remain (`grep -n "committed" README.md`
empty or only unrelated).

### Wave 2 — Gitea Actions (worktree `../wt-ci-release-2`, branch `feat/ci-release-2` from `dev`)

Depends on W1 being merged into `dev` (the workflows assume the untracked
build). Files: `.gitea/workflows/ci.yml`, `.gitea/workflows/release.yml`.

#### Task 2.1 — PR gate `.gitea/workflows/ci.yml` (R-08)

```yaml
name: ci
on:
  pull_request:
    branches: [dev, main]
jobs:
  gate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: '22'
      - name: frontend tests + build
        working-directory: frontend
        run: |
          set -euo pipefail
          npm ci
          npm test
          npm run build
      - name: copy build into gem tree
        run: |
          set -euo pipefail
          rm -rf lib/citri/dashboard/build
          mkdir -p lib/citri/dashboard/build
          cp -R frontend/build/. lib/citri/dashboard/build/
      - uses: ruby/setup-ruby@v1
        with:
          ruby-version: '3.3'
      - name: ruby tests
        run: |
          set -euo pipefail
          gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q
          rake test
      - name: build must stay untracked
        run: |
          set -euo pipefail
          if [ -n "$(git ls-files lib/citri/dashboard/build)" ]; then
            echo "lib/citri/dashboard/build is tracked — it must stay gitignored"; exit 1
          fi
```

No matrix, no cache config, no artifact upload (single job: build tree is on
disk for the Ruby tests). If the Gitea runner image/setup actions fail to
resolve, see §7 R-1 before editing the file.

Verify: YAML parses:
`docker run --rm -v "$PWD":/src -w /src ruby:3.3 ruby -ryaml -e 'YAML.load_file(ARGV[0]); puts "ok"' .gitea/workflows/ci.yml`
→ `ok`. Then PO opens a throwaway PR to `dev` (or reuses the wave PR itself),
reports the run: node/npm steps green, Ruby suite green (77 runs minimum per
STATE.md baseline). Real run is the only full validation — PO checkpoint.

#### Task 2.2 — Release workflow `.gitea/workflows/release.yml` (R-08)

```yaml
name: release
on:
  push:
    branches: [main]
concurrency:
  group: release-main
  cancel-in-progress: false
jobs:
  bump:
    if: "!contains(github.event.head_commit.message, '[skip ci]')"
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
          token: ${{ secrets.RELEASE_TOKEN }}
      - name: bump version, tag, push and mirror
        env:
          RELEASE_TOKEN: ${{ secrets.RELEASE_TOKEN }}
          GH_MIRROR_TOKEN: ${{ secrets.GH_MIRROR_TOKEN }}
        run: |
          set -euo pipefail
          git config user.name  "citri-release-bot"
          git config user.email "release-bot@grevire.dev"
          cur=$(sed -n "s/.*VERSION = '\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)'.*/\1/p" lib/citri/dashboard/version.rb)
          [ -n "$cur" ] || { echo "VERSION not found in version.rb"; exit 1; }
          IFS=. read -r maj min pat <<<"$cur"
          new="$maj.$min.$((pat + 1))"
          tag="v$new"
          if git ls-remote --tags origin "refs/tags/$tag" | grep -q .; then
            echo "tag $tag already exists — refusing to re-release"; exit 1
          fi
          sed -i "s/VERSION = '$cur'/VERSION = '$new'/" lib/citri/dashboard/version.rb
          git add lib/citri/dashboard/version.rb
          git commit -m "chore(release): $tag [skip ci]"
          git tag "$tag"
          git remote add github "https://x-access-token:${GH_MIRROR_TOKEN}@github.com/brocasm/citri-dashboard.git"
          git push origin HEAD:main
          git push github HEAD:main
          git push origin "refs/tags/$tag"
          git push github "refs/tags/$tag"
```

Decisions baked in:
- Bump is unconditional patch+1 on every main push (PO decision) — no
  manual/tag-if-unused branch.
- Duplicate-releases guard: fail if `v<new>` already exists on origin.
- `[skip ci]` in the bump commit + the job-level `if` guard prevent a re-trigger
  when Gitea re-evaluates the push made with `RELEASE_TOKEN`.
- Push order: commit to origin, commit to GitHub mirror, then tag to origin,
  then tag to GitHub (main first so the tagged commit exists on both remotes).
- Mirror push is explicit (does not depend on whether a Gitea server-side push
  mirror is configured). If the PO confirms at the W3 checkpoint that a Gitea
  push mirror already syncs `main` + tags, delete the two `git push github`
  lines (and `git remote add`) — note it in the PR description.
- Secret names: `RELEASE_TOKEN` (Gitea), `GH_MIRROR_TOKEN` (GitHub PAT). Both
  created by the PO (see §9 P1).

Verify:
- YAML parses (same command as 2.1 on `.gitea/workflows/release.yml`).
- Dry-run the shell block in a scratch clone (no real pushes): copy the repo to
  `/tmp/rel-dry`, set a bare local `origin` + bare local `github`, replace the
  hard-coded github URL with the second bare path, run the block for
  `0.1.0 → 0.1.1`, then run it again and confirm it now fails with "tag already
  exists" only after a merge... (actually: run once → `v0.1.1` created and pushed
  to both bares; edit version.rb is now 0.1.1; run again → bump to `v0.1.2`).
  Confirm `git ls-remote --tags <bare>` shows the tag on both bares and
  `git log` shows the `[skip ci]` commit, and that the job `if` guard returns
  false for that commit message.
- Done when the script works on a scratch copy, tag/commit pushed to both bare
  remotes, and the YAML parses.

### Wave 3 — GitHub release workflow (worktree `../wt-ci-release-3`, branch `feat/ci-release-3` from `dev`)

Depends on W1 + W2 merged into `dev`. Files: `.github/workflows/release.yml`.

#### Task 3.1 — `.github/workflows/release.yml` (R-09)

```yaml
name: release
on:
  push:
    tags: ['v*']
permissions:
  contents: write
jobs:
  release:
    if: github.server_url == 'https://github.com'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: '22'
      - name: frontend tests + build
        working-directory: frontend
        run: |
          set -euo pipefail
          npm ci
          npm test
          npm run build
      - name: copy build into gem tree
        run: |
          set -euo pipefail
          rm -rf lib/citri/dashboard/build
          mkdir -p lib/citri/dashboard/build
          cp -R frontend/build/. lib/citri/dashboard/build/
      - uses: ruby/setup-ruby@v1
        with:
          ruby-version: '3.3'
      - name: version check, gem build, package guard
        run: |
          set -euo pipefail
          tag="${GITHUB_REF_NAME#v}"
          ruby -Ilib -rcitri/dashboard/version -e \
            'abort "tag #{ARGV[0]} != VERSION #{Citri::Dashboard::VERSION}" unless Citri::Dashboard::VERSION == ARGV[0]' "$tag"
          gem build citri-dashboard.gemspec
          gem spec citri-dashboard-*.gem files | grep -q 'lib/citri/dashboard/build/index.html' \
            || { echo "gem is missing the dashboard build"; exit 1; }
          cp citri-dashboard-*.gem citri-dashboard.gem
      - name: create GitHub release
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          set -euo pipefail
          tag="$GITHUB_REF_NAME"
          if gh release view "$tag" >/dev/null 2>&1; then
            gh release upload "$tag" citri-dashboard.gem --clobber
          else
            gh release create "$tag" citri-dashboard.gem --title "$tag" --generate-notes
          fi
```

Decisions baked in:
- Tag-triggered only; `if: github.server_url == 'https://github.com'` keeps the
  workflow inert if the Gitea instance also reads `.github/workflows`.
- Fixed asset name `citri-dashboard.gem` so
  `releases/latest/download/citri-dashboard.gem` and
  `releases/download/vX.Y.Z/citri-dashboard.gem` both work (PO wanted a stable
  one-liner).
- Version guard (tag must equal `version.rb`), package guard (index.html must be
  inside the .gem — catches an empty cwd-relative `spec.files` if `gem build` is
  ever run off-root).
- Idempotent release creation on workflow re-run.
- No RubyGems publish step; adding later = one `gem push citri-dashboard-*.gem`
  step with a `RUBYGEMS_API_KEY` secret (+ `gem build` output filename).
- No Ruby test run here — the gate ran on the PR; the release job rebuilds the
  exact tagged tree.

Verify:
- YAML parses (`docker run --rm -v "$PWD":/src -w /src ruby:3.3 ruby -ryaml -e 'YAML.load_file(ARGV[0]); puts "ok"' .github/workflows/release.yml`).
- Simulate locally without publishing: from a clean copy of the tree (delete
  `lib/citri/dashboard/build` first), run the frontend build + copy steps, then
  in Docker `ruby:3.3` run `gem build`, the tag==VERSION check with `tag=0.1.0`,
  and `gem spec ... files | grep index.html`; then `gem install --local` the
  gem into a temp GEM_HOME and check `lib/citri/dashboard/build/index.html`
  exists in the installed gem (`gem contents`-style check via
  `find "$GEM_HOME" -path '*dashboard/build/index.html'`) and `/monitor` serving
  via `rack` in that GEM_HOME resolves 200 (or at least the middleware test on
  the installed build root). Record the exact commands + output in the PR.

Done when local simulation passes and the guards fail correctly when the build
is deleted before `gem build`.

## 6. Edge cases and failure modes

| Case | Behavior |
|---|---|
| Bump commit `[skip ci]` triggers Gitea again | Job-level `if` guard skips; tag push on `main` only push event with branches filter does not match other branches; no loop. |
| Second merge to main before the first bump commits | `concurrency: release-main` serializes; the second run sees the bumped version on origin and bumps again. |
| Tag `v<new>` already exists (re-run/partial) | Workflow fails loudly ("refusing to re-release"); no tag move, no commit. PO resolves manually (§7 R-5). |
| GitHub mirror push fails after origin push | Origin has bump commit + tag, GitHub lacks them. Do NOT re-run the bump workflow (it would bump again); PO manually `git push github main refs/tags/vX.Y.Z`, then GitHub Actions runs. |
| `npm ci` / `npm test` fails | Workflow fails before gem build; no release created; `main` keeps the bump commit and tag (release artifact missing). Fix → PO re-runs the failed workflow run from the GitHub Actions UI (re-runs the tag job, no new bump). |
| Missing `lib/citri/dashboard/build/index.html` in gem | Release job guard exits 1 before `gh release create`. |
| Gem built from non-root cwd | `spec.files` empty → guard catches → release fails. Gemspec left unchanged (deliberate, see §12). |
| Fresh checkout without build | `/monitor` 404; Ruby contract tests fail until the frontend build recipe runs; CI always builds before `rake test`. |
| Local orphan build files | `rm -rf lib/citri/dashboard/build` before copy (recipe) purges them; they are no longer tracked. |
| Gitea also reads `.github/workflows` and sees a tag push | GitHub workflow job is skipped by `github.server_url` guard. |
| Force-push or revert on `main` | Any push to `main` triggers a bump+release (accepted: merge = publish). |
| No Node 20.19+/22.12+ available | `actions/setup-node@v4` with `node-version: '22'` pins a compatible Node (Vite 8 requirement). |

## 7. Risks and mitigations

- **R-1 Gitea runner availability / action resolution (unknown, unverified).**
  First real run on a dev PR confirms. Mitigations in order: (a) if
  `actions/setup-node@v4` cannot be resolved by the instance, drop it and use
  the runner image's `node` (require node >= 20.19; print `node -v`); (b) if
  `ruby/setup-ruby@v1` cannot be resolved, run the Ruby step in Docker
  (`docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc "gem install ... && rake test"`)
  provided the runner has the Docker socket, else install Ruby 3.3 through the
  runner image. Record which fallback was applied in the PR.
- **R-2 Secrets.** `RELEASE_TOKEN` (Gitea token, write:repository) is required
  for the bump workflow to push to `main` + tag; `GH_MIRROR_TOKEN` (GitHub PAT,
  contents: write on brocasm/citri-dashboard) for mirror pushes. PO creates
  both (checkpoint P1) and stores them as Gitea repo Actions secrets. Without
  them the first main merge fails visibly before pushing anything.
- **R-3 Tag/branch push permissions on `main`.** If Gitea branch protection
  blocks `RELEASE_TOKEN`, PO must either allow the bot/token or drop the
  protection for the bot; detect on the first main merge.
- **R-4 Mirror mechanism unknown.** The repo shows a `github` remote but no
  automation. Default design pushes explicitly from the Gitea workflow, which
  works whether or not a server-side mirror exists; at the W3 checkpoint PO
  checks Gitea repo Settings → Mirror. If a push mirror already syncs main+tags,
  delete the `git push github` lines (one-line change).
- **R-5 Partial release / recovery.** Documented per row in §6; the golden rule:
  never re-run the bump workflow after a tag exists — push the missing ref
  manually instead.
- **R-6 cachyos-ia production vs untracked build (PO decision needed before the
  untrack reaches `main`).** PO confirmed production keeps `gem build` +
  `gem install --local` from the `live` checkout. Once
  `lib/citri/dashboard/build/` is untracked, a `git pull` on `live` removes
  those files from the working tree, and `gem build` would package a gem
  WITHOUT the dashboard (`/monitor` 404 in production). The cachyos deploy must
  therefore run the frontend build before `gem build` (Node >= 20.19 required on
  cachyos), i.e. the "Production (cachyos-ia)" recipe in README Task 1.2.
  Alternative if cachyos has no Node: install the release artifact
  (`gem install https://github.com/brocasm/citri-dashboard/releases/latest/download/citri-dashboard.gem`).
  **PO checkpoint P2** before merging
  the untrack to `main`; this phase does not edit cachyos scripts (outside repo).
- **R-7 Publish is automatic after the PO merge.** Accepted, stated in README
  Release. A revert/revert-merge on main publishes another version; no
  unpublish path (tags/releases are PO-managed).
- **R-8 `main` receives a direct bot commit.** Deliberate exception to the
  "PR-only main" rule; only the `chore(release)` commit, only by the bot.
- **R-9 Gitea Actions also parses `.github/workflows/*.yml`.** Mitigated by the
  `github.server_url` guard in Task 3.1.
- **R-10 First release uses existing tag namespace.** `v0.1.0` does not exist
  yet (no tags found in repo) — first main merge produces `v0.1.1`. Acceptable;
  note in the release notes.

## 8. Tests

- **Ruby suite**: unchanged assertions; `test/dashboard_build_test.rb` wording
  updated. Run in Docker ruby:3.3 after local frontend build:
  `docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"`
  — 77+ runs, 0 failures (STATE.md baseline 77 runs / 1009 assertions).
- **Frontend suite**: `cd frontend && npm ci && npm test` — 57 tests green.
- **Workflow YAML**: parse check via ruby YAML (commands in each task).
- **Bump shell logic**: scratch-clone dry-run (Task 2.2 verify) covering
  `0.1.0→0.1.1`, second run → `0.1.2`, duplicate-tag failure.
- **Release pipeline local simulation**: Task 3.1 verify (clean tree → frontend
  build → gem build → guards → `gem install --local` → build file present in
  installed gem).
- **No new automated tests for YAML** (no framework on host; real run = test).

## 9. PO checkpoints (manual, after implementation is merged to `dev`)

- **P1 — Secrets**: create Gitea repo secrets `RELEASE_TOKEN`, `GH_MIRROR_TOKEN`;
  confirm a Gitea Actions runner with label `ubuntu-latest` exists.
- **P2 — cachyos deploy (R-6)**: update the cachyos-ia deploy step to run the
  frontend build before `gem build` (or switch to the release artifact) and
  confirm Node availability — before the untrack lands on `main`.
- **P3 — First release run (R-11)**, in order:
  1. PO merges a PR into `main` on Gitea.
  2. Gitea Actions run of `.gitea/workflows/release.yml` is green: log shows
     `0.1.0 → 0.1.1`, commit `chore(release): v0.1.1 [skip ci]`, tag `v0.1.1`
     pushed to origin and to GitHub.
  3. `git ls-remote --tags origin` and `git ls-remote --tags github` both show
     `v0.1.1`; GitHub `main` shows the bump commit.
  4. GitHub Actions "release" run on tag `v0.1.1` is green: npm ci/test/build,
     build copy, gem build, release created.
  5. GitHub Release `v0.1.1` has asset `citri-dashboard.gem`; its size is
     non-trivial and `gem spec` (downloaded) shows
     `lib/citri/dashboard/build/index.html` in files.
  6. On a clean Ruby >= 3.2 container (e.g. `docker run --rm ruby:3.3 bash -lc "gem install 'rack:~>3.0' && gem install https://github.com/brocasm/citri-dashboard/releases/latest/download/citri-dashboard.gem && ruby -e \"require 'citri/dashboard'; puts Citri::Dashboard::VERSION\""`): prints `0.1.1`, and the installed gem contains `lib/citri/dashboard/build/index.html`.
  7. `https://github.com/brocasm/citri-dashboard/releases/latest/download/citri-dashboard.gem` downloads.
- **P4 — PR gate**: a PR to `dev` shows the `ci` workflow green (frontend + Ruby).
- **P5 — main protection** (R-3): confirm `RELEASE_TOKEN` can push `main`+tags
  and the bump commit does not retrigger the release workflow.

## 10. Acceptance criteria

- [ ] R-07: `lib/citri/dashboard/build/` untracked + gitignored; stale orphans
  gone from git; fresh `frontend/build/.` copied in by CI.
- [ ] R-08: `.gitea/workflows/ci.yml` (PR gate, frontend + Ruby + untracked
  guard) and `.gitea/workflows/release.yml` (auto patch bump → commit `[skip ci]`
  → tag → push origin + GitHub mirror) exist and are green on first run.
- [ ] R-09: `.github/workflows/release.yml` builds + publishes the
  `citri-dashboard.gem` asset on tag `v*`, guarded against Gitea and against a
  build-less gem; RubyGems publish is one step to add later.
- [ ] R-10: README Installation one-liner; Development recipe + build
  prerequisite; Release section; no "committed build" claim left.
- [ ] R-11: PO manual checklist §9 P3 passes end-to-end from a clean container.
- [ ] No code change outside `.gitignore`, `test/dashboard_build_test.rb`
  (wording), `README.md`, and the three workflow files.
- [ ] No ui-phase/sketch artifacts (omitted by PO decision).
- [ ] Nothing executed before Phase 2 completion (R-04..R-06).

## 11. Assumptions

- PO creates the two Gitea secrets and has a Gitea runner labeled
  `ubuntu-latest` accepting `actions/checkout@v4`, `actions/setup-node@v4`,
  `ruby/setup-ruby@v1` (fallbacks in R-1).
- GitHub repo `brocasm/citri-dashboard` has Actions enabled and accepts tag
  pushes with a contents:write PAT.
- The GitHub release tag trigger is the Gitea-pushed tag (no GitHub-side
  workflow on `main` needed).
- Node >= 20.19 / 22.12 on the runners (Vite 8) via `setup-node 22`; Node
  present on the host for local verification; Node available on cachyos-ia (R-6)
  or the PO chooses the release-artifact install.
- RubyGems.org publication deferred (PO has no account); adding it later is one
  `gem push` step + one secret.
- `.planning/` is versioned on `dev` only; merges to `main` exclude it.

## 12. Ponytail scope notes (deliberate skips)

- **Gemspec left untouched.** `spec.files` stays cwd-relative; the release job's
  package guard (`gem spec ... files | grep index.html`) is the check instead of
  a `Dir.chdir(__dir__)` refactor. Add the refactor only if `gem build` outside
  the repo root ever becomes a supported flow.
- **No shared build script.** The copy recipe is repeated (README + 2 workflows,
  3 lines); a `scripts/build-frontend.sh` adds an indirection with no second
  consumer yet.
- **No matrix, no caching config, no artifact upload** — single job per workflow.
- **No manual bump flow** (PO decision), **no RubyGems publish step**,
  **no release notes tooling beyond `--generate-notes`**, **no actionlint
  dependency** — YAML parse + first real run.
- **No unit tests for shell/YAML logic** — dry-runs in the task verifies.
