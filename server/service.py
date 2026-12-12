"""What a program can ask of DeepGE: the one service behind both the REST interface and the MCP endpoint.

Each function takes who is asking (``Caller``) and answers a plain dictionary, or raises ``AgentError`` with what to tell the sender, so
a request means the same thing whichever way it arrives, and the two ways in differ only in how they carry it. Nothing here has a check
or a limit of its own: the limit is the website's (``JobController.submit_limited``), the form is read by the page's own functions (``schema``),
who may see a job is the page's own (``may_see_job``), and the status and the citations are the ones the pages show.
"""

import asyncio
import json
import logging
import math
import re
from dataclasses import dataclass
from typing import Any

from ..catalog import server_tagline, web_server_entries
from ..common import (
    JOB_START_WAIT,
    LEG_EMPTY_NOTE,
    RESULT_RETENTION_DAYS,
    flatten_and_sort_workflows,
    leg_note,
    may_see_job,
    resolve_display_logs,
    result_sections,
    results_expire_on,
    workflow_group_order,
    workflow_path,
)
from .. import lookup, references, seo
from ..upload_guard import MAX_JSON_BYTES, MAX_UPLOAD_BYTES
from ..input_states import visible_inputs
from ..job_controller import JobController, summarize_option_values
from ..job_status import JobStatusManager
from ..rate_limiter import limiter, wait_in_words
from ..s3_manager import ExampleS3Manager, S3Manager, SubJobExampleS3Manager, SubJobS3Manager
from ..state import get_workflow_lookup_map, get_workflows
from ..usage_tracker import UsageTracker
from ..workflow.models import Workflow
from . import citations, examples, schema

logger = logging.getLogger(__name__)

# Where the two ways in for programs are served; every address the service gives, and the resource a sign-in is for, is made from these.
API_PATH = "/api/v1"
MCP_PATH = "/mcp"
PATHS = {"api": API_PATH, "mcp": MCP_PATH}

# A job id is made by the server (a UUID); anything else is not a job.
_JOB_ID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")

# Longest a status request is held open waiting for the job to move on: inside what the proxy in front of the server allows an idle
# connection, and the pause between two looks (the status is read from the store at most this often).
MAX_WAIT_SECONDS = 25
POLL_SECONDS = 5
# What a program is told about when to ask again.
POLL_AFTER_SECONDS = 15
# What a check answers beside "valid": that nothing was started, and how to run the request.
DRY_RUN_MESSAGE = "This was a check, so nothing was started and nothing was counted. Send the same request again without dry_run to run it."
URL_SECONDS = 3600
# Tables are shown by their first lines, verbatim: a result table can start with lines that are not its header, so none is re-read.
PREVIEW_BYTES = 256 * 1024
DEFAULT_PREVIEW_LINES = 30
MAX_PREVIEW_LINES = 1000
DEFAULT_PREVIEW_CHARS = 30_000
MAX_PREVIEW_CHARS = 40_000
MAX_FILES = 200
LOG_TAIL_LINES = 40
LOG_TAIL_CHARS = 4000
# A log is read by its lines in as many calls as it takes. The logs stored so far are short (the longest is 47 KB, the middle one 0.5 KB), so
# a call shows a whole log; these bound a call for a longer one: the lines of a part, the characters over all parts, and how much of a log is read.
# The table a web server that shows published data answers with: its rows from ``offset``, at most ``limit`` of them (a hundred unless asked) and
# at most the characters of one answer, cut where a row ends. The data of the two such web servers is 2,400 rows at most for a search.
# What an answer with a table says of itself: the whole table, part of it (with where the rest starts), or no row at all.
LOOKUP_ANSWERED = "This web server shows published data, so no job is run: this answer holds every row the search found."
LOOKUP_PART = ("This web server shows published data, so no job is run. This answer holds rows {first} to {last} of {total}: ask "
               "again with offset {next} for the rows that follow. Give find to keep fewer rows, or sort_by to put all {total} rows "
               "in order before the first ones are taken.")
LOOKUP_EMPTY = "This web server shows published data, so no job is run. The search found no row; the note says why."
DEFAULT_TABLE_ROWS = 100
MAX_TABLE_ROWS = 10_000
MAX_TABLE_CHARS = 2_000_000
MAX_LOG_LINES = 2000
MAX_LOG_CHARS = 200_000
LOG_READ_BYTES = 1024 * 1024
_TABLE_ENDINGS = (".txt", ".tsv", ".csv", ".tab")
_IMAGE_ENDINGS = (".png", ".jpg", ".jpeg", ".svg", ".gif", ".webp")


class AgentError(Exception):
    """A request that cannot be answered, with the HTTP status the REST face gives it and what to tell the sender.

    ``extra`` carries the fields of the answer beyond the message (the inputs at fault, the seconds to wait).
    """

    def __init__(self, code: str, message: str, status: int = 400, **extra: Any):
        super().__init__(message)
        self.code, self.message, self.status, self.extra = code, message, status, extra

    def body(self) -> dict[str, Any]:
        return {"error": {"code": self.code, "message": self.message, **self.extra}}

    def headers(self) -> dict[str, str]:
        """The headers an answer to this error carries: the wait it asks for."""
        return {"Retry-After": str(self.extra["retry_after_seconds"])} if "retry_after_seconds" in self.extra else {}


class Unauthorized(AgentError):
    """No valid sign-in; ``challenge`` is the ``WWW-Authenticate`` value that tells a client how to get one."""

    def __init__(self, message: str, challenge: str, code: str = "sign_in_required"):
        super().__init__(code, message, 401)
        self.challenge = challenge

    def headers(self) -> dict[str, str]:
        return {**super().headers(), "WWW-Authenticate": self.challenge}


