# Jota Project — Standards & Conventions

This document defines the standards, workflows, and CI/CD setup for all repositories in the Jota-project organization.

---

## Branch Protection (as code)

The Free plan has no org-wide rulesets, so `main` is protected repo by repo with `scripts/fogar-repos.sh`. The wanted state lives in `org/ruleset-main.json` and `org/repos.json`; never change it by hand in the GitHub UI.

```
scripts/fogar-repos.sh check            # read-only: what drifts from the standard (exit 1 if anything)
scripts/fogar-repos.sh apply <repo>     # bring a repo to the standard (idempotent)
```

New repo: add one line to `org/repos.json`, then run `apply` for it.

### What every repo gets
- **Pull request required** to change `main`; no force-push, no deletion; review threads must be resolved.
- **Fork model: only org owners have write access.** Collaborators (the `colaboradores` team) get read access, fork the repo and open PRs from their fork, so only owners can merge, and fork PRs never see the repo's secrets. `check` reports any other team, or direct collaborator who is not an owner, with write, maintain or admin. Owners merge normally once `test` passes (also from the mobile app). The owner bypass (PR-only, never direct pushes) is an escape hatch for PRs whose checks cannot run, e.g. bot PRs created with the Actions token; it also skips the checks. The release bot can push to `main` (version commit and tag) where the repo releases, unless `bot_push` is `false` in `org/repos.json`. `bot_push: false` needs `commit-assets: ""` in the repo's release caller (otherwise the release fails when it pushes to `main`), so those repos get no CHANGELOG.md update on `main`.
- **One required check, `test`:** an aggregate job in the CI that only passes when every other job passes, and the branch must be up to date with `main` (strict). Every code repo must have a useful CI that runs its tests on each PR. Repos marked `ci: pending` in `org/repos.json` have no required check until they get that job (so their PRs are not blocked forever); `check` reports them.
- **Secret scanning, push protection and Dependabot security updates** enabled.
- **Immutable releases** where the repo releases: once published, a release's files and tag cannot change.
- A **`release` environment** limited to `main`. An org owner adds `APP_ID` and `APP_PRIVATE_KEY` of the release bot there (the script only warns if they are missing). Never store that key as a repo secret: `check` reports it.
- Files that go in through a PR (`apply` only reports them): `.github/CODEOWNERS`, `.github/dependabot.yml`, `.github/workflows/release.yml`.

### Why
Without these, anyone (including bots) can push directly to `main`. That breaks semantic-release, pollutes the git history, and makes it impossible to track what changed in each release.

---

## Language

Everything in fogarhome repositories is written in English: README, `docs/`, CHANGELOG, AGENTS.md / CLAUDE.md, code comments, docstrings, log and error messages, commit messages, and PR and issue titles and bodies.

The only exception is end-user text with translations (i18n): English is the source language, and other languages (e.g. `translations/es.json`, the `es` locale of a website) stay as translations. The same rule is injected into every repo's `AGENTS.md` by [fogar-skills](https://github.com/fogarhome/fogar-skills) (`rules/english.md`).

---

## Pull Requests

### Workflow
1. **Create a branch** from `main` — never work on `main` directly
   ```
   git checkout main && git pull origin main
   git checkout -b feat/my-feature
   ```
2. **Commit your changes** following the commit convention below
3. **Open a PR** — the PR title becomes the merge commit message
4. **Wait for CI** — tests must pass
5. **Merge** — use **Squash and merge** (preferred) or **Merge commit**

### PR Title Convention (important!)

The PR title is used as the **merge commit message** and by semantic-release to determine the version bump. Format:

```
<type>(<scope>): <description>
```

**Types:**
| Type | When to use | Version bump |
|---|---|---|
| `feat` | New feature | Minor |
| `fix` | Bug fix | Patch |
| `perf` | Performance improvement | Patch |
| `refactor` | Code restructure (no behavior change) | None |
| `docs` | Documentation only | None |
| `test` | Tests only | None |
| `ci` | CI/CD changes | None |
| `chore` | Maintenance, deps, build changes | None |
| `BREAKING CHANGE` | Breaking API change | Major |

**Examples:**
```
feat(speaker): add GET /v1/voices endpoint
fix(gateway): prevent websocket reconnection loop on downstream timeout
ci: add dependabot for Python dependencies
docs: update architecture diagram
```

### PR Description

Every PR must include:

```markdown
## Summary
What does this PR do?

## Changes
- bullet points of what changed

## Testing
How was this tested? (unit tests, integration tests, manual test)

## Notes
Any known limitations, side effects, or things reviewers should pay attention to.
```

---

## Semantic Release

Every repo that releases calls the shared workflow, `fogarhome/.github/.github/workflows/release.yml` (see its header for the inputs). The shared workflow owns the semantic-release config and creates the release bot token itself: no `.releaserc*`, no token step and no semantic-release install in the repo.

