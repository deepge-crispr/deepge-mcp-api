# The REST interface

A script, or an agent without MCP, can run DeepGE through the REST interface. It runs the same web servers under the same limits and gives the same answers as the MCP tools, with the papers to cite in each one.

The kit has scripts that make these calls for you, in Python, Shell, R, JavaScript and PowerShell (`scripts/`, with its own `README.md`): `run` checks a request, submits it, waits for the job, writes the result files to a folder and prints the papers to cite. Use the calls below from another language, or to see what the scripts do.

The base address is the site's, followed by `/api/v1`, for example `https://deepcrispr.info/api/v1`. The site describes the interface in three places:

- `/api/v1/docs` is the reference, as Swagger UI: every route, its parameters, its answers and its errors
- `/api/v1/openapi.json` is the OpenAPI schema it is made from
- `/api` is the MCP/API page of the site, which describes the whole of the interface

## A job

```bash
SITE=https://deepcrispr.info/api/v1

curl -s $SITE/workflows                         # the web servers
curl -s $SITE/workflows/<web_server>            # what it takes, and the text the website shows about it

curl -s -X POST $SITE/workflows/<web_server>/jobs \
  -H 'Content-Type: application/json' \
  -d '{"inputs": {"<input>": "<value>"}, "dry_run": true}'
# the same request without "dry_run" submits the job and answers 202 with a job_id

curl -s "$SITE/jobs/<job_id>?wait=25"           # holds the answer until the job is done or 25 seconds are up
curl -s "$SITE/jobs/<job_id>?logs=true&tail=50" # the status and what the job printed
curl -s $SITE/jobs/<job_id>/results             # the files, the first lines of the tables and the papers to cite
curl -s $SITE/jobs/<job_id>/citations           # the papers to cite
```

The `id` of a stored example, which the description of a web server lists under `sample_outputs`, goes to the three job routes in place of a `job_id`: the answers say `example: true`, and an example is kept permanently, so it is always done and has no deletion date.

Use the inputs that the description of the web server lists, and the `examples` it gives as a starting point. The site says which web servers exist, so read the list and choose an `id` from it. The same answer carries the text the website shows about the web server, each where the web server has it: `how_to_use` (the Overview panel of its page), `help` (the page "How to run this web server"), `more_information` (the notes under More information) and `about` (the page "About this web server").

## A table at once

A web server whose description says `answers_at_once` shows published data: the submit route runs no job and answers 200 with the table its search shows.

```bash
curl -s -X POST $SITE/workflows/<web_server>/jobs \
  -H 'Content-Type: application/json' \
  -d '{"inputs": {"<input>": "<value>"}, "find": "<text>", "sort_by": "<column>", "descending": true, "offset": 0, "limit": 20}'
```

- `find` keeps the rows that hold the text in any cell, capitals not mattering. `sort_by` names one of `table.columns` and puts every row the search found in order before `offset` and `limit` take any, so ask for the order rather than sorting the rows of one answer. `descending` runs from the highest or last. `offset` counts from 0, and `limit` is 100 unless asked, at most 10000.
- The answer holds `table` with `columns`, `rows`, `total_rows`, `matching_rows` (with `find`), `sorted_by` and `descending` (with `sort_by`), `offset`, `rows_shown`, `next_offset` and `more`, the sentence the page says of the search in `note`, and the papers to cite.
- An answer can hold fewer rows than asked, because its text is held to a size as well: `message` says which rows came and `next_offset` where the rest starts. The same fields given to a web server that runs jobs are refused with 400.

## What the job printed

`GET /jobs/<job_id>?logs=true` adds `logs` to the status, in any status: a job that is still running gives the lines so far.

- One entry for a job, one for each part of a job in several parts, each with `part`, `title`, `status`, `text`, `lines_shown`, `total_lines`, `offset`, `next_offset` and `more`.
- `tail=N` gives only the last N lines, at most 2000, and does not go with `offset`. `offset` is the line to start from, counted from 0: the `next_offset` of the call before. `part=<id>` gives the log of one part alone.
- A long log is cut where a line ends and `more` says so. A request that names `part`, `tail` or `offset` gets the log without `logs`.

## A file as a part

An input that takes a file takes what the file holds: its text inside `inputs` (as text, or as `{"filename": ..., "content": ...}`), within the size of a request sent as JSON. The submit route also takes `multipart/form-data`, where the part `request` holds the JSON and each file is a part named as the input that takes it:

```bash
curl -s -X POST $SITE/workflows/<web_server>/jobs \
  -F 'request={"inputs": {"<input>": "<value>"}, "dry_run": true};type=application/json' \
  -F 'fasta_file=@targets.fa'
```

The sizes are in `limits.request_bytes` of `GET /api/v1/`: at most 1 MB sent as JSON and at most 32 MB in all for a request that carries files, on `https://deepcrispr.info`. The MCP endpoint carries JSON only, so a larger file goes through this interface. The site refuses a one-line value that ends as a file name does, because it would be run as if it were the file.

## Answers

- A request that is wrong is a 422 with `error.code` `invalid_inputs` and, for each input to correct, `problems[].message` and, where the input takes a choice, `problems[].options`. Nothing was submitted and nothing was counted.
- A request larger than the size above is a 413 `request_too_large`, answered before the body is read when the request declares its size. A body that stops coming, or that is not whole in the time there is, is a 408 `request_timeout`: send it again. Several large files arriving at once are a 503 `unavailable` with `Retry-After`: wait that long.
- A value the site cannot read is a 400 `invalid_request`, with the one thing to correct in `error.message`.
- A refused submission is a 429 with `Retry-After` and `error.retry_after_seconds`. Wait that long. A job that a limit refuses is not counted, and an attempt before the wait is refused again. The limits are in the `limits` field of `GET /api/v1/`: `in_words` reads them in one phrase, and `job_submissions` lists each one.
- Results carry the block of references: `citations.reference_list` is to be listed exactly as written, and `citations.methods_sentence` is one sentence for the Methods section of a paper (see `citing.md`).

## A site with sign-in

A site with sign-in gives access to a program as the person who allowed it, through OAuth. The program (not the person) sends `Authorization: Bearer <token>` with each request. The MCP/API page of the site says where the metadata is (RFC 9728 and RFC 8414), and a client that implements OAuth reads it. The REST interface and the MCP endpoint are two resources: a token for one is not taken at the other. The scripts send the token they find in `DEEPGE_TOKEN`.
