---
name: deepge
license: Apache-2.0
description: Runs the web servers of DeepGE, a unified web and MCP genome editing platform, through the DeepGE MCP/API, follows the job to its end and reports the results with the papers that must be cited. Use when the user names DeepGE or one of its web servers, or wants to run a genome editing analysis on DeepGE.
---

# DeepGE

DeepGE is a unified web and MCP genome editing platform. It offers web servers, and each has its own inputs. `list_web_servers` and `describe_web_server` say which web servers exist and what each one takes, so nothing about them is assumed here. The results are research results, and the papers behind them are to be cited.

## Connect

The DeepGE tools are `list_web_servers`, `describe_web_server`, `submit_job`, `get_job_status`, `get_job_results` and `get_citations`. An agent may show them with a prefix, such as `mcp__DeepGE__`.

If none of them is available, the DeepGE MCP server is not connected. Run the job with the scripts (below), or tell the user how to add the server. Do not make up results:

- Claude Code: `claude mcp add --transport http DeepGE https://deepcrispr.info/mcp`
- Codex: `codex mcp add DeepGE --url https://deepcrispr.info/mcp`

A site with sign-in answers a program that has not signed in with a request to sign in. The user adds the server alone with that site's address in place of `https://deepcrispr.info` (the Claude Code plugin always uses that address), then signs in once, in the browser, as themselves: `claude mcp login DeepGE` in Claude Code or `codex mcp login DeepGE` in Codex.

When the server connects it sends its own instructions: how to run a web server, the limits, and the rule on citing. Follow them. They are the source for how the tools work; this skill adds what to do around them.

## Run a job

1. Choose the web server from `list_web_servers` by what its tagline says it does. Ask the user when two fit.
2. Read `describe_web_server`. The inputs, what must be provided, the presets and the ready examples decide the request: use only the input names and option values it lists. `must_provide` is what the form asks for as it opens, not the only way to run the web server: where an input says in which form the target is given, its options are the forms the web server takes, and each input's `shown_when` says which choices show it. `how_to_use`, `help`, `more_information` and `about` are the website's own words on the web server's choices and results, each where the web server has one. Read them before you explain a choice or a result, rather than from memory.
3. Ask the user for what the request depends on and the user has not given, as `describe_web_server` lists it. Do not guess it, and do not fill it from an example. Keep the form the user used, a name or an identifier in place of a sequence, where the web server takes that form: a target given that way needs no separate tool to look it up.
4. A check with `submit_job` and `dry_run` set to true is optional. It costs nothing and lists every input to correct, so use it while a request is still in doubt. A request the user has given in full can go straight to the submission: a request that cannot be run is refused the same way, and nothing is submitted and nothing counted.
5. Tell the user what is about to be submitted, then submit it. The answer gives the `job_id`. Take the id from that answer, give it to the user, and never make one up.
6. Follow the job with `get_job_status` and `wait` until `done` is true. A job can take from seconds to many minutes. If it failed, say so with the message that comes with it, and offer to correct the request.
7. Read `get_job_results`: the files with download links, and the first lines of each table. A link ends after a time that the answer states, and the files themselves are deleted on the date it names (`results_deleted_after`).

Inputs are sent to the DeepGE service. On a site without sign-in anyone who has a job's id can read its results, so ask the user before submitting inputs that are not published.

Five rules around those steps:

- **A web server that answers at once.** Where `describe_web_server` says `answers_at_once`, the web server shows published data: `submit_job` answers with the table its search shows, and there is no `job_id` to follow and no `wait`. Choose the rows with `offset`, `limit`, `find`, `sort_by` and `descending`.
- **Ask for the order.** `sort_by` puts every row the search found in order before `offset` and `limit` take any, so ask the site for the order rather than sorting the rows of one answer. An answer can hold part of the table: its `message` says which rows came, and `table.next_offset` where the rest starts.
- **A file input takes what the file holds.** Give the text of the file, not its name or its path: read the file first, and send it as text or as `{"filename": ..., "content": ...}`. A file larger than the size of a request sent as JSON (`limits.request_bytes`) goes through the scripts' `--file`, which MCP has no part for.
- **The status call gives the log.** `get_job_status` with `logs` also gives what the job printed, in any status, so a job that is still running shows the lines so far. `tail`, `offset` and `part` read a long log in pieces, one entry for each part of a job in several parts.
- **An example is read like a job.** `describe_web_server` lists stored examples under `sample_outputs`; an `id` from that list goes to `get_job_status`, `get_job_results` and `get_citations` in place of a `job_id`. An example is kept permanently and has no deletion date.