@dataclass(frozen=True)
class Caller:
    """Who is asking: where from, the person it acts for on a site with sign-in, and the address the site is published at.

    ``origin`` has no trailing slash; ``via`` is how the request arrived (``api`` or ``mcp``): the counts of programs are kept by it, and
    a job submitted this way carries it.
    """

    ip: str
    origin: str
    via: str = "api"
    email: str | None = None
    name: str | None = None

    @property
    def user(self) -> dict[str, Any]:
        """The record the access rules read: the address, or nothing when nobody signed in."""
        return {"email": self.email, "name": self.name} if self.email else {}

    @property
    def user_info(self) -> dict[str, Any]:
        """What a job keeps of who submitted it, as for a job submitted on the page, and how: ``via`` is absent from a job of the page."""
        return {**self.user, "via": self.via}

    def link(self, path: str) -> str:
        return self.origin + path


async def record(caller: Caller, operation: str, workflow_id: str | None = None, **outcome: bool) -> None:
    """Count an operation a program asked for, apart from the page counters (``UsageTracker``); the faces count theirs here too."""
    await UsageTracker.record_agent_operation(caller.via, operation, workflow_id, **outcome)


def known(caller: Caller, name: str) -> None:
    """Raises ``unknown_web_server`` when there is no web server of this name: a request is read only for one that is there."""
    _web_server(caller, name)


def _web_server(caller: Caller, name: str) -> Workflow:
    workflows = get_workflows()
    workflow = workflows.get(name) or workflows.get(get_workflow_lookup_map().get(name.lower(), ""))
    if workflow is None:
        raise AgentError("unknown_web_server", f"There is no web server called '{name}'. The list is at {caller.link(f'{API_PATH}/workflows')}.", 404)
    return workflow


def limits() -> dict[str, Any]:
    return {"job_submissions": [{"count": limit.requests, "per_seconds": limit.seconds} for limit in limiter.limits],
            "in_words": limiter.allowance(),
            "applies_to": "jobs started on the website's own pages count toward the same limits, and a job that a limit refuses is not counted",
            "request_bytes": {"json": MAX_JSON_BYTES, "file": MAX_UPLOAD_BYTES}}


def _paths(job_id: str, caller: Caller, example: bool = False) -> dict[str, str]:
    return {
        "self": caller.link(f"{API_PATH}/jobs/{job_id}"),
        "results": caller.link(f"{API_PATH}/jobs/{job_id}/results"),
        "web": caller.link(f"/examples/{job_id}" if example else f"/jobs/{job_id}"),
    }


async def index(caller: Caller) -> dict[str, Any]:
    """Where to start: what the interface is, its limits, and how to cite DeepGE."""
    await record(caller, "index")
    return {
        "name": "DeepGE API",
        "version": 1,
        "site": caller.origin,
        "steps": [
            f"GET {API_PATH}/workflows lists the web servers.",
            f"GET {API_PATH}/workflows/{{id}} gives the inputs of one web server, with examples.",
            f"POST {API_PATH}/workflows/{{id}}/jobs with {{\"inputs\": {{...}}}} submits a job ({{\"dry_run\": true}} only checks it).",
            f"GET {API_PATH}/jobs/{{job_id}}?wait={MAX_WAIT_SECONDS} follows it until it is done.",
            f"GET {API_PATH}/jobs/{{job_id}}/results gives the files and the papers to cite.",
        ],
        "limits": limits(),
        "results_kept_days": RESULT_RETENTION_DAYS,
        "links": {"web_servers": caller.link(f"{API_PATH}/workflows"), "openapi": caller.link(f"{API_PATH}/openapi.json"), "docs": caller.link(f"{API_PATH}/docs"),
                  "mcp": caller.link(MCP_PATH), "page": caller.link(seo.AGENT_PAGE), "citation_files": caller.link(references.API_PATH)},
        "citations": citations.block(None, None, caller.origin),
    }


async def list_web_servers(caller: Caller) -> dict[str, Any]:
    """The web servers of this deployment, each once, with the groups it belongs to."""
    await record(caller, "list_web_servers")
    items, _ = flatten_and_sort_workflows(get_workflows(), workflow_group_order())
    servers = []
    for entry in web_server_entries(items):
        workflow = entry["workflow"]
        servers.append({
            "id": workflow.id,
            "title": workflow.title,
            "tagline": server_tagline(workflow),
            "groups": entry["groups"],
            "submittable": schema.refusal(workflow) is None,
            **({"answers_at_once": True} if lookup.supports(workflow) else {}),
            "links": {"describe": caller.link(f"{API_PATH}/workflows/{workflow.id}"), "web": caller.link(workflow_path(workflow.id))},
        })
    return {"count": len(servers), "web_servers": servers}


# What each web server's form asks of a request is fixed once its config is loaded, so it is read once; the web server itself is kept
# beside it to know the entry is still for the web server that is loaded.
_FORMS: dict[str, tuple[Workflow, dict[str, Any]]] = {}


def _form(workflow: Workflow) -> dict[str, Any]:
    held = _FORMS.get(workflow.id)
    if held is None or held[0] is not workflow:
        held = _FORMS[workflow.id] = (workflow, schema.describe(workflow))
    return held[1]


def with_absolute_links(markdown: str, origin: str) -> str:
    """The Markdown of a page with its links to this site written as full addresses, so that they lead somewhere outside the page."""
    return re.sub(r"\]\(/(?!/)", "](%s/" % origin.rstrip("/"), markdown)


async def describe(caller: Caller, name: str) -> dict[str, Any]:
    """One web server: what it is for, the inputs of its form with their options and ranges, presets, examples, the limits and the text its page shows (overview, help, More information and About, each where the web server has it), then the papers to cite.

    What a request needs comes first and the long texts of the page come after it: a client that reads only the start of the answer, or cuts it short, has the inputs.
    """
    workflow = _web_server(caller, name)
    await record(caller, "describe", workflow.id)
    return {
        "id": workflow.id,
        "title": workflow.title,
        "tagline": server_tagline(workflow),
        "description": workflow.description,
        **_form(workflow),
        **({"sample_outputs": _sample_outputs(workflow, caller)} if examples.sample_outputs(workflow) else {}),
        "limits": limits(),
        "links": {"web": caller.link(workflow_path(workflow.id)), "submit": caller.link(f"{API_PATH}/workflows/{workflow.id}/jobs")},
        **({"how_to_use": with_absolute_links(workflow.long_description, caller.origin)} if workflow.long_description else {}),
        **({"help": with_absolute_links(workflow.help_page, caller.origin)} if workflow.help_page else {}),
        **({"more_information": with_absolute_links(workflow.more_information, caller.origin)} if workflow.more_information else {}),
        **({"about": with_absolute_links(workflow.about_page, caller.origin)} if workflow.about_page else {}),
        "citations": citations.block(workflow, None, caller.origin, results=False),
    }


