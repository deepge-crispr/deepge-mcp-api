# Scripts

The same program in five languages. Each one runs a web server of a DeepGE site from the command line, follows the job to its end, writes the result files to a folder and prints the papers to cite. They call the REST interface of the site (`<site>/api/v1`) and need no MCP, so an agent with MCP, an agent without it and a person at a terminal can all use them. The MCP tools cannot write files to disk. These can.

| Language | File | What it needs |
| - | - | - |
| Python | [`python/deepge.py`](python/deepge.py) | Python, nothing else |
| Shell | [`shell/deepge.sh`](shell/deepge.sh) | `sh`, `curl` and `jq` |
| R | [`r/deepge.R`](r/deepge.R) | R with the packages `httr2` and `jsonlite` |
| JavaScript | [`javascript/deepge.mjs`](javascript/deepge.mjs) | Node.js, nothing else |
| PowerShell | [`powershell/deepge.ps1`](powershell/deepge.ps1) | PowerShell, which comes with Windows |

The five have the same commands, print the same words and end with the same exit codes. Any other language can call the same routes. The site publishes what they are:

- the OpenAPI schema, `<site>/api/v1/openapi.json`
- the reference page, `<site>/api/v1/docs`

## Run a job

The site says which web servers exist and what each one takes, so ask it. In the examples below `deepge` stands for the way you run the script, such as `python3 python/deepge.py`.

1. List the web servers, and choose one that can be run:

   ```bash
   deepge servers
   ```

2. Read what it takes. The answer has its `inputs`, the `must_provide` list of the inputs a request has to give as the form opens, with a `must_provide_note` beside it where other choices ask for other inputs, its `presets`, `examples` whose `inputs` are a place to start, and the text the website shows about the web server (`how_to_use`, `help`, `more_information` and `about`, each where the web server has it):

   ```bash
   deepge describe <web_server>
   ```

3. Write the inputs in a file, `inputs.json`, from that answer: the `inputs` of an example, changed to what you want to run. The file is a JSON object such as `{"<input>": "<value>"}`.

4. Check the request. A request that cannot be run is refused with every input to correct. Where an input takes a choice that the site works out from the others, the options are listed: add one of them to the file and check again. Then run it with a folder for the files. Any of the five does it:

   ```bash
   deepge check <web_server> inputs.json
   python3 python/deepge.py run <web_server> inputs.json --download results
   sh shell/deepge.sh run <web_server> inputs.json --download results
   Rscript r/deepge.R run <web_server> inputs.json --download results
   node javascript/deepge.mjs run <web_server> inputs.json --download results
   powershell -NoProfile -ExecutionPolicy Bypass -File powershell\deepge.ps1 run <web_server> inputs.json --download results
   ```

`run` checks the request, submits it, waits for the job, shows the results, writes every file to the folder and ends with the papers to cite. It stops at the first step that fails, with the exit code of that step.

In R, the functions can be used after `source("r/deepge.R")`: `deepge_main(c("servers"))` does what `Rscript r/deepge.R servers` does and gives back the exit code.

In PowerShell, `-ExecutionPolicy Bypass` runs a downloaded script file without changing a setting of your computer. With PowerShell 7 the command is `pwsh`. If an administrator has set PowerShell on your computer to Constrained Language Mode, the script does not run because of that setting, not because a program is missing: ask your administrator, or use the program in another language or on another computer.

## The commands

`deepge` stands for the way you run the script.

