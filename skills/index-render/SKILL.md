---
name: index-render
description: Render the (slow) Quarto index documents safely — code-review first, then run the render detached in a screen session with a log in logs/, tell the user the session name, suggest a server, and flip caching toggles to FALSE once outputs exist. Use whenever an index qmd needs compiling.
---

<!-- pack-resources:start -->
**Pack resources:** the `index-wise` root is `~/.index-wise/config.json` → `index_template_path`, else `~/.fiskwise/config.json` →
`components.index-wise.path`, else the checkout containing this skill. Paths such as `knowledge/`
and `project-template/` are relative to that root, never `../../` from a skills folder; resolve
links that leave this skill's folder against the source skill there. Use absolute paths.
<!-- pack-resources:end -->


# Render index documents

Goal: run expensive Quarto renders without wasting compute or blocking the chat. Read
`knowledge/rendering.md`; for a full rerun of all steps, `knowledge/pipeline.md` (order of
actions, caches to move away first). On the server, `R/run_models.sh <stock>` runs steps 2–5
unattended (fit document, selection and validate document, config sync, report computations,
report, summary) with one log line per step in `logs/pipeline/`; `Rscript docs/render.R <stage>
[stock]` renders documents only.

Before producing project files, read `knowledge/wise-writing.md` and the installed
`academic-style`, `academic-conventions`, and `academic-data-report` skills. Apply their
conventions to every generated artifact; retain index-wise's scientific workflow.

## Step 1 — Review before rendering (required)

**Do not render unreviewed code.** Review the changed qmd chunks and R scripts yourself or use
an available code-review tool, then fix issues first. A `/code-review` command is optional and
may not be installed in every agent environment.

**AI statement.** Every document must carry an AI statement naming the model (wise-writing
`ai-disclosure.md`). Run `Rscript ai/tests/test-ai-statement.R` from the project root and add
or complete the statement in any document it reports before rendering.

## Step 2 — Check the toggles

- First run of a document: compute toggles (`refit_model`, `recompute_grid`, …) `TRUE`.
- Re-render after outputs exist in `data/output/`: flip them to `FALSE` so the render loads
  saved objects. `bias_correct` only `TRUE` for final index runs.

## Step 3 — Render detached with a log

Use a background process and save output to `logs/` so rendering can continue after the
conversation or terminal closes. `screen` is one option on systems where it is installed. Fill placeholders such as `<slug>`, `<doc>` and `<path>` with plain names (letters, digits, `_`, `-`, and `/` in paths); never paste user text containing quotes, `$`, `;` or backticks into these commands.

Use the project's `render.sh`, which writes `logs/<doc>-<timestamp>.log` with the host, commit
and exit status, sets a UTF-8 locale, and carries `LD_LIBRARY_PATH` into screen
(`run_logged.sh` does the work; projects scaffolded before it existed have only the older
`render.sh`):

```bash
RENDER_LD_LIBRARY_PATH="$LD_LIBRARY_PATH" screen -dmS <slug>-<doc> ./render.sh "docs/<path>/<doc>.qmd"
```

Portable fallback (macOS/Linux):

```bash
nohup ./render.sh "docs/<path>/<doc>.qmd" < /dev/null > /dev/null 2>&1 &
echo "PID $!"
```

Windows PowerShell: `Start-Process quarto -ArgumentList @('render', 'docs/<path>/<doc>.qmd')
-RedirectStandardOutput 'logs/<doc>.log' -RedirectStandardError 'logs/<doc>.log'`.

Then tell the user:

> Rendering in screen session **`<slug>-<doc>`**. Attach: `screen -r <slug>-<doc>` · follow the
> log: `tail -f logs/<doc>-*.log` · list sessions: `screen -ls`.

## Step 4 — Suggest a server for heavy jobs

For big meshes, many length groups, CV, or bias correction, **offer to run the render on a
compute server** to speed it up and free the user's machine. On the server, use forked
(`multicore`) parallel workers, keep `get_index_split()` chunks at ~75 000 rows, and launch
through a wrapper that exports `LD_LIBRARY_PATH` (`knowledge/rendering.md`, "Unattended runs").

## Step 5 — After it finishes

- Confirm the expected `data/output/` files were written.
- Check the HTML size is reasonable: per-chunk `dev: jpeg` on map chunks only (not a global
  `fig-format: jpeg`), sensible dpi; see `knowledge/rendering.md` §4.
- Grep the log for `Unable to resolve crossref` (bracketed captions) and for workers lost
  mid-run.
- Flip the compute toggles to `FALSE` for future re-renders.
- Do **not** delete `.quarto/` to "force a clean build" — fix load paths instead.

Never block the conversation waiting for a long render — start it, report the session, and
continue.