def _sample_outputs(workflow: Workflow, caller: Caller) -> list[dict[str, Any]]:
    """The stored examples of a web server, as its help page lists them: each is read with the calls that read a job, by its id."""
    return [{"title": title, "id": example_id, "links": _paths(example_id, caller, example=True)} for title, example_id in examples.sample_outputs(workflow)]


def _used(workflow: Workflow, form_data: dict[str, Any]) -> dict[str, Any]:
    """The inputs a job would run with: those the form shows, as the form holds them (a long text is shortened)."""
    showing = visible_inputs(workflow, form_data)
    used: dict[str, Any] = {}
    for inp in workflow.inputs:
        if inp.name in showing and inp.name in form_data and form_data[inp.name] not in (None, ""):
            value = form_data[inp.name]
            used[inp.name] = value if not isinstance(value, str) or len(value) <= 200 else f"{value[:200]}... ({len(value)} characters)"
    return used


async def submit(caller: Caller, name: str, inputs: Any, preset: Any = None, dry_run: Any = False, offset: Any = None, limit: Any = None, find: Any = None,
                 sort_by: Any = None, descending: Any = None, max_table_chars: int | None = None) -> dict[str, Any]:
    """Read a request against the form of a web server and, unless it is a dry run, submit the job.

    The request is checked before the limits are spent, as the form would not let it through either: a request that cannot be taken
    costs nothing and stores nothing. A job that is submitted counts against the website's limits like any other. A web server that shows
    published data runs no job: its answer is the table its search shows, the rows that hold ``find``, in order of the column ``sort_by``, from ``offset``, ``limit`` of them.
    """
    workflow = _web_server(caller, name)
    if not isinstance(dry_run, bool):
        raise AgentError("invalid_request", "'dry_run' is true or false.", 400)
    window = _table_request(workflow, offset, limit, find, sort_by, descending)
    outcome: dict[str, bool] = {}
    try:
        return await _submit(caller, workflow, inputs, preset, dry_run, outcome, window, max_table_chars or MAX_TABLE_CHARS)
    finally:
        await record(caller, "dry_run" if dry_run else ("lookup" if lookup.supports(workflow) else "submit"), workflow.id, **outcome)


@dataclass(frozen=True)
class Window:
    """The rows of a table a request asks for: the text they hold, the column they are put in order of, where to start and how many."""

    offset: int = 0
    limit: int = DEFAULT_TABLE_ROWS
    find: str | None = None
    sort_by: str | None = None
    descending: bool = False


def _table_request(workflow: Workflow, offset: Any, limit: Any, find: Any, sort_by: Any, descending: Any) -> Window:
    """The rows of a table a request asks for. Only a web server that shows published data answers with a table."""
    given = [name for name, value in (("offset", offset), ("limit", limit), ("find", find), ("sort_by", sort_by), ("descending", descending)) if value is not None]
    if not lookup.supports(workflow):
        if given:
            raise AgentError("invalid_request", (f"'{given[0]}' applies to a web server that shows published data and answers with a "
                                                 f"table; {workflow.id} runs jobs, so leave it out."), 400)
        return Window()
    if find is not None and not isinstance(find, str):
        raise AgentError("invalid_request", "'find' is the text to look for in the rows.", 400)
    if sort_by is not None and not isinstance(sort_by, str):
        raise AgentError("invalid_request", "'sort_by' is the name of a column of the table.", 400)
    if descending is not None and not isinstance(descending, bool):
        raise AgentError("invalid_request", "'descending' is true or false.", 400)
    return Window(_whole("offset", 0 if offset is None else offset, 0, 10**9), _whole("limit", DEFAULT_TABLE_ROWS if limit is None else limit, 1, MAX_TABLE_ROWS),
                  (find.strip() or None) if isinstance(find, str) else None, (sort_by.strip() or None) if isinstance(sort_by, str) else None, bool(descending))


def _is_number(value: Any) -> bool:
    return isinstance(value, int | float) and not isinstance(value, bool)


def _in_order(found: lookup.Lookup, rows: list[dict[str, Any]], window: Window) -> list[dict[str, Any]]:
    """The rows put in order of a column, the numbers as numbers and the words as words, capitals not mattering; a row with nothing in that
    column (an empty cell, or ``N/A`` among numbers) goes last whichever way the order runs, and rows that are equal keep their order."""
    if window.sort_by is None or not found.columns:
        return rows
    if window.sort_by not in found.columns:
        listed = ", ".join(f"'{name}'" for name in found.columns)
        raise AgentError("invalid_request", f"'{window.sort_by}' is not a column of the table. The columns are: {listed}.", 400)
    key = found.keys[found.columns.index(window.sort_by)]
    numeric = any(_is_number(row.get(key)) for row in rows)
    present = [row for row in rows if (_is_number(row.get(key)) if numeric else str(row.get(key) if row.get(key) is not None else "").strip() != "")]
    absent = [row for row in rows if not (_is_number(row.get(key)) if numeric else str(row.get(key) if row.get(key) is not None else "").strip() != "")]
    present.sort(key=lambda row: row[key] if numeric else str(row[key]).lower(), reverse=window.descending)
    return present + absent


