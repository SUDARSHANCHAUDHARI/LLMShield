#!/usr/bin/env bash
#
# Move the floating major tag (v1, v2, …) onto the commit that was just released.
#
# Why this exists: README tells people to use the action as
# `SUDARSHANCHAUDHARI/LLMShield@v1`, which is the GitHub Action convention — a tag that is
# moved forward to every 1.x release so users get fixes without editing their workflow.
# semantic-release creates the immutable `v1.2.3` tag and nothing else, so without this the
# floating tag sits wherever it was first created (issue #69: it was stuck on v1.12.0).
#
# Run from @semantic-release/exec's successCmd, so it only fires when a release was actually
# published. On a push to main that produces no release, it never runs — a plain workflow step
# would have moved the tag onto a non-release commit.
#
# The ref is updated through the API rather than `git push`, because the release job checks out
# with persist-credentials: false and has no pushable remote. GITHUB_TOKEN already carries
# contents: write in that job, and gh reads it from the environment.
#
# Side effect to know about: once the tag moves, any existing clone holding the old v1 fails
# `git fetch --tags` with "would clobber existing tag", and semantic-release fetches tags on
# every run. CI is unaffected because each job clones fresh; a local checkout needs
# `git fetch --tags --force` once. Measured locally on 2026-11-29 after the first move.
#
# Tag protection: ruleset `protect-release-tags` covers refs/tags/v*.*.*, so the release tags
# stay immutable while v1 stays movable. If this script starts failing with "repository rule
# violations", that ruleset's include pattern has been widened back to refs/tags/v* and needs
# narrowing again — do not work around it by disabling the ruleset.
set -euo pipefail

VERSION="${1:-}"

if [ -z "$VERSION" ]; then
  echo "::error::move-major-tag.sh needs the released version as its first argument" >&2
  exit 2
fi

if [ -z "${GITHUB_REPOSITORY:-}" ] || [ -z "${GITHUB_SHA:-}" ]; then
  echo "::error::GITHUB_REPOSITORY and GITHUB_SHA must be set; this script is meant to run in Actions" >&2
  exit 2
fi

# A prerelease (1.13.0-beta.1) must not capture the floating tag that stable users follow.
# The current config releases only from main with no prerelease channel, so this is a guard
# against a future channel being added without anyone revisiting this script.
case "$VERSION" in
  *-*)
    echo "Prerelease $VERSION — leaving the floating major tag where it is."
    exit 0
    ;;
esac

MAJOR="${VERSION%%.*}"

# Refuse anything that is not a plain number, so a malformed version can never be interpolated
# into a ref path.
case "$MAJOR" in
  '' | *[!0-9]*)
    echo "::error::could not read a numeric major version out of '$VERSION'" >&2
    exit 1
    ;;
esac

TAG="v$MAJOR"
REF="refs/tags/$TAG"

echo "Moving $TAG to $GITHUB_SHA (release $VERSION)"

# Update first. A 404 here means the tag does not exist yet — the first release of a new major
# — so it is created instead. The exit status is what decides; the 404 body itself arrives on
# stdout, so testing the output for emptiness would call a missing tag present.
if gh api --method PATCH "repos/$GITHUB_REPOSITORY/git/$REF" \
  -f sha="$GITHUB_SHA" -F force=true >/dev/null 2>/tmp/move-major-tag.err; then
  echo "Updated $TAG."
elif gh api --method POST "repos/$GITHUB_REPOSITORY/git/refs" \
  -f ref="$REF" -f sha="$GITHUB_SHA" >/dev/null 2>>/tmp/move-major-tag.err; then
  echo "Created $TAG."
else
  echo "::error::could not point $TAG at $GITHUB_SHA" >&2
  cat /tmp/move-major-tag.err >&2 || true
  exit 1
fi

# Read the ref back rather than trusting the write, and fail loudly on a mismatch: a silent
# no-op here would leave users on @v1 running an old action definition with nothing to show it.
ACTUAL="$(gh api "repos/$GITHUB_REPOSITORY/git/$REF" --jq '.object.sha')"

if [ "$ACTUAL" != "$GITHUB_SHA" ]; then
  echo "::error::$TAG points at $ACTUAL, expected $GITHUB_SHA" >&2
  exit 1
fi

echo "Verified: $TAG → $ACTUAL"