### How it works
1. You merge a PR to `main` with a conventional commit title
2. The push to `main` triggers the repo's `release` workflow, which calls the shared one
3. semantic-release analyses the commit messages since the last release
4. It bumps the version (`patch`, `minor`, or `major`), updates `CHANGELOG.md`, and creates a GitHub Release

### Caller (`.github/workflows/release.yml` in the repo)

```yaml
name: release

on:
  push:
    branches: [main]
  workflow_dispatch:

permissions: {}

jobs:
  release:
    uses: fogarhome/.github/.github/workflows/release.yml@main
    # The release environment secrets (bot key) only reach a workflow from another repo this way.
    secrets: inherit
    permissions:
      contents: write
      id-token: write
      attestations: write
```

Add `with:` (`build`, `version-cmd`, `commit-assets`, `dist-dir`) when the repo publishes files or keeps a version file.
If the repo has `"bot_push": false` in `org/repos.json`, set `commit-assets: ""`: the bot cannot push to its `main`, so the release commits nothing back (CHANGELOG.md is not updated on `main`; the notes stay in the GitHub Release).
`APP_ID` and `APP_PRIVATE_KEY` are stored only in the `release` environment (never as repo secrets).

---

## Dependabot

Configured per-repo via `.github/dependabot.yml`. Updates dependencies automatically via PRs.

### Template

```yaml
version: 2
updates:
  # Python dependencies
  - package-ecosystem: "pip"
    directory: "/"
    schedule:
      interval: "weekly"
      day: "monday"
    open-pull-requests-limit: 5
    labels:
      - "dependencies"
      - "python"

  # Docker base images
  - package-ecosystem: "docker"
    directory: "/"
    schedule:
      interval: "weekly"
      day: "monday"
    open-pull-requests-limit: 3
    labels:
      - "dependencies"
      - "docker"

  # GitHub Actions versions
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "monthly"
    open-pull-requests-limit: 3
    labels:
      - "dependencies"
      - "github-actions"
```

### C++ repos (add to dependabot.yml)

```yaml
  # C++ dependencies (CMake submodules like whisper.cpp)
  - package-ecosystem: "gitsubmodule"
    directory: "/"
    schedule:
      interval: "weekly"
    open-pull-requests-limit: 3
    labels:
      - "dependencies"
      - "submodule"
```

---

## CI/CD Testing

Every code repo must have a CI workflow (usually `.github/workflows/test.yml`) that runs on every push and PR and ends in an aggregate job named `test`, the only required check.

### Python template

```yaml
name: Tests

on:
  push:
    branches: ["**"]
  pull_request:
    branches: [main]

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7

      - name: Set up Python
        uses: actions/setup-python@v5
        with:
          python-version: "3.12"
          cache: pip

      - name: Install dependencies
        run: pip install -e ".[dev]"

      - name: Lint (ruff)
        run: ruff check src/ tests/

      - name: Unit tests
        run: pytest tests/unit/ -v

      - name: Integration tests
        run: pytest tests/integration/ -v
```

### Required dev dependencies
```toml
[project.optional-dependencies]
dev = [
    "pytest>=8",
    "pytest-asyncio>=0.23",
    "ruff>=0.4",   # linting
    "httpx>=0.27", # HTTP testing
    "respx>=0.21", # mock HTTP
]
```

---

## Commit Message Convention

Use conventional commits for all commit messages (same format as PR titles):

```
feat(speaker): add per-request voice override
fix(gateway): handle nil context in auth middleware
ci: add dependabot for Python dependencies
```

This is enforced by semantic-release's commit analyser. squash-merged PR titles are also interpreted as commits, so the PR title is the most important place to get the format right.

---

## Repository Structure Checklist

When creating a new repo, set up from day 1:

### Files
- [ ] `README.md` — with quick start, architecture, and API reference
- [ ] `CHANGELOG.md` — initially empty
- [ ] `.github/workflows/test.yml` — lint + unit + integration
- [ ] `.github/workflows/release.yml` — semantic release
- [ ] `.github/dependabot.yml` — automated dependency updates
- [ ] `.gitignore` — appropriate for the language

### GitHub Settings
- [ ] Branch protection on `main` (require PR + status checks)
- [ ] `APP_ID` and `APP_PRIVATE_KEY` are stored only in the `release` environment (never as repo secrets)
- [ ] Topics: set meaningful tags (e.g. `tts`, `kokoro`, `websocket`, `python`)

---

## Secrets Reference

| Secret | Used by | Purpose |
|---|---|---|
| `APP_ID` | release workflow | GitHub App ID (numeric) |
| `APP_PRIVATE_KEY` | release workflow | GitHub App private key (PEM) |
| `HA_TOKEN` | Home Assistant scripts | HA long-lived access token |

`APP_ID` and `APP_PRIVATE_KEY` are stored only in the `release` environment (never as repo secrets): **Repo Settings → Environments → release**. Other secrets: **Repo Settings → Secrets and variables → Actions**.