def _table(found: lookup.Lookup, window: Window, max_chars: int) -> dict[str, Any]:
    """The rows of a search that are asked for, as lists of values in the order of the columns, cut to ``max_chars`` where a row ends."""
    rows = found.rows
    if window.find:
        needle = window.find.lower()
        rows = [row for row in rows if any(needle in str(value).lower() for value in row.values())]
    rows = _in_order(found, rows, window)
    kept: list[list[Any]] = []
    used = len(json.dumps(found.columns, ensure_ascii=False))
    for row in rows[window.offset:window.offset + window.limit]:
        cells = [row.get(key) for key in found.keys]
        size = len(json.dumps(cells, ensure_ascii=False)) + 1
        if kept and used + size > max_chars:
            break
        kept.append(cells)
        used += size
    return {
        "columns": found.columns,
        "rows": kept,
        "total_rows": len(found.rows),
        **({"matching_rows": len(rows)} if window.find else {}),
        **({"sorted_by": window.sort_by, "descending": window.descending} if window.sort_by and found.columns else {}),
        "offset": window.offset,
        "rows_shown": len(kept),
        "next_offset": window.offset + len(kept),
        "more": window.offset + len(kept) < len(rows),
    }


def _lookup_words(table: dict[str, Any]) -> str:
    """What the answer says of its table: it holds it whole, holds a part of it and says where the rest starts, or holds no row."""
    total = table.get("matching_rows", table["total_rows"])
    if not table["rows"]:
        return LOOKUP_EMPTY
    if table["more"] or table["offset"]:
        return LOOKUP_PART.format(first=table["offset"] + 1, last=table["next_offset"], total=total, next=table["next_offset"])
    return LOOKUP_ANSWERED


async def _lookup_answer(caller: Caller, workflow: Workflow, resolved: Any, expected: dict[str, Any], window: Window, max_chars: int) -> dict[str, Any]:
    """The answer to a request for a web server that shows published data: the table its search shows, at once, and the papers to cite.

    No job is made and nothing is stored, so there is nothing to follow, and nothing is counted as a job: the website's counts of jobs are of jobs.
    """
    try:
        found = await lookup.run(workflow, resolved.form_data)
    except lookup.LookupChoice as error:
        labels = {inp.name: inp.label for inp in workflow.inputs}
        raise AgentError("invalid_inputs", ("The request cannot be answered as it is: 'problems' names the input to correct. Nothing "
                                            "was counted."), 422,
                         problems=[{"input": error.input, "label": labels.get(error.input), "message": error.message}]) from None
    except lookup.LookupUnavailable:
        raise AgentError("unavailable", "The data of this web server cannot be read just now. Ask again in a moment.", 503) from None
    except lookup.LookupBusy as busy:
        raise AgentError("unavailable", str(busy), 503, retry_after_seconds=lookup.RETRY_SECONDS) from None
    table = _table(found, window, max_chars)
    return {
        "web_server": workflow.id,
        "status": "succeeded",
        "done": True,
        "answered_at_once": True,
        "message": _lookup_words(table),
        "runs_with": _used(workflow, resolved.form_data),
        **({"note": found.note} if found.note else {}),
        "table": table,
        "links": {"web": caller.link(workflow_path(workflow.id))},
        "citations": expected,
    }


async def _submit(caller: Caller, workflow: Workflow, inputs: Any, preset: Any, dry_run: bool, outcome: dict[str, bool], window: Window,
                  max_table_chars: int) -> dict[str, Any]:
    """``submit`` for a web server that is found; ``outcome`` says whether a job was made and whether the limit refused the attempt."""
    why_not = schema.refusal(workflow)
    if why_not:
        raise AgentError("not_submittable", why_not, 409)
    if not isinstance(inputs, dict):
        raise AgentError("invalid_request", "'inputs' must be an object with one entry for each input to set.", 400)
    if preset is not None and not isinstance(preset, str):
        raise AgentError("invalid_request", "'preset' must be the name of a preset.", 400)

    try:
        resolved = await schema.resolve(workflow, inputs, preset)
    except schema.Unavailable:
        raise AgentError("unavailable", "The choices of this form could not be found just now, through no fault of yours. Try again shortly.", 503) from None
    if resolved.problems:
        labels = {inp.name: inp.label for inp in workflow.inputs}
        raise AgentError(
            "invalid_inputs",
            f"The request cannot be run as it is: {len(resolved.problems)} input{'s' if len(resolved.problems) != 1 else ''} to correct. "
            "Nothing was submitted and nothing was counted.",
            422,
            problems=[
                {"input": problem.input, "label": labels.get(problem.input), "message": problem.message,
                 **({"options": list(problem.options), "options_total": problem.options_total} if problem.options else {}),
                 **({"hint": more} if (more := schema.hint(workflow, resolved.form_data, problem.input)) else {})}
                for problem in resolved.problems
            ],
        )
    options = summarize_option_values(workflow.inputs, resolved.form_data)
    if dry_run:
        return {"valid": True, "dry_run": True, "message": DRY_RUN_MESSAGE, "web_server": workflow.id, "runs_with": _used(workflow, resolved.form_data),
                "limits": limits(), "citations": citations.block(workflow, options, caller.origin, results=False)}
    if lookup.supports(workflow):
        return await _lookup_answer(caller, workflow, resolved, citations.block(workflow, options, caller.origin), window, max_table_chars)

    result = await JobController.submit_limited(
        workflow, resolved.form_data, resolved.uploaded_files, caller.user_info, client_ip=caller.ip
    )
    status = result["status"]
    if status == "rate_limited":
        wait = int(result["retry_after_seconds"])
        outcome["limited"] = not result.get("fault")
        if result.get("fault"):
            raise AgentError("unavailable", result["message"], 503, retry_after_seconds=wait)
        raise AgentError("rate_limited",
                         f"Too many jobs have been submitted (at most {limiter.allowance()}). "
                         f"Nothing was submitted and nothing was counted. Try again in {wait_in_words(wait)}; an attempt before then is refused again.",
                         429, retry_after_seconds=wait, limits=limits())
    job_id = result.get("job_id")
    if status != "success" or not job_id:
        if job_id:
            raise AgentError("could_not_start", result["message"], 503, job_id=job_id)
        raise AgentError("submission_refused", result.get("message") or "The job could not be submitted.", 422)
    outcome["job"] = True
    logger.info("Job %s submitted to %s through the %s interface", job_id, workflow.id, caller.via)
    links = _paths(job_id, caller)
    return {
        "job_id": job_id,
        "web_server": workflow.id,
        "status": "submitted",
        "message": (f"Your job was submitted. A job usually starts after a wait of {JOB_START_WAIT}. The job's page is {links['web']}." + _ASK_AGAIN
                    + " When `done` is true, ask for the results if `results_ready` is true; if it is false, there are no results and the status message says what happened."),
        "poll_after_seconds": POLL_AFTER_SECONDS,
        "links": links,
        "citations": citations.block(workflow, options, caller.origin, results=False),
    }


