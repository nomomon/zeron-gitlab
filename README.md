# GitLab for Zeron

A [Zeron](https://zeron.sh) plugin that does for GitLab merge requests what Zeron's built-in GitHub plugin does for pull requests.

- **Sidebar badge:** each session working on a branch with a merge request shows it beside its title (open, draft, merged or closed, with its `!number`). Clicking it opens the merge request in the chat's panel.
- **Hover card and panel row:** the merge request's title and state, plus whether its pipeline passed, failed or is running.
- **Merge request viewer** (a panel tab):
  - **Summary:** the pipeline's jobs, the description, approvals (approve or revoke), merge status, and a Merge (or "Merge when pipeline succeeds") button with squash and delete-branch switches. Also a comment box.
  - **Changes:** every file's diff.
  - **Activity:** comments, line comments and approvals, in order.
  - **Header actions:** refresh, copy link, open on GitLab, mark as draft or ready, close, reopen.
- **Merge requests page:** a sidebar page that lists a project's open merge requests, filtered to yours, waiting for your review, or all. You can search them and open each one in the page's panel.

Everything is drawn with Zeron's design system, so it follows your theme and template.

## How it talks to GitLab

Through [`glab`](https://gitlab.com/gitlab-org/cli), GitLab's CLI, signed in as you. The plugin never sees a token. It calls GitLab's REST and GraphQL APIs with `glab api`, and caches answers in its own SQLite database so things show at once.

A session's GitLab project comes from its folder's git remotes (`origin`, `upstream` or `gitlab` first). Its merge request is the one whose source branch is the session's branch, in that project. Matching is never by branch name alone.

The watcher polls sessions on screen or working every 30 seconds, and sessions active in the last two weeks every 10 minutes. It asks GitLab once per host per round, using one GraphQL query that covers many projects and branches.

## Install

1. Install and sign in to glab:
   ```sh
   brew install glab
   glab auth login                              # gitlab.com
   glab auth login --hostname git.example.com   # a self-managed GitLab
   ```
2. In Zeron: **Settings → Plugins → Install…**, and give it this repository's URL. Or ask an agent to call `install_plugin { url: "https://github.com/nomomon/zeron-gitlab" }`.
3. Allow it when Zeron asks. It runs `glab` and `git` as you, which is why Zeron asks every time.

### Self-managed GitLab

Hosts with `gitlab` in their name (`gitlab.example.com`) are recognised automatically. For any other host, add it under **Settings → Plugins → GitLab → Self-managed GitLab hosts** (comma-separated).

## Files

| file | what it does |
|---|---|
| `init.luau` | wires everything into Zeron: badges, hover-card row, panel row, the `gitlab-mr` tab, the Merge requests page |
| `glab.luau` | runs `glab api` (a small queue, shared in-flight reads, plain error messages) and the SQLite cache |
| `mrs.luau` | GitLab projects from git remotes; merge requests, diffs, approvals, notes, pipeline jobs; actions |
| `watch.luau` | keeps each session's merge request up to date |
| `badge.luau`, `card_row.luau`, `panel_row.luau` | the sidebar badge, hover-card row and panel-home row |
| `viewer.luau` | the merge request tab |
| `board.luau` | the Merge requests page |
| `locales/en.json` | its words |
| `zeron.luau` | Zeron's plugin SDK (generated; part of the signature) |

## Developing

The plugin lives in `~/.zeron/plugins/gitlab`. Zeron re-signs and reloads it on every save, so `zeron-plugin.json`'s `signature` always matches the files as committed. See Zeron's plugin guide (`~/.zeron/docs/plugins.md`).