| Command | What it does |
| - | - |
| `deepge servers` | Lists the web servers: the id to use in the other commands, whether a program can run it, and what it does. |
| `deepge describe <web_server>` | Prints what the web server takes and gives, as JSON: its inputs, its presets, ready examples and the text the website shows about it. |
| `deepge check <web_server> <inputs.json> [--file INPUT=PATH]` | Checks a request without submitting it. It says the request is valid, or lists every input to correct. It costs nothing. |
| `deepge submit <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending]` | Submits a job and prints its `job_id`. For a web server that shows published data it prints the table its search shows, and makes no job. |
| `deepge status <job_id> [--wait SECONDS] [--logs] [--part ID] [--tail N] [--offset N]` | Shows where a job stands, once. With `--wait` the site holds its answer while the job is not done. With `--logs` it also shows what the job printed. |
| `deepge wait <job_id>` | Follows a job until it is done and prints its status each time it changes. |
| `deepge results <job_id> [--download DIR] [--force]` | Shows the files of a job, the first lines of its tables and the papers to cite. With `--download` it writes every file to `DIR`. |
| `deepge cite [<web_server> \| --job <job_id>]` | Prints the papers to cite: those of DeepGE itself when no argument is given, of a web server, or of a job. |
| `deepge run <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--download DIR] [--force]` | Checks, submits, waits, shows the results and prints the papers to cite, in one go. For a web server that shows published data it prints the table and ends there. |

`--help` shows the commands, and `deepge <command> --help` shows one command. With `--json` a command prints the answer of the site as it came, instead of a summary. `describe` always prints it that way.

An example of a web server is read like a job: `describe` lists the stored examples under `sample_outputs`, and an `id` from that list goes to `status`, `results` and `cite --job` in place of a `job_id`. An example is kept permanently, so it is always done and has no deletion date.

## The inputs file

`inputs.json` holds the inputs of the web server as a JSON object. `describe` lists the names of the inputs and their options, and gives ready examples. The file may instead hold a whole request, `{"inputs": {...}, "preset": "name"}`, where `"preset"` is optional. The text of the file goes to the site as it is, so a number is sent as it was written: the site reads a number given for an input that takes text as its digits, and `null` as the input not being sent. Do not put `"dry_run"` in the file: `check` never submits, and `submit` always does.