def _workflow_of(info: dict[str, Any]) -> Workflow | None:
    """The web server that ran a job, or ``None`` when this deployment no longer has it."""
    return get_workflows().get(info.get("workflow_id", ""))


async def _presented(job_id: str, info: dict[str, Any]) -> tuple[str, bool]:
    """What a person is shown of a job (its status, in lower case), and whether it has results to read: it has succeeded, or one of its parts has.

    A program asks again and again, and each answer may come from another replica, so an answer is never taken from what one replica
    remembers of a job that was not done a moment ago: ``_job`` and this read the store itself until the job is done.
    """
    shown, any_leg_succeeded = await JobStatusManager.presented_status(job_id, info, fresh=True)
    shown = shown.lower()
    return shown, shown == "succeeded" or any_leg_succeeded


def _expiry(info: dict[str, Any]) -> dict[str, str]:
    """The date a job's results are deleted, as the field an answer carries, or nothing when the job does not say when it was submitted."""
    expires = results_expire_on(info.get("submitted_at"))
    return {"results_deleted_after": expires.date().isoformat()} if expires else {}


async def cite(caller: Caller, name: Any = None, job_id: Any = None) -> dict[str, Any]:
    """The papers to cite: for DeepGE itself, for one web server, or for a job (its web server's, and what the options it used add)."""
    if job_id is not None:
        subject = await _subject(caller, job_id)
        workflow, submitted = _workflow_of(subject.info), subject.info.get("option_values")
    else:
        workflow, submitted = (_web_server(caller, name) if name else None), None
    await record(caller, "cite", workflow.id if workflow else None)
    return citations.block(workflow, submitted, caller.origin)


def _whole(name: str, value: Any, low: int, high: int) -> int:
    """``value`` as a whole number held between ``low`` and ``high``; a value that is no number is refused."""
    if isinstance(value, bool) or not isinstance(value, int | float | str):
        raise AgentError("invalid_request", f"'{name}' takes a whole number.", 400)
    try:
        # a whole number is kept as it is, since the float of one beyond about 10**308 does not exist; "1e999" and "Infinity" are no number to hold
        number = value if isinstance(value, int) else int(float(value))
    except (ValueError, OverflowError):
        raise AgentError("invalid_request", f"'{name}' takes a whole number.", 400) from None
    return max(low, min(number, high))


def _wait(value: Any) -> float:
    """The seconds a status request may be held: a number, held between none and ``MAX_WAIT_SECONDS``."""
    if value is None:
        return 0.0
    if isinstance(value, bool) or not isinstance(value, int | float | str):
        raise AgentError("invalid_request", "'wait' takes a number of seconds.", 400)
    try:
        seconds = float(value)
    except ValueError:
        raise AgentError("invalid_request", "'wait' takes a number of seconds.", 400) from None
    if not math.isfinite(seconds):
        raise AgentError("invalid_request", "'wait' takes a number of seconds.", 400)
    return max(0.0, min(seconds, MAX_WAIT_SECONDS))


def _valid_job_id(caller: Caller, job_id: Any) -> str:
    if not isinstance(job_id, str) or not _JOB_ID.fullmatch(job_id):
        raise _no_such_job(caller)
    return job_id


def _no_such_job(caller: Caller) -> AgentError:
    # a job that is not there and one that is somebody else's answer the same
    return AgentError("job_not_found", "There is no job with that id, or it is not yours to see.", 404)


async def _job(caller: Caller, job_id: str, *, fresh: bool = False) -> dict[str, Any]:
    """The record of a job the caller may see, as the store holds it.

    ``fresh`` reads a job that is not done from the store rather than from what this replica read of it a few seconds ago.
    """
    if not await may_see_job(job_id, caller.user):
        raise _no_such_job(caller)
    async with S3Manager() as s3:
        info, how = await JobStatusManager.get_job_status_with_manager(job_id, s3, return_status=True, fresh=fresh)
    if how == "missing":
        raise _no_such_job(caller)
    if how != "ok":
        raise AgentError("unavailable", "The job could not be looked up right now. Please try again in a moment.", 503)
    return info


@dataclass(frozen=True)
class Subject:
    """What an id names: a job, or a stored example of a web server, with the record the store holds of it."""

    id: str
    info: dict[str, Any]
    example: bool = False
    title: str | None = None


async def _subject(caller: Caller, job_id: Any, *, fresh: bool = False) -> Subject:
    """The job or the example ``job_id`` names.

    An id that the help page of a web server lists as an example is that example, for whoever asks and however old the job it was made
    from: it is read from the permanent copy, whose record is public as its page is. Any other id is a job, and is the caller's to see
    or is not found.
    """
    job_id = _valid_job_id(caller, job_id)
    listed = examples.named(job_id)
    if listed is None:
        return Subject(job_id, await _job(caller, job_id, fresh=fresh))
    info = await examples.record(job_id)
    if info is None:
        raise _no_such_job(caller)
    return Subject(job_id, {**info, "workflow_id": info.get("workflow_id") or listed[0].id}, True, listed[1])


