---
name: release
description: Bump Shooot's version, update CHANGELOG.md and ROADMAP.md, commit, tag, push and publish the GitHub release that triggers the signed build and the Homebrew update. Use when the user asks to release, ship a version, or bump the version.
user-invocable: true
allowed-tools: Read, Edit, Bash, AskUserQuestion
---

# Release Shooot

The version lives in **two places** that must stay in sync:

1. `project.yml` — `MARKETING_VERSION: "X.Y.Z"`.
2. `CHANGELOG.md` — one `## X.Y.Z — YYYY-MM-DD` section per version, newest first.
   The site page `/changelog` is built from this file, and the GitHub release notes come from it.

`ROADMAP.md` lists what's planned; shipped items leave it at release time.

Publishing a GitHub release runs `.github/workflows/release.yml`: tests, signed universal build,
zip attached to the release, Homebrew tap updated. Pushing `CHANGELOG.md` to main redeploys the site.

## Steps

### 1. Pick the version

- Current version: `MARKETING_VERSION` in `project.yml`, and the latest tag (`git tag --sort=-v:refname | head -1`).
- List what changed since the last tag: `git log <last-tag>..HEAD --oneline` plus uncommitted work (`git status`).
- Propose a bump from those changes: **patch** for `fix:` only, **minor** if any `feat:`, **major** only on request.
  Ask the user only if it is ambiguous.

### 2. Write the changelog entry

Add a section at the top of `CHANGELOG.md`, under the intro paragraph:

```markdown
## X.Y.Z — YYYY-MM-DD

### Added | Changed | Fixed | Removed

- One line per change, written for users (what they see), not for developers. English.
```

Leave out CI, refactors and internal changes that users don't notice. Use today's date.

### 2b. Update the roadmap

Open `ROADMAP.md`. Remove every item this release ships (fully shipped only; if partly done, reword it
to what remains). If a section ends up empty, keep its heading with `- Nothing yet.` Never name
competitors in the roadmap. Show the user what was removed.

### 3. Bump project.yml

Set `MARKETING_VERSION: "X.Y.Z"`. Leave `CURRENT_PROJECT_VERSION` alone (CI sets the build number).

### 4. Check

- `git diff` — show the user the changes.
- Build the app: `xcodegen generate && xcodebuild -project Shooot.xcodeproj -scheme Shooot -configuration Debug build CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual -quiet`
- If `site/` or `CHANGELOG.md` changed: `cd site && npm run build` must pass.

### 5. Commit, tag, push

Follow the `commit-message` skill (no AI mention, no Co-Authored-By line). Commit the feature or fix
on its own first if it is not committed yet, then:

```sh
git add CHANGELOG.md ROADMAP.md project.yml
git commit -m "chore: release vX.Y.Z"
git tag vX.Y.Z
git push origin main
git push origin vX.Y.Z
```

### 6. Publish the GitHub release

Release notes = the version's section of the changelog, without its heading:

```sh
awk '/^## X\.Y\.Z /{f=1;next} /^## /{f=0} f' CHANGELOG.md > /tmp/notes.md
gh release create vX.Y.Z --title "Shooot X.Y.Z" --notes-file /tmp/notes.md
```

### 7. Follow up

- Watch the build: `gh run list --workflow release.yml --limit 1`, then `gh run watch <id> --exit-status`.
- When it is green, check the zip is attached (`gh release view vX.Y.Z`) and tell the user.

## Rules

- Never `--force` a push, never move or delete an existing tag.
- Tags are always `vX.Y.Z`; the release workflow rejects anything else.
- If a step fails, stop and explain; do not continue to the next one.