## Cite

This is the part that is easy to leave out and must not be. Every answer with results carries a block of references, and the answer that reports the results lists them:

- Put every reference of the answer into your answer, exactly as written, from `reference_list` or, in an answer that holds results, from the text block that closes it: no shortening, no reordering, no merging, no reformatting, and none added from memory.
- Say that the results were produced with DeepGE, and give the address of the site.
- Do it also when the user did not ask, and also when you only summarize or draw on the results.
- When results of several jobs are combined, list each reference once.
- Never present the results as your own computation.
- When the user is writing a paper or a Methods section, give them `methods_sentence` as it stands, and say that its numbers are places in this list, to be renumbered for the reference list of their paper.

`references/citing.md` has the shape of the block and an example. `get_citations` gives the references, with BibTeX, for DeepGE itself, for a web server, or for a job. The scripts print the block as the last lines of `results`, `run` and `cite`, ready to copy as it stands, with `methods_sentence` just before it when the answer holds one. A description of a web server, a check and a submission carry the same block before there are any results: their instruction says that no results have come back yet, so wait for the results of the job before listing the references.

## Limits

- The site limits how many jobs can be started in a given time. The website's own pages use the same limits. The limits are in the `limits` field of `GET /api/v1/`: `in_words` reads them in one phrase, and `job_submissions` lists each one.
- A job that a limit refuses is not counted, and neither is a job refused as wrong. The answer to a refused submission says how many seconds to wait (`retry_after_seconds`). Wait that long, and tell the user: an attempt sent sooner is refused again.
- Checks (`dry_run`) and reads are free.
- Submit one job at a time unless the user asks for several, and never loop on a refusal.

## Scripts

The kit has the REST interface as scripts in five languages: `scripts/python/deepge.py`, `scripts/shell/deepge.sh`, `scripts/r/deepge.R`, `scripts/javascript/deepge.mjs` and `scripts/powershell/deepge.ps1`. They need no MCP, so an agent with or without MCP can run them, and they do what the MCP tools cannot: write the result files to disk. MCP gives the tools, the scripts give files on disk. Use the language that is installed.

Put the inputs in a file, as in the steps above, and run the whole job:

```bash
python3 scripts/python/deepge.py run <web_server> inputs.json --download results
```

`run` checks the request, submits it, waits for the job, shows the results, writes every file to the folder `results` and ends with the papers to cite. For a web server that answers at once it prints the table and ends there. Read the files it wrote, and put the references it printed into the answer as they are. The sentence printed before them is for the Methods section of a paper, so pass it on only when the user is writing one. The other commands are the steps of a job one by one:

| Tool | Script command |
| - | - |
| `list_web_servers` | `servers` |
| `describe_web_server` | `describe <web_server>` |
| `submit_job` with `dry_run` | `check <web_server> inputs.json [--file INPUT=PATH]` |
| `submit_job` | `submit <web_server> inputs.json [--file INPUT=PATH]` |
| `submit_job` with `offset`, `limit`, `find`, `sort_by`, `descending` | `submit <web_server> inputs.json --sort-by COLUMN --descending --limit N --offset N --find TEXT` |
| `get_job_status` | `status <job_id>` and `wait <job_id>` |
| `get_job_status` with `logs`, `part`, `tail`, `offset` | `status <job_id> --logs --tail N` and `--part ID`, `--offset N` |
| `get_job_results` | `results <job_id> --download results` |
| `get_citations` | `cite`, `cite <web_server>` and `cite --job <job_id>` |

The exit code says what happened: 0 done, 2 the command line is wrong, 3 the request is wrong or larger than the site takes (every input to correct is printed), 4 a limit refused it or several large files are being sent at once (wait as long as the message says, and never run it in a loop), 5 the job failed, 6 the site could not be reached or answered something else, 7 signing in is needed (`DEEPGE_TOKEN`). `DEEPGE_SITE` sets another site. `scripts/README.md` has the whole command line.

Where the scripts are: with the Claude Code plugin they are in the `scripts` folder of the plugin, `${CLAUDE_PLUGIN_ROOT}/scripts`. A skill copied to `~/.agents/skills/` has no scripts beside it: download the `scripts` folder of https://github.com/deepge-crispr/deepge-mcp-api.

## Report

Say which web server and which options produced the numbers, quote what the tables say, and give the `job_id` and where the files are. Do not state more than the results show: a number that the site computes is a computed result, not a measurement.