# What a job that is not done is said to be doing, by its status. Each text ends by telling the one who reads it to ask again: an agent with a short
# context stops early otherwise, and is told so in the same words by every interface.
_ASK_AGAIN = " Ask for the status again and again until the answer says `done` is true. Do not stop early: this can take many minutes."
_UNDERWAY = {
    "pending": "Your job is waiting its turn and starts by itself." + _ASK_AGAIN,
    "submitted": "Your job is waiting its turn and starts by itself." + _ASK_AGAIN,
    "creating": "Your job is starting: the model is loading." + _ASK_AGAIN,
    "running": "Your job is running." + _ASK_AGAIN,
    "restarting": "Your job is running." + _ASK_AGAIN,
}
# What the results of a job say to the one who reads them; {page} is the address of the job's page.
RESULTS_WORDS = ("The results are ready. Show the person the first lines of each table in `files[].preview` and the download address of every file. "
                 "Those are only the first lines of a table, and more lines of a table can be asked for. The job's page is {page}. "
                 "The papers to cite follow. List them as written, and say that the results were produced with DeepGE.")
RESULTS_PART_WORDS = ("Only some parts of your job have results; the other parts are still running or have failed. `parts` says where each part is. "
                      "Ask for the status of the job again to see when the rest is finished. The files here are those of the parts that have results. "
                      "Show the person the first lines of each table in `files[].preview` and the download address of every file. "
                      "Those are only the first lines of a table, and more lines of a table can be asked for. The job's page is {page}. "
                      "The papers to cite follow. List them as written, and say that the results were produced with DeepGE.")


def _words(status: str, page: str | None = None) -> str:
    if status == "succeeded":
        return "Your job finished. Its results are ready, and the papers to cite are listed with them." + (f" The job's page is {page}." if page else "")
    if status == "failed":
        return "Your job failed. Its last messages, in 'log_tail', usually say why."
    return _UNDERWAY.get(status, "Your job is waiting to start." + _ASK_AGAIN)


def _tail(text: str) -> str:
    lines = text.strip().splitlines()[-LOG_TAIL_LINES:]
    return "\n".join(lines)[-LOG_TAIL_CHARS:]


async def status(caller: Caller, job_id: Any, wait_seconds: Any = None, logs: Any = None, part: Any = None, tail: Any = None, offset: Any = None,
                 max_log_chars: int | None = None) -> dict[str, Any]:
    """Where a job stands. With ``wait_seconds`` the answer is held until the job is done or the time is up (at most ``MAX_WAIT_SECONDS``).

    With ``logs`` (or ``part``, ``tail`` or ``offset``, which only the log has) the answer also holds what the job printed, in any status.
    """
    asked = _log_request(logs, part, tail, offset)
    job_id = _valid_job_id(caller, job_id)
    loop = asyncio.get_running_loop()
    deadline = loop.time() + _wait(wait_seconds)
    while True:
        subject = await _subject(caller, job_id, fresh=True)
        if subject.example:
            payload = await _example_status(caller, subject)
            return {**payload, **({"logs": await _log_entries(subject, "succeeded", asked, max_log_chars or MAX_LOG_CHARS)} if asked else {})}
        info = subject.info
        shown, ready = await _presented(job_id, info)
        remaining = deadline - loop.time()
        if JobStatusManager.is_terminal_status(shown) or remaining <= 0:
            break
        await asyncio.sleep(min(POLL_SECONDS, remaining))

    workflow = _workflow_of(info)
    await record(caller, "status", workflow.id if workflow else None)
    done = JobStatusManager.is_terminal_status(shown)
    links = _paths(job_id, caller)
    payload: dict[str, Any] = {
        "job_id": job_id,
        "web_server": info.get("workflow_id"),
        "status": shown,
        "done": done,
        "results_ready": ready,
        "message": _words(shown, links["web"]),
        "links": links,
        "submitted_at": info.get("submitted_at"),
        **({"completed_at": info["completed_at"]} if info.get("completed_at") else {}),
        **_expiry(info),
        **({} if done else {"poll_after_seconds": POLL_AFTER_SECONDS}),
        **({"note": " ".join(workflow.log_note.split())} if workflow and workflow.log_note and shown in ("running", "restarting") else {}),
    }
    legs = info.get("sub_jobs") or []
    if legs and workflow:
        payload["parts"] = [await _part_status(job_id, leg) for leg in result_sections(workflow, legs)]
    if shown == "failed":
        payload["log_tail"] = _tail(await JobStatusManager.get_job_logs(job_id))
    if ready and workflow:
        payload["citations"] = citations.block(workflow, info.get("option_values"), caller.origin)
    if asked:
        payload["logs"] = await _log_entries(subject, shown, asked, max_log_chars or MAX_LOG_CHARS)
    return payload


async def _part_status(job_id: str, leg: Any) -> dict[str, Any]:
    """One part of a job as the status shows it: where it stands, and for a part that failed its own last lines, which the log of the whole job does not hold."""
    part: dict[str, Any] = {"id": leg.id, "title": leg.title, "status": leg.status}
    if str(leg.status).lower() == "failed":
        part["log_tail"] = _tail(await JobStatusManager.get_stored_logs(job_id, leg.id, "failed"))
    return part


async def _example_status(caller: Caller, subject: Subject) -> dict[str, Any]:
    """What an example is: a result that was stored and is kept, so it is always done."""
    info = subject.info
    workflow = _workflow_of(info)
    await record(caller, "status", workflow.id if workflow else None)
    payload: dict[str, Any] = {
        "job_id": subject.id,
        "example": True,
        "title": subject.title,
        "web_server": info.get("workflow_id"),
        "status": "succeeded",
        "done": True,
        "results_ready": True,
        "message": "This is a stored example of the web server. Its results are kept permanently, and the papers to cite are listed with them.",
        **({"submitted_at": info["submitted_at"]} if info.get("submitted_at") else {}),
        **({"completed_at": info["completed_at"]} if info.get("completed_at") else {}),
        "links": _paths(subject.id, caller, example=True),
    }
    legs = info.get("sub_jobs") or []
    if legs and workflow:
        payload["parts"] = [{"id": leg.id, "title": leg.title, "status": leg.status} for leg in result_sections(workflow, legs)]
    if workflow:
        payload["citations"] = citations.block(workflow, info.get("option_values"), caller.origin)
    return payload


