# The REST interface

A script, or an assistant without MCP, can run DeepGE through the REST interface. It runs the same web servers under the same limits and gives the same answers as the MCP tools, with the papers to cite in each one.

The kit has scripts that make these calls for you, in Python, shell, R and JavaScript (`scripts/`, with its own `README.md`): `run` checks a request, submits it, waits for the job, writes the result files to a folder and prints the papers to cite. Use the calls below from another language, or to see what the scripts do.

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
curl -s $SITE/jobs/<job_id>/results             # the files, the first lines of the tables and the papers to cite
curl -s $SITE/jobs/<job_id>/citations           # the papers to cite
```

Use the inputs that the description of the web server lists, and the `examples` it gives as a starting point. The site says which web servers exist, so read the list and choose an `id` from it. The same answer carries the text the website shows about the web server, each where the web server has it: `how_to_use` (the Overview panel of its page), `help` (the page "How to run this web server"), `more_information` (the notes under More information) and `about` (the page "About this web server").

## Answers

- A request that is wrong is a 422 with `error.code` `invalid_inputs` and, for each input to correct, `problems[].message` and, where the input takes a choice, `problems[].options`. Nothing was submitted and nothing was counted.
- A refused submission is a 429 with `Retry-After` and `error.retry_after_seconds`. Wait that long. A job that a limit refuses is not counted, and an attempt before the wait is refused again. The limits are in the `limits` field of `GET /api/v1/`: `in_words` reads them in one phrase, and `job_submissions` lists each one.
- Results carry the block of references: `citations.reference_list` is to be listed exactly as written (see `citing.md`).

## A site with sign-in

A site with sign-in gives access to a program as the person who allowed it, through OAuth. The program (not the person) sends `Authorization: Bearer <token>` with each request. The MCP/API page of the site says where the metadata is (RFC 9728 and RFC 8414), and a client that implements OAuth reads it. The REST interface and the MCP endpoint are two resources: a token for one is not taken at the other. The scripts send the token they find in `DEEPGE_TOKEN`.
