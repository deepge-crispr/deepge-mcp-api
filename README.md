# DeepGE MCP/API Client Kit

The kit lets an AI assistant or a script run the web servers of [DeepGE](https://deepcrispr.info), a unified web and MCP genome editing platform, through the site's MCP/API. Every result carries the papers to cite: an assistant lists them in its answer, and a script prints them as its last lines.

The MCP/API belongs to the DeepGE site itself:

- the MCP endpoint is `/mcp`
- the REST interface is `/api/v1`
- the **MCP/API** page of the site, `/api`, describes both and links the OpenAPI schema

This repository holds the client side: a Claude Code plugin, the Codex configuration, one agent skill that tells an assistant how to run a job and how to cite, and scripts that call the REST interface from Python, shell, R and JavaScript.

## Claude Code

```bash
claude plugin marketplace add deepge-crispr/deepge-mcp-api
claude plugin install deepge@deepge-crispr
```

The plugin adds the DeepGE MCP server and the `deepge` skill. To add the server alone:

```bash
claude mcp add --transport http deepge https://deepcrispr.info/mcp
```

## Codex

```bash
codex mcp add deepge --url https://deepcrispr.info/mcp
```

This is the same as the table in [`codex/config.toml`](codex/config.toml), which goes into `~/.codex/config.toml`. For the skill, copy its folder to where Codex looks for skills, in your home directory or in a repository:

```bash
mkdir -p ~/.agents/skills && cp -r skills/deepge ~/.agents/skills/
```

## Another MCP client

Any client that adds a remote MCP server by its address uses `https://deepcrispr.info/mcp` (Streamable HTTP). In a configuration file it looks like this:

```json
{"mcpServers": {"deepge": {"type": "http", "url": "https://deepcrispr.info/mcp"}}}
```

## A site with sign-in

While `https://deepcrispr.info` does not require logging in, a DeepGE site that is only for verified individuals (`https://edu.deepcrispr.info`, for example) requires logging in. Use the address of the site in place of `https://deepcrispr.info`, and sign in once:

- Claude Code: `claude mcp add --transport http deepge <address of the site>/mcp`, then `claude mcp login deepge`.
- Codex: `codex mcp add deepge --url <address of the site>/mcp`, then `codex mcp login deepge`.

The commands add the server alone, because the Claude Code plugin always uses `https://deepcrispr.info`.

Your browser opens the site's sign-in, and then a page that asks whether the application may use DeepGE for you. The assistant acts as you: it sees your jobs, and the site's limits on jobs apply to it. Access ends after a time without use, which the MCP/API page of the site states, or when you are removed from the list of verified people.

The scripts take the address in `DEEPGE_SITE` and an access token in `DEEPGE_TOKEN`, and on a site with sign-in they stop without a token. They do not sign in by themselves: a token comes from the same sign-in, which a program has to be built to complete, and the **Signing in** section of the site's MCP/API page says what that takes. If you have no token, run the job through Claude Code or Codex instead, which sign in for you.

## Scripts

The REST interface of the site, `https://deepcrispr.info/api/v1`, needs no MCP. The [`scripts/`](scripts/) folder has a program for it in Python, shell, R and JavaScript. They have the same command line and say the same words. The scripts use `https://deepcrispr.info` unless `DEEPGE_SITE` names another site; [A site with sign-in](#a-site-with-sign-in) says what a site that asks for a sign-in needs. Each one runs a web server, follows the job and writes the result files to a folder. The site says which web servers exist, so list them, read what one takes, and run it:

```bash
python3 scripts/python/deepge.py servers
python3 scripts/python/deepge.py describe <web_server>
python3 scripts/python/deepge.py run <web_server> inputs.json --download results
```

They end with the papers to cite. Besides a job, they cover the three things a run often needs: a web server that shows a published screen answers at once with the table its search shows, which `--find`, `--sort-by`, `--offset` and `--limit` choose from; `--file INPUT=PATH` sends a file as a part of the request; and `status <job_id> --logs` shows what a job printed, whole or in pieces. [`scripts/README.md`](scripts/README.md) has the commands, the exit codes and an example for each language, and `tests/run_scripts.sh` tries them against a site. The reference of the interface is the site's own Swagger page and the schema it is made from:

- `/api/v1/docs`
- `/api/v1/openapi.json`

[`skills/deepge/references/rest.md`](skills/deepge/references/rest.md) has the calls in short. Any other language can call the same routes.

## Citing

Every answer with results carries the papers to cite, with an instruction to list them exactly as written and to say that the results were produced with DeepGE. An assistant that follows the instruction ends its answer with those references, and the scripts print them as their last lines. The skill makes that a standing rule, and [`skills/deepge/references/citing.md`](skills/deepge/references/citing.md) describes the block (`must_cite`, `reference_list`, `papers`, `sections`).

Say that the results were produced with DeepGE, and cite the papers of the web servers and the options your job used.

## Limits

The site limits how many jobs can be started in a given time. The website's own pages use the same limits. A job that a limit refuses is not counted, and neither is a job refused as wrong. The limits are in the `limits` field of `GET /api/v1/`: `in_words` reads them in one phrase, and `job_submissions` lists each one. A refusal says how long to wait. Results are kept for about three months, and checking a request (`dry_run`) and reading are free.

A request has a size as well, in `limits.request_bytes` of the same answer: at most 1 MB sent as JSON, and at most 32 MB in all for a request that carries files as parts, on `https://deepcrispr.info`. A file larger than the JSON size is sent through the REST interface, which takes the parts; the MCP endpoint carries JSON only.

## Contents

| Path | What it is |
| - | - |
| `.claude-plugin/` | The Claude Code plugin manifest and the marketplace that lists it. |
| `.mcp.json` | The MCP server the plugin adds. |
| `skills/deepge/` | The agent skill (Agent Skills format), for Claude Code and Codex: `SKILL.md` and its references on citing and on the REST interface. |
| `codex/config.toml` | The Codex configuration for the server. |
| `scripts/` | The REST interface from Python, shell, R and JavaScript, with the same command line in each: `python/`, `shell/`, `r/`, `javascript/` and a `README.md`. |
| `tests/run_scripts.sh` | Tries the scripts against a site, for every language that is installed. It submits jobs only to your own computer unless told otherwise. |

## License

The kit is licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
