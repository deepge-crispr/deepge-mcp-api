# DeepGE MCP/API Client Kit

[DeepGE](https://deepcrispr.info) is a unified web and MCP genome editing platform. With this kit an AI agent runs its web servers for you when you ask in ordinary words, and a script runs them from a command line. Every result carries the papers to cite: an agent lists them in its answer, and a script prints them as its last lines.

The MCP/API belongs to the DeepGE site itself:

- the MCP endpoint is `/mcp`
- the REST interface is `/api/v1`
- the **MCP/API** page of the site, `/api`, describes both and links the OpenAPI schema

**MCP** (the Model Context Protocol) is how an agent learns what a service can do. You add one address, and the agent knows how to use DeepGE. The **API** is for scripts and programs that call the service directly. Both run the same web servers as the site, with the same inputs, and give the same results.

If you use an agent app, start with [An agent app](#an-agent-app) and add DeepGE there. If you work in a terminal, [Claude Code](#claude-code), [Codex](#codex) and [Antigravity](#antigravity) need one or two commands, and [Scripts](#scripts) runs a job without an agent. [Contents](#contents) lists what the repository holds.

`https://deepcrispr.info` needs no registration and no logging in. Some DeepGE sites are only for verified individuals, `https://edu.deepcrispr.info` for example, and [A site with sign-in](#a-site-with-sign-in) says what they need.

## An agent app

You may add this site in the agent app's own settings. Where an app has a marketplace, it also brings the skill that tells the agent how to run a job. In an organization an administrator may have to allow adding the capability first.

When the steps for your app are done, ask the agent to use the DeepGE genome editing tool you added.

### Claude

Start with the marketplace:

1. Open **Plugins** in the sidebar, or **Customize**, then **Plugins**.
2. Choose **Add**, then **Add marketplace**.
3. Enter `deepge-crispr/deepge-mcp-api`.
4. Open the plugin `DeepGE`, then choose **Add**.

The plugin works best in the **Code** tab compared to the **Chat** tab. You may need to add `deepcrispr.info` to the allowed network domains.

Or add a custom connector:

1. Open **Customize**, then **Connectors**.
2. Choose **Add**, then **Add custom connector**.
3. Enter `https://deepcrispr.info/mcp`, then choose **Continue**.
4. Choose **No sign-in**.
5. Choose **Add**, then **Connect** if shown.

### ChatGPT

ChatGPT needs both parts below, in this order.

First, add the custom MCP server:

1. In ChatGPT, open **Plugins**.
2. Choose **Add**, then **Add custom MCP server**.
3. Enter `DeepGE` as the **Name**, and leave **Description** empty.
4. Enter `https://deepcrispr.info/mcp` under **Connection**.
5. For **Authentication**, keep **No authentication**.
6. Choose **I understand and want to continue**.
7. Choose **Create as a plugin**, then install the plugin.
8. In a new chat, type `@` and choose `DeepGE`.

Second, add the kit from the ZIP file:

1. Download [the kit as a ZIP file](https://github.com/deepge-crispr/deepge-mcp-api/archive/main.zip).
2. In ChatGPT, open **Plugins**.
3. Choose **Add**, then **Upload plugin**.
4. Choose the file you downloaded, then install the plugin.

The **Upload plugin** option is shown only to a workspace owner or administrator, or to an account allowed to upload a plugin.

In the ChatGPT desktop app, DeepGE works best in **Codex** compared to the chat.

### Gemini

In the Gemini web app:

1. Open **Settings** at the bottom, then **Personal Intelligence**, then **Connected Apps**.
2. Under **Custom apps**, use the field **Add a custom app link to get started**, or choose **Add a custom app** if one is already there.
3. In the **Connect to an MCP server** window, enter `https://deepcrispr.info/mcp` under **MCP Server URL**.
4. Choose **Next**.
5. Choose **I understand and accept the security and privacy risks of connecting this custom app.**
6. Choose **Connect**.
7. In a chat, type `@` and choose the app you added.

### Cherry Studio

In the Cherry Studio desktop app:

1. Choose the gear at the bottom left, then **MCP** under **Extensions**.
2. Choose **Add** at the top right, then **Quick Create**.
3. Enter `DeepGE` as the **Name**, and leave **Description** empty.
4. For **Type**, choose **Streamable HTTP (streamableHttp)**.
5. Enter `https://deepcrispr.info/mcp` as the **URL**, and leave **Advanced** closed.
6. Choose **Add**.
7. On the page that opens, turn on the switch at the top right. The badge turns from **Disabled** to **Connected**.
8. In a chat, choose **+** in the message box, then **MCP**, then **DeepGE**, which is then marked **Selected**.

For an agent, open the **Work** view, right-click the agent and choose **Edit Agent**, then open **MCP servers** and turn on the switch beside **DeepGE**.

A chat or an agent needs a model that the app can use with tools, and the app asks for one when it first starts. The app works with models from DeepSeek, Qwen, Doubao, Kimi and others, each with your own key, or with a local model through Ollama.

## Claude Code

Claude Code runs in the **Code** tab of the Claude desktop app and in a terminal. Type these in Claude Code's message box:

```text
/plugin marketplace add deepge-crispr/deepge-mcp-api
/plugin install deepge@deepge-crispr
```

Or in a terminal:

```bash
claude plugin marketplace add deepge-crispr/deepge-mcp-api
claude plugin install deepge@deepge-crispr
```

The plugin adds the connection to `https://deepcrispr.info/mcp` and the `deepge` skill.

The connection alone:

```bash
claude mcp add --transport http DeepGE https://deepcrispr.info/mcp
```

## Codex

Codex runs in the ChatGPT desktop app and in a terminal. In the app, choose **Codex** in the menu at the top, which lists **Work** and **Codex**.

In Codex's message box:

1. Type `/plugins`.
2. Press the right arrow to the **Add Marketplace** tab, then Enter.
3. Type `deepge-crispr/deepge-mcp-api` and press Enter.
4. Press Enter on `DeepGE`.

In a terminal:

```bash
codex plugin marketplace add deepge-crispr/deepge-mcp-api
codex plugin add deepge@deepge-crispr
```

The connection alone:

```bash
codex mcp add DeepGE --url https://deepcrispr.info/mcp
```

This is the same as the table in [`codex/config.toml`](codex/config.toml), which goes into `~/.codex/config.toml`. With the connection alone, copy the skill to where Codex looks for skills:

```bash
mkdir -p ~/.agents/skills && cp -r skills/deepge ~/.agents/skills/
```

## Antigravity

**Antigravity App**

1. On the **Customizations** page, choose **Copy Config File Path** in the **MCP Servers** header.
2. Open that file in a text editor.
3. If the file is empty, or lists no server at all (whatever the spacing, it holds nothing but `{}` or `{"mcpServers": {}}`), select everything in it and replace it with this line. Copy the line, do not type it out:

```json
{"mcpServers": {"DeepGE": {"serverUrl": "https://deepcrispr.info/mcp"}}}
```

4. If the file already lists servers, click directly after `"mcpServers": {`, start a new line, and paste this line there. Copy it with the comma at the end, and change nothing else in the file:

```text
  "DeepGE": {"serverUrl": "https://deepcrispr.info/mcp"},
```

5. Save the file, then open the **Customizations** page again.

**Antigravity CLI**

In a terminal:

```bash
agy plugin install https://github.com/deepge-crispr/deepge-mcp-api
```

The connection alone:

```bash
agy mcp add DeepGE https://deepcrispr.info/mcp
```

## Another MCP client

Any client that adds a remote MCP server by its address uses `https://deepcrispr.info/mcp` (Streamable HTTP). In a configuration file it looks like this:

```json
{"mcpServers": {"DeepGE": {"type": "http", "url": "https://deepcrispr.info/mcp"}}}
```

The same line without the `type` field is what TRAE takes when a server is added by hand in its MCP settings, and what Kimi Code takes in `~/.kimi-code/mcp.json`.

Qwen Code (`qwen`), CodeBuddy Code (`codebuddy`) and Qoder CLI (`qodercli`) take the same-shaped command as Claude Code above, with the program's own name in front. Each writes its own kind of configuration file, so give the command instead:

```bash
qwen mcp add --scope user --transport http DeepGE https://deepcrispr.info/mcp
```

`--scope user` adds the server for every folder, not only the one you are in.

## A site with sign-in

`https://deepcrispr.info` does not ask you to log in. A DeepGE site that is only for verified individuals, `https://edu.deepcrispr.info` for example, asks you to log in. Use the address of that site in place of `https://deepcrispr.info`, and sign in once:

- An agent app: add a custom connector with `<address of the site>/mcp`, choose to sign in, and choose automatic registration if the app asks how it identifies itself.
- Claude Code: `claude mcp add --transport http DeepGE <address of the site>/mcp`, then `claude mcp login DeepGE`.
- Codex: `codex mcp add DeepGE --url <address of the site>/mcp`, then `codex mcp login DeepGE`.

The commands add the server alone, because the plugins of Claude Code, Codex and Antigravity always use `https://deepcrispr.info`.

Your browser opens the site's sign-in, and then a page that asks whether the application may use DeepGE for you. The agent acts as you: it sees your jobs, and the site's limits on jobs apply to it. Access ends after a time without use, or when you are removed from the list of verified people. The MCP/API page of the site says how long that time is.

The scripts take the address in `DEEPGE_SITE` and an access token in `DEEPGE_TOKEN`. On a site with sign-in they stop without a token. They do not sign in by themselves: the token comes from the same sign-in, and a program has to be built to complete it. The **Signing in** section of the site's MCP/API page says what that takes. If you have no token, run the job through Claude Code or Codex instead, which sign in for you.

## Tools

The MCP endpoint offers six tools. `list_web_servers` is where to start, and the id it gives names the web server in every other call.

| Tool | What it does |
| - | - |
| `list_web_servers()` | The web servers of DeepGE with their ids, what each is for and whether it can be run. |
| `describe_web_server(web_server)` | Everything needed to run one web server: its inputs (options, ranges, the choices each depends on), presets, ready-made example requests, the limits, the papers to cite, and the text the website shows a visitor about it. |
| `submit_job(web_server, inputs, preset?, dry_run?, offset?, limit?, find?, sort_by?, descending?)` | Submit a job, or check a request without submitting it (`dry_run` true, free, optional): a request that cannot be taken is refused with every input to correct, each with a `hint` where the input shows only for certain choices. The answer of a check says that nothing was started or counted. |
| `get_job_status(job_id, wait?, logs?, part?, tail?, offset?)` | Where a job stands. With `wait` (seconds, at most 25) the answer is held until the job is done or the time is up; with `logs` it also carries what the job printed. |
| `get_job_results(job_id, preview_lines?, preview_chars?)` | The files a job produced with download links, the first lines of each table, and the papers to cite. |
| `get_citations(web_server?, job_id?)` | The references to cite, as a list to copy and as BibTeX: for DeepGE itself with no argument, for a web server, or for a job, which adds the papers of the options it used. |

An input written with `?` is optional. `submit_job` is the only tool that starts anything: the other five read, and so does `submit_job` with `dry_run` true. An agent may show the tools with a prefix, such as `mcp__DeepGE__`.

`offset`, `limit`, `find`, `sort_by` and `descending` belong to a web server that shows published data (`describe_web_server` says `answers_at_once`): it runs no job, and the answer holds the table its search shows. `limit` gives 100 rows unless asked, at most 10000.

A job goes in five steps:

1. `list_web_servers`, then `describe_web_server` for the one that fits.
2. `submit_job` with `dry_run` true checks the request and starts nothing. The check is optional. A complete request can go straight to the next step, which refuses a request it cannot run in the same way, and nothing is submitted and nothing counted.
3. `submit_job`, which gives the `job_id`.
4. `get_job_status` with `wait`, repeated while `done` is false.
5. `get_job_results`.

A `job_id` may also be the id of a stored example, which `describe_web_server` lists under `sample_outputs`. `get_job_status`, `get_job_results` and `get_citations` read an example as they read a job, and an example is kept permanently.

When a client connects, the server sends its own instructions: the rule on citing, how to run a web server, and the limits. The skill of the kit tells the agent to follow them.

The endpoint is Streamable HTTP: one JSON-RPC message in each POST, one JSON answer. There is no session and no stream, so `GET` and `DELETE` on the endpoint answer 405. The server offers tools and nothing else: a client finds no resources and no prompts. A tool answers in a text block with the JSON of the answer. When there are papers to cite, a last block carries them with the instruction. A request that is wrong for a tool comes back as a result with `isError: true` that says what to correct. `tools/list` gives the tools with their input schemas.

## Scripts

The REST interface of the site, `https://deepcrispr.info/api/v1`, needs no MCP. The [`scripts/`](scripts/) folder has a program for it in Python, Shell, R, JavaScript and PowerShell. They have the same command line and say the same words. The PowerShell one runs on Windows with nothing to install. Each one runs a web server, follows the job and writes the result files to a folder. The scripts use `https://deepcrispr.info` unless `DEEPGE_SITE` names another site, and [A site with sign-in](#a-site-with-sign-in) says what a site that asks for a sign-in needs. The site says which web servers exist, so list them, read what one takes, and run it:

```bash
python3 scripts/python/deepge.py servers
python3 scripts/python/deepge.py describe <web_server>
python3 scripts/python/deepge.py run <web_server> inputs.json --download results
```

They end with the papers to cite. Besides a job, they cover three things a run often needs. A web server that shows a published screen answers at once with the table its search shows, and `--find`, `--sort-by`, `--offset` and `--limit` choose from it. `--file INPUT=PATH` sends a file as a part of the request. `status <job_id> --logs` shows what a job printed, whole or in pieces. [`scripts/README.md`](scripts/README.md) has the commands, the exit codes and an example for each language, and `tests/run_scripts.sh` tries them against a site. The reference of the interface is the site's own Swagger page and the schema it is made from:

- `/api/v1/docs`
- `/api/v1/openapi.json`

[`skills/deepge/references/rest.md`](skills/deepge/references/rest.md) has the calls in short. Any other language can call the same routes.

## The REST routes

The routes are under `https://deepcrispr.info/api/v1`, and requests and answers are JSON. Each route does what one tool does, and the scripts have a command for it. `workflow_id` in a route is the id of a web server: the routes call a web server a workflow.

| Route | Tool | Script command |
| - | - | - |
| `GET /` | `get_citations` with no argument, and the steps, the limits, the links and the papers of the site | `cite` |
| `GET /workflows` | `list_web_servers` | `servers` |
| `GET /workflows/{workflow_id}` | `describe_web_server` | `describe <web_server>` |
| `POST /workflows/{workflow_id}/jobs` | `submit_job`, and a file as a part of the request | `check`, `submit` and `run` |
| `GET /jobs/{job_id}` | `get_job_status` | `status` and `wait` |
| `GET /jobs/{job_id}/results` | `get_job_results` | `results` |
| `GET /workflows/{workflow_id}/citations` | `get_citations` with a web server | `cite <web_server>` |
| `GET /jobs/{job_id}/citations` | `get_citations` with a job | `cite --job <job_id>` |

A file is given as the text it holds, inside `inputs`, or as a part of a `multipart/form-data` request named as the input that takes it. In such a request the part `request` holds the JSON. A refused request answers `{"error": {"code": ..., "message": ...}}`. A request that cannot be taken answers 422 with every input to correct, a submission that a limit refuses answers 429 with `Retry-After`, and a request larger than the site takes answers 413. [`skills/deepge/references/rest.md`](skills/deepge/references/rest.md) has each answer with its error code.

## Citing

Every answer with results carries the papers to cite. The instruction with them says to list them exactly as written and to say that the results were produced with DeepGE. An agent that follows the instruction ends its answer with those references, and the scripts print them as their last lines. The skill makes that a standing rule, and [`skills/deepge/references/citing.md`](skills/deepge/references/citing.md) describes the block (`must_cite`, `reference_list`, `papers`, `sections`, `methods_sentence`). `methods_sentence` is one sentence for the Methods section of a paper, in which each number in brackets is a paper's place in the list. The description of a web server, a check and a submission carry the same papers in `citations` with `reference_list`. Their instruction says that no results have come back yet: list the references when you report results, not before.

Say that the results were produced with DeepGE, and cite the papers of the web servers and the options your job used.

When you publish a result of DeepGE, cite these papers as for the website (see [Support](https://deepcrispr.info/support)); the agent is asked to list them in every answer.

The same papers are files to download. `https://deepcrispr.info/api/citations` is the index. `/api/citations/<name>.bib`, `.ris` or `.txt` gives one name at a time, as BibTeX, RIS or text for a reference list, and the address without an extension gives that text. A name is a web server or one paper: `<name>-extra` gives every paper that the options of that web server can pull in, and `<name>-all` gives both.

## Limits and data

The site limits how many jobs can be started in a given time, and the website's own pages use the same limits. A job that a limit refuses is not counted, and neither is a job refused as wrong. A refusal says how long to wait, and the agent waits that long before it asks again. The limits are in the `limits` field of `GET /api/v1/`: `in_words` reads them in one phrase, and `job_submissions` lists each one. Checking a request (`dry_run`) and reading are free. A status request is answered within 25 seconds, job done or not. Results are kept for 93 days after the job was submitted. The answer of `GET /api/v1/` gives the number of days as `results_kept_days`.

On `https://deepcrispr.info` a request sent as JSON is at most 1 MB, and a request that carries files as parts is at most 32 MB in all. `GET /api/v1/` gives both sizes in `limits.request_bytes`. A file larger than the JSON size is sent through the REST interface, which takes the parts, and the MCP endpoint carries JSON only.

The inputs of a job go to the DeepGE service, and on a site without sign-in anyone who has a job's id can read its results. The skill asks an agent to check with you before it sends inputs that are not published.

## Contents

| Path | What it is |
| - | - |
| `.claude-plugin/` | The plugin manifest that Claude Code reads, and the marketplace file that lists the plugin for Claude Code and Codex alike. |
| `.codex-plugin/` | `plugin.json`, the manifest that Codex reads, and that ChatGPT reads when a person uploads the kit's ZIP file as a plugin. It gives the name, the descriptions and the icon that those two show. |
| `.mcp.json` | The MCP server the plugin of Claude Code and Codex adds. |
| `.gitattributes` | Keeps `.mcp.json`, and itself, out of the ZIP file that GitHub makes of the kit. ChatGPT refuses an uploaded plugin that holds `.mcp.json`. The repository keeps `.mcp.json`, which Claude Code and Codex read when they add the plugin from GitHub. |
| `skills/deepge/` | The agent skill (Agent Skills format), for Claude Code, Codex and Antigravity: `SKILL.md` and its references on citing and on the REST interface. `agents/openai.yaml` gives ChatGPT the skill's display name and its one-line description. |
| `codex/config.toml` | The Codex configuration for the server. |
| `gemini-extension.json` | The Gemini CLI extension manifest: the server and the skill that `gemini extensions install` adds. |
| `.antigravity-plugin/` | The Antigravity plugin manifest. |
| `mcp_config.json` | The MCP server that the Antigravity plugin adds. |
| `assets/` | `icon.png`, the plugin's icon, and `NOTICE.txt`, the licence notice of the icon's artwork. |
| `scripts/` | The REST interface from Python, Shell, R, JavaScript and PowerShell, with the same command line in each: `python/`, `shell/`, `r/`, `javascript/`, `powershell/` and a `README.md`. |
| `server/` | The code of the MCP server, which is part of the DeepGE web application and does not run on its own. |
| `tests/run_scripts.sh` | Tries the scripts against a site, for every language that is installed. It submits jobs only to your own computer unless told otherwise. |
| `tests/check_archive.py` | Checks the ZIP file that GitHub makes of the kit: that it holds no `.mcp.json`, that the Codex manifest meets the checks a ChatGPT upload makes, and that the plugin has one name in every manifest. Run it in the kit's folder after a commit. It needs only Python. |

## License

The kit and the server code are licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
