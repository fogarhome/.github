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
- **Fork model: only org owners have write access.** Collaborators (the `colaboradores` team) get read access, fork the repo and open PRs from their fork, so only owners can merge, and fork PRs never see the repo's secrets. `check` reports any other team, or direct collaborator who is not an owner, with write, maintain or admin. Owners merge normally once `test` passes (also from the mobile app). The owner bypass (PR-only, never direct pushes) is an escape hatch for PRs whose checks cannot run, e.g. bot PRs created with the Actions token; it also skips the checks. The release bot can push to `main` (version commit and tag) where the repo releases, unless `bot_push` is `false` in `org/repos.json`.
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

Configured per-repo via `.github/workflows/release.yml` + `.releaserc.json`.

### How it works
1. You merge a PR to `main` with a conventional commit title
2. GitHub Actions pushes to `main`, triggering the release workflow
3. semantic-release analyses the commit messages since the last release
4. It bumps the version (`patch`, `minor`, or `major`), updates `CHANGELOG.md`, and creates a GitHub Release

### Requirements per repo

**Python repos** (jota-gateway, jota-speaker, jota-voice, jota-wake-trainer):
- `.releaserc.json` (no `@semantic-release/npm` — use pyproject.toml)
- `CHANGELOG.md` (initially empty)
- `.github/workflows/release.yml`
- `APP_ID` + `APP_PRIVATE_KEY` secrets (GitHub App token)

**C++ repos** (jota-transcriber):
- Same structure but C++ build in CI

### Release workflow template

```yaml
name: Semantic Release

on:
  push:
    branches:
      - main

jobs:
  release:
    runs-on: ubuntu-latest
    permissions:
      contents: write
      issues: write
      pull-requests: write
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0

      - name: Generate Token from Jota-App
        id: generate_token
        uses: tibdex/github-app-token@v2
        with:
          app_id: ${{ secrets.APP_ID }}
          private_key: ${{ secrets.APP_PRIVATE_KEY }}

      - name: Setup Node.js
        uses: actions/setup-node@v6
        with:
          node-version: 'lts/*'

      - name: Install Semantic Release
        run: |
          npm install -g semantic-release \
            @semantic-release/changelog \
            @semantic-release/git \
            @semantic-release/github

      - name: Run Semantic Release
        env:
          GITHUB_TOKEN: ${{ steps.generate_token.outputs.token }}
        run: npx semantic-release
```

### .releaserc.json template

```json
{
  "branches": ["main"],
  "plugins": [
    "@semantic-release/commit-analyzer",
    "@semantic-release/release-notes-generator",
    "@semantic-release/changelog",
    [
      "@semantic-release/git",
      {
        "assets": ["CHANGELOG.md"],
        "message": "chore(release): ${nextRelease.version} [skip ci]\n\n${nextRelease.notes}"
      }
    ],
    "@semantic-release/github"
  ]
}
```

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
- [ ] `.releaserc.json` — semantic release config
- [ ] `.github/workflows/test.yml` — lint + unit + integration
- [ ] `.github/workflows/release.yml` — semantic release
- [ ] `.github/dependabot.yml` — automated dependency updates
- [ ] `.gitignore` — appropriate for the language

### GitHub Settings
- [ ] Branch protection on `main` (require PR + status checks)
- [ ] Secrets: `APP_ID`, `APP_PRIVATE_KEY` (for semantic-release)
- [ ] Topics: set meaningful tags (e.g. `tts`, `kokoro`, `websocket`, `python`)

---

## Secrets Reference

| Secret | Used by | Purpose |
|---|---|---|
| `APP_ID` | release workflow | GitHub App ID (numeric) |
| `APP_PRIVATE_KEY` | release workflow | GitHub App private key (PEM) |
| `HA_TOKEN` | Home Assistant scripts | HA long-lived access token |

Store secrets at: **Repo Settings → Secrets and variables → Actions**