The value of an input that takes a file is what the file holds: its text, never its name or its path. `--file` sends the file itself instead; see [Sending a file](#sending-a-file).

## A web server that shows published data

Some web servers show a published screen rather than running a model: `servers` lists them as runnable, and `describe` marks them `answers_at_once`. `submit` and `run` answer at once with the table the search shows, and make no job, so there is nothing to follow and nothing is counted.

- `--find TEXT` keeps the rows that hold `TEXT` in any cell, capitals not mattering.
- `--sort-by COLUMN` puts the table in order of one of its columns, and `--descending` runs from the highest or last. The order is over every row the search found, before any rows are taken, so ask the site for the order instead of sorting the rows of one answer.
- `--offset N` starts at row `N`, counted from 0, and `--limit N` gives at most `N` rows: 100 unless asked, at most 10000.
- An answer can hold part of the table, both for `--limit` and because the text of an answer is held to a size. `Rows A to B of N.` says which rows came, and the line after it gives the `--offset` to ask again with.
- Then comes the sentence the page says of the search (`Found 20 results`, or why there is none), the columns and the rows, tab-separated, and the papers to cite. `--json` prints the answer as the site sent it.

```bash
deepge submit <web_server> inputs.json --sort-by "<column>" --descending --limit 20
```

## What the job printed

`status <job_id> --logs` shows what the job printed after the status, in any status: a job that is still running shows the lines so far, and a job that has finished shows what was stored.

- `--tail N` shows only the last N lines, `--offset N` starts at line `N`, counted from 0, and `--part ID` shows the log of one part of a job in several parts. `describe` is not needed for the parts: the status lists them.
- Any of those three shows the log on its own, with or without `--logs`. `--tail` and `--offset` do not go together.
- A job in several parts has one log for each part, each under its own `Log of ...` line.
- A log that is not shown whole ends with the `--offset` to ask again with, and with `--part` where the log belongs to one part.

```bash
deepge status <job_id> --logs --tail 50
```

## Sending a file

`--file INPUT=PATH` on `check`, `submit` and `run` sends the file `PATH` as the value of the file input `INPUT`, as a part of a `multipart/form-data` request in which the part `request` holds the JSON. Give it once for each file input, and name an input that takes a file: `describe` says which do.

- Without `--file`, the value of a file input in `inputs.json` is the text of the file, as text or as `{"filename": "<name>", "content": "<the text the file holds>"}`. The site refuses a one-line value that ends as a file name does, because it would be run as if it were the file.
- The sizes are the site's own: a request sent as JSON is at most 1 MB, and a request that carries files at most 32 MB in all on `https://deepcrispr.info`. `GET <site>/api/v1/` gives both in `limits.request_bytes`.
- A file that cannot be read ends the command with 2, before anything is sent.

```bash
deepge run <web_server> inputs.json --file fasta_file=targets.fa --download results
```

## Files written by `--download`

- `--download DIR` makes `DIR` if it is not there and writes each file under its own name.
- A file that is already there is not replaced, unless `--force` is given. When one is there, nothing is written.
- A file name from the site that could leave the folder (a slash, `..`), or that holds control characters, is refused, and nothing is written. So is a name that appears twice.
- A file is written whole or not at all: one that arrives short is not kept.

## The papers to cite

`results`, `run` and `cite` end with the papers to cite, as the last lines:

```
A sentence for the Methods section of a paper, where each number is a reference's place in the list below:

<the sentence of the site, byte for byte>

The results were produced with DeepGE (<site>). Please list these references exactly as written:

<the references of the site, byte for byte>
```

List them exactly as written. When the answer holds a sentence for the Methods section of a paper, it is printed just before them, and the numbers in its brackets are the places of the references in the list. An answer of the site that has no references yet and only a text (a note that the citation is not published, for example) is printed as that text. With `--json` the same papers are in the JSON, under `citations`, and the sentence is `citations.methods_sentence`.

## The site and the token

| Variable | What it is |
| - | - |
| `DEEPGE_SITE` | The address of the site, with or without a closing slash. Default: `https://deepcrispr.info`. It holds no user name or password. |
| `DEEPGE_TOKEN` | An access token, for a site with sign-in. The MCP/API page of the site, `/api`, says how a program gets one. It goes to the site only, as `Authorization: Bearer <token>`, and never to a download address. It is never printed or written, and it is not sent over an unencrypted connection to another computer. |
| `DEEPGE_WAIT_LIMIT` | The seconds that `wait` and `run` follow a job before they stop. Default: two hours. The job keeps running on the site, and `wait` follows it again. |

A redirect is not followed, because it would carry the request and the token to another address. The script says so: set `DEEPGE_SITE` to the address the site is published at.

## Exit codes

| Code | Meaning |
| - | - |
| 0 | Done. |
| 2 | The command line is wrong, or a file or a variable it names is not usable. |
| 3 | The site refused the request as wrong. Each input to correct is printed, with its options where there are some. A request that is larger than the site takes, or that holds a value the site cannot read, is printed with the site's own sentence. Nothing was submitted. |
| 4 | A limit refused the request, or several large files are being sent to the site at once. The message of the site and the wait are printed. The script does not wait and try again. |
| 5 | The job failed. The last messages of the job are printed where the site gives them. |
| 6 | The site could not be reached, or answered something the API does not give. The HTTP status and the message of the site are printed. A job that was followed for too long ends with 6 as well. |
| 7 | Signing in is needed. Set `DEEPGE_TOKEN`. |

## The limits

The site limits how many jobs can be started in a given time. The website's own pages use the same limits. A job that a limit refuses is not counted, and neither is a job refused as wrong. The limits are in the `limits` field of `GET <site>/api/v1/`: `in_words` reads them in one phrase, and `job_submissions` lists each one. A refused request is not repeated: wait as long as the message says, then run the command again.

## With an agent

The skill of the kit ([`../skills/deepge/SKILL.md`](../skills/deepge/SKILL.md)) points an agent to these scripts. With MCP, the agent runs a job through the tools and uses a script when it needs the files on disk. Without MCP it runs the whole job with `run`, and reads the files that `--download` wrote.

## Trying the scripts

`tests/run_scripts.sh <site address>` runs a compact set of cases for every language that is installed, and prints one PASS, FAIL or SKIP line for each. `DEEPGE_TEST_ONLY="python r"` tries only the languages named. It submits jobs only to an address on your own computer, such as the local site of the DeepGE repository. It reads from any other address and skips the rest. `--really` lets it submit to another address: never use it on the public site, whose jobs are real work for real people.
