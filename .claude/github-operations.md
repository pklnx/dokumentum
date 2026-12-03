# GitHub operations

Read before the first GitHub write (CLAUDE.md, "GitHub operations"). Local sessions use `gh`; cloud sessions have no `gh` and use the GitHub MCP tools (load them via ToolSearch). Same operation, same rules. The coordinator uses the table, and sub-coordinators use it within their scope (their issue, its sub-issues and their PR, `docs/development/process.md` section 2, item 12); the rows "Coordinator waits for CI" and "Merge" are the coordinator's only.

| Operation | Local (`gh`) | Cloud session (MCP / session tools) |
|---|---|---|
| Read an issue and its comments | `gh issue view <n> --comments` | `mcp__github__issue_read` method `get`, then `get_comments` |
| Comment on an issue or PR | `gh issue comment` / `gh pr comment` | `mcp__github__add_issue_comment` (PR number as `issue_number`) |
| Change labels | `gh issue edit --add-label/--remove-label` | `mcp__github__issue_write` method `update` with `labels`: **replaces the whole set**, so read the current labels first (`issue_read` method `get_labels`) |
| Create a sub-issue and link it | `gh issue create`, then `gh api -X POST repos/pklnx/dokumentum/issues/N/sub_issues -F sub_issue_id=<issue .id>` | `mcp__github__issue_write` method `create` with `parent_issue_number: N`; for an existing issue `mcp__github__sub_issue_write` method `add` with `sub_issue_id` (the issue's id, not its number) |
| Open a PR with a label | `gh pr create --label <l>` | `mcp__github__create_pull_request` (cannot set labels), then `mcp__github__issue_write` method `update` with `labels` on the PR number |
| Read a PR and its diff | `gh pr view`, `gh pr diff` | `mcp__github__pull_request_read` method `get`, `get_diff` (`get_files` for the file list) |
| Read check status once (a sub-coordinator reads it once before it hands back `approved head`; `docs/development/process.md` section 6) | `gh pr checks <n>` | `mcp__github__pull_request_read` method `get_check_runs` (plus `get_status` for commit statuses) |
| Coordinator waits for CI, coordinator only (first wait until the checks appear, in both columns; `app-tests` appears only after the coordinator's pre-merge gate, see `docs/development/checks.md`, "The pre-merge gate") | background `gh pr checks <n> --watch --interval 120 >/dev/null 2>&1; gh pr checks <n>` | `mcp__claude-code-remote__subscribe_pr_activity` on the PR wakes the coordinator; optionally one `mcp__claude-code-remote__send_later` check-in that reads `get_check_runs` as a safety net; `unsubscribe_pr_activity` after merge or close |
| Merge, coordinator only | `gh pr merge <n> --squash --match-head-commit <sha>`, with the SHA `app-tests` was posted for; never `--admin` (`process.md` section 2, item 10) | `mcp__github__merge_pull_request` with `merge_method: squash`, `expectedHeadSha: <sha>`; it has no admin flag; the ruleset has no bypass since pklnx/dokumentum-legacy#394's S3, so check `app-tests` and the Linux checks on that head first (`process.md` section 2, items 2 and 10) |
| Create a milestone | `gh api -X POST repos/pklnx/dokumentum/milestones -f title=<title> -f description='<goal>'` | no MCP tool: REST fallback (below), `POST repos/pklnx/dokumentum/milestones` with `{"title":"<title>","description":"<goal>"}` |
| Rename or close a milestone | `gh api -X PATCH repos/pklnx/dokumentum/milestones/<number> -f title=<title>` / `-f state=closed` | REST fallback, `PATCH repos/pklnx/dokumentum/milestones/<number>` with `{"state":"closed"}` or `{"title":"<title>"}` |
| List milestones (with numbers) | `gh api 'repos/pklnx/dokumentum/milestones?state=all'` | REST fallback, `GET repos/pklnx/dokumentum/milestones?state=all` |
| Assign an issue or PR to a milestone | `gh issue edit <n> --milestone <title>` (`gh pr edit` for a PR) | `mcp__github__issue_write` method `update` with `milestone`: the milestone **number**, not its title |

## REST fallback in cloud sessions
Rule: the channel is the coordinator's to use; each operation keeps its own owner ([`process.md`](../docs/development/process.md) section 2), and a refusal by policy stays undone and is reported.

Maintainer decision (2026-11-01): the coordinator performs GitHub operations that have no MCP tool itself (milestones above); it does not hand them to the maintainer. In a cloud session without `gh`, the coordinator calls the GitHub REST API (the paths in the table above) with the session's own credentials, only for the repositories in the session's scope.

- Use it only where no MCP tool covers the operation; everything else stays on the MCP tools.
- Send JSON bodies built with a JSON encoder, never by hand, with the header `Content-Type: application/json`.
- Never print or log a credential.