def _kind(name: str) -> str:
    lowered = name.lower()
    if lowered.endswith(".zip"):
        return "archive"
    if lowered.endswith(_TABLE_ENDINGS):
        return "table"
    if lowered.endswith(_IMAGE_ENDINGS):
        return "image"
    return "file"


def _preview(text: str, cut: bool, lines: int, chars: int, name: str) -> dict[str, Any]:
    """The first lines of a table, as the file has them, within the line and character budgets."""
    rows = text.splitlines()
    if cut and len(rows) > 1 and not text.endswith(("\n", "\r")):
        rows = rows[:-1]  # the last line was cut off by the byte limit; a first line that is cut is all there is to show
    shown: list[str] = []
    used = 0
    clipped = False
    for row in rows[:lines]:
        if shown and used + len(row) + 1 > chars:
            break
        clipped = clipped or len(row) > chars
        shown.append(row[:chars])
        used += len(row) + 1
    first = shown[0] if shown else ""
    return {
        "format": "csv" if name.lower().endswith(".csv") else "tsv" if "\t" in first else "text",
        "text": "\n".join(shown),
        "lines_shown": len(shown),
        "truncated": cut or clipped or len(rows) > len(shown),
    }


async def _files(s3: S3Manager, job_id: str, workflow: Workflow, lines: int, budget: list[int], part: dict | None, limit: int) -> tuple[list[dict[str, Any]], bool]:
    """The files a job left, the ones its web server declares first, each with a download address and, for a table, its first lines.

    ``budget`` is the characters of table previews still to spend across the whole answer, taken in the order the files come. A
    web server that declares a whole folder as its output (an empty ``s3_path``) has every file in it listed, up to ``limit``; the
    second value says whether there were more.
    """
    prefix = s3.get_job_output_prefix(job_id)
    present = await s3.list_objects(prefix, limit + 1)
    declared = {s3.get_job_output_path(job_id, out.s3_path): out for out in workflow.s3_outputs or [] if out.s3_path and not out.s3_path.endswith("/")}
    if len(present) > limit:
        # The listing stopped at its limit, in the order of the keys, so a declared file that sorts late is asked for by its key.
        for found in await asyncio.gather(*(s3.list_objects(key, 1) for key in declared if key not in present)):
            present.update({key: size for key, size in found.items() if key in declared})
    shown = {out.source_path: out for out in workflow.outputs or [] if out.source_path}
    keys = [key for key in declared if key in present] + sorted(key for key in present if key not in declared and key != prefix)
    files = []
    for key in keys[:limit]:
        name = key[len(prefix):]
        output, stored = shown.get(name), declared.get(key)
        kind = _kind(name)
        entry: dict[str, Any] = {
            "name": name,
            "title": (output.title if output and output.title else None) or (stored.name.replace("_", " ") if stored else name),
            "kind": kind,
            "size_bytes": present[key],
            "url": await s3.generate_presigned_url(key, expiration=URL_SECONDS, download_filename=(output.download_filename if output else None)),
            "url_expires_in_seconds": URL_SECONDS,
            **({"part": part["id"], "part_title": part["title"]} if part else {}),
        }
        if kind == "table" and budget[0] > 0 and lines > 0:
            head = await s3.read_head(key, PREVIEW_BYTES)
            if head is not None:
                preview = _preview(head[0], head[1], lines, budget[0], name)
                budget[0] -= len(preview["text"])
                entry["preview"] = preview
        files.append(entry)
    return files, len(keys) > limit


async def results(caller: Caller, job_id: Any, preview_lines: Any = DEFAULT_PREVIEW_LINES, preview_chars: Any = DEFAULT_PREVIEW_CHARS, max_files: int = MAX_FILES,
                  max_chars: int = MAX_PREVIEW_CHARS) -> dict[str, Any]:
    """The results of a job: the files it made with a download address for each, the first lines of its tables, and the papers to cite.

    A multi-part job answers as soon as one of its parts has succeeded; ``complete`` says whether every part has.
    """
    subject = await _subject(caller, job_id, fresh=True)
    job_id, info, example = subject.id, subject.info, subject.example
    shown, ready = ("succeeded", True) if example else await _presented(job_id, info)
    if not ready:
        raise AgentError("results_not_ready", f"It has no results yet. {_words(shown)}" if shown != "failed" else "This job has no results because it failed.", 409,
                         job_status=shown, links=_paths(job_id, caller))
    workflow = _workflow_of(info)
    if workflow is None:
        raise AgentError("unknown_web_server", "The web server that ran this job is not available.", 404)

    await record(caller, "results", workflow.id)
    lines = _whole("preview_lines", preview_lines, 0, MAX_PREVIEW_LINES)
    budget = [_whole("preview_chars", preview_chars, 0, max_chars)]
    files: list[dict[str, Any]] = []
    more = False
    parts = None
    async with (ExampleS3Manager() if example else S3Manager()) as s3:
        if workflow.is_multi_job:
            parts = []
            for leg in result_sections(workflow, info.get("sub_jobs") or []):
                reference = get_workflows().get(leg.workflow_id)
                part = {"id": leg.id, "title": leg.title, "status": leg.status}
                if reference is None:
                    part["note"] = f"The web server '{leg.workflow_id}' that ran this part is not available."
                elif note := leg_note(leg.status):
                    part["note"] = note
                else:
                    # the files of every part count against one limit, so the answer is as long for a job in five parts as for a job in one
                    async with (SubJobExampleS3Manager if example else SubJobS3Manager)(leg.id, s3) as sub:
                        found, cut = await _files(sub, job_id, reference, lines, budget, part, max(max_files - len(files), 0))
                    files.extend(found)
                    more = more or cut
                    if not found and not cut:
                        part["note"] = LEG_EMPTY_NOTE
                parts.append(part)
        else:
            files, more = await _files(s3, job_id, workflow, lines, budget, None, max_files)
    links = _paths(job_id, caller, example)
    return {
        "job_id": job_id,
        "web_server": workflow.id,
        "status": shown,
        "complete": shown == "succeeded",
        "message": (RESULTS_WORDS if shown == "succeeded" else RESULTS_PART_WORDS).replace("{page}", links["web"]),
        "links": links,
        **({"example": True, "title": subject.title} if example else _expiry(info)),
        **({"parts": parts} if parts is not None else {}),
        "files": files,
        **({"more_files_than_listed": True} if more else {}),
        **({"note": LEG_EMPTY_NOTE} if not files and parts is None else {}),
        "citations": citations.block(workflow, info.get("option_values"), caller.origin),
    }


