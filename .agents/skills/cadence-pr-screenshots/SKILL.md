---
name: cadence-pr-screenshots
description: Use when preparing, opening, or updating a Cadence UI pull request to attach and verify screenshots through GitHub CLI without browser automation.
---

Capture the changed states using fictional data. Inspect the images for private details, size mobile captures for readable review, and keep review files outside the checkout. Only publish to a PR the user asked you to create or update.

1. Check `gh pr edit --help` for `--attach`. On the owner's Mac also check `/opt/homebrew/bin/gh` if PATH resolves an older binary. A missing connector upload tool does not mean GitHub uploads are unavailable.
2. Read the current description and confirm the repository, PR number and head branch. Skip already attached states that still match the change.
3. Append the missing images using one flag per file. Substitute the actual PR URL, paths and unique descriptive alt text.

```sh
gh pr view "$pr_url" --json url,headRefName,body
gh pr edit "$pr_url" --attach './today.png#Today before starting' --attach './preview.png#Workout preview'
gh pr view "$pr_url" --json body --jq .body
```

4. Verify each expected caption has its own GitHub user-attachments URL, prior content remains intact and no local image references remain. Even a failed command can publish some files. Re-read before retrying and retry only missing files once after fixing the cause. If the body cannot be verified, stop and report the uncertainty.

If upload is unavailable, keep the captures locally and report the paths and blocker. Never use computer use, browser automation, external image hosts or commits to work around upload failures.