def _window(lines: list[str], start: int, end: int, budget: int, from_end: bool) -> tuple[int, list[str]]:
    """The lines from ``start`` up to ``end``, cut to ``budget`` characters: from their last line when ``from_end`` (the end of a log is what is
    asked for), else from their first. A single line longer than the budget is shortened rather than dropped. Returns the first line's index."""
    chosen = lines[start:end]
    kept: list[str] = []
    used = 0
    for line in (reversed(chosen) if from_end else chosen):
        if kept and used + len(line) + 1 > budget:
            break
        kept.append(line[:max(budget, 1)])
        used += len(line) + 1
    if from_end:
        kept.reverse()
        start = end - len(kept)
    return start, kept


async def _stored_text(subject: Subject, sub_id: str | None, status: str, note: str | None) -> str:
    """The log of a job, or of one of its parts, as the page shows it while the job runs or has failed: the stored text with the web server's note before it."""
    if subject.example:
        async with ExampleS3Manager() as s3:
            key = f"{s3.get_job_prefix(subject.id)}logs/{sub_id}.txt" if sub_id else f"{s3.get_job_prefix(subject.id)}logs.txt"
            return await s3.read_file(key, max_size=LOG_READ_BYTES) or ""
    return resolve_display_logs(await JobStatusManager.get_stored_logs(subject.id, sub_id, status), note, status)


def _log_request(logs: Any, part: Any, tail: Any, offset: Any) -> tuple[str | None, int | None, int] | None:
    """What a status request asks of the log, or ``None`` when it asks for none: the log is asked for with ``logs``, and is given too to a request
    that names ``part``, ``tail`` or ``offset``, which only the log has. Returns the part, the number of last lines and the line to start from."""
    if logs is not None and not isinstance(logs, bool):
        raise AgentError("invalid_request", "'logs' is true or false.", 400)
    if part is not None and not isinstance(part, str):
        raise AgentError("invalid_request", "'part' is the id of a part, as the status of the job lists it.", 400)
    if tail is not None and offset is not None:
        raise AgentError("invalid_request", "Give 'tail' or 'offset', not both.", 400)
    if not (logs or part is not None or tail is not None or offset is not None):
        return None
    return part, None if tail is None else _whole("tail", tail, 1, MAX_LOG_LINES), 0 if offset is None else _whole("offset", offset, 0, 10**9)


async def _log_entries(subject: Subject, shown: str, asked: tuple[str | None, int | None, int], max_chars: int) -> list[dict[str, Any]]:
    """What a job printed: one entry for a job, one for each part of a job in several parts.

    A log is read from its first line, or from ``offset`` lines in, or as its last ``tail`` lines. A long one is read in several calls:
    ``next_offset`` is where the next call starts, and for a job that is not done the lines that came since are the ones from there on.
    """
    part, last, first = asked
    info, example = subject.info, subject.example
    workflow = _workflow_of(info)
    legs = [sub for sub in info.get("sub_jobs") or [] if str(sub.get("id") or "").strip()]
    wanted: list[tuple[str | None, str | None, str, str | None]] = []   # id, title, status, the note the page puts before the log
    if legs:
        by_id = {sw.id: sw for sw in (workflow.sub_workflows or [])} if workflow else {}
        general = workflow.log_note if workflow else None
        for sub in legs:
            sub_id = str(sub["id"]).strip()
            own = by_id.get(sub_id)
            note = own.log_note if own is not None and own.log_note is not None else general
            wanted.append((sub_id, sub.get("title") or sub.get("workflow_id") or sub_id, str(sub.get("status", "unknown")).lower(), note))
        if part is not None and part not in {w[0] for w in wanted}:
            raise AgentError("invalid_request", f"This job has no part called '{part}'. Its parts are: {', '.join(str(w[0]) for w in wanted)}.", 400)
        wanted = [w for w in wanted if part is None or w[0] == part]
    else:
        if part is not None:
            raise AgentError("invalid_request", "This job is not in parts, so it has one log: leave 'part' out.", 400)
        wanted.append((None, None, shown, workflow.log_note if workflow else None))

    budget = max_chars
    entries = []
    for sub_id, title, status, note in wanted:
        lines = (await _stored_text(subject, sub_id, status, None if example else note)).splitlines()
        total = len(lines)
        if last is not None:
            start, end = max(0, total - last), total
        else:
            start = min(first, total)
            end = min(total, start + MAX_LOG_LINES)
        start, kept = _window(lines, start, end, max(budget, 1), from_end=last is not None)
        budget -= sum(len(line) + 1 for line in kept)
        entries.append({
            **({"part": sub_id, "title": title} if sub_id else {}),
            "status": status,
            "text": "\n".join(kept),
            "lines_shown": len(kept),
            "total_lines": total,
            "offset": start,
            "next_offset": start + len(kept),
            "more": start + len(kept) < total,
        })
    return entries
