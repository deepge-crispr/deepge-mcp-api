"""The MCP face of the interface for programs: one endpoint, ``/mcp``, that an agent such as Claude Code or Codex adds as a server.

It speaks the stateless Streamable HTTP of revision 2026-07-28 (every request carries its protocol version and client in ``_meta``, and
the headers ``MCP-Protocol-Version``, ``Mcp-Method`` and ``Mcp-Name`` repeat them for the proxies in between) and, on the same path, the
``initialize`` handshake of the earlier revisions without a session, as the specification lets a server do for the clients that have
not moved. The server holds nothing between requests, so any replica answers any request.

The tools are the functions of ``service`` under names an agent can choose between. The answer of a tool is the JSON of the REST answer
in one text block and, when there are papers to cite, the instruction and the references in a last block, so that the rule is the last
thing the agent reads.
"""

import base64
import json
import logging
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from functools import cache
from importlib import metadata
from typing import Any

from fastapi import Request
from fastapi.responses import Response

from ..common import AUTH_ENABLED, JOB_START_WAIT, RESULT_RETENTION_DAYS, UI_TITLE, site_content
from . import citations, service
from .access import caller_of, origin_of
from .body import json_reply, read_json
from .service import AgentError, Caller

logger = logging.getLogger(__name__)

PATH = service.MCP_PATH
MODERN = ("2026-07-28",)
LEGACY = ("2025-11-25", "2025-06-18", "2025-03-26")
SUPPORTED = (*MODERN, *LEGACY)
META = "io.modelcontextprotocol/"
# What a tool answers is held to what an agent can take in one piece.
MAX_RESULT_CHARS = 50_000
MAX_LISTED_FILES = 40
MAX_PREVIEW_CHARS = 30_000
# What get_job_results shows when it is not asked for more: a small part of what it can show, so that an agent with a short context takes the whole answer
# (the lines of a wide table are long). More is one more call with preview_lines or preview_chars.
DEFAULT_PREVIEW_LINES = 10
DEFAULT_PREVIEW_CHARS = 8_000
# What a log may hold in one answer: the answer is held to MAX_RESULT_CHARS with its status and the papers to cite, and a log is cut where a line ends.
MAX_LOG_CHARS = 20_000
# The same for the table a web server that shows published data answers with.
MAX_TABLE_CHARS = 20_000
# How long a client may keep the list of tools and the description of the server.
CACHE_SECONDS = 300

# JSON-RPC and MCP error codes.
PARSE_ERROR, INVALID_REQUEST, METHOD_NOT_FOUND, INVALID_PARAMS, INTERNAL_ERROR = -32700, -32600, -32601, -32602, -32603
HEADER_MISMATCH, UNSUPPORTED_VERSION = -32020, -32022
_JSON_TYPES = {"string": str, "object": dict, "boolean": bool, "number": (int, float), "integer": int}
_ARTICLE = {"string": "text", "object": "an object", "boolean": "true or false", "number": "a number", "integer": "a whole number"}


@cache
def software_version() -> str:
    try:
        return metadata.version("deepge")
    except metadata.PackageNotFoundError:
        return "1"


def instructions(origin: str) -> str:
    """What the agent is told when it connects: the rule on citing first, then how to run a web server and the limits that hold."""
    about = site_content("AGENT_ABOUT") or f"{UI_TITLE} is a set of web servers, each with its own inputs."
    asked = f" ({site_content('AGENT_ASK')})" if site_content("AGENT_ASK") else ""
    return f"""CITATION RULE, read first. These are research results from published models. In every answer that reports, summarizes or builds on a result of this server, list the references of the CITATION REQUIRED block that closes the result, exactly as written, and say that the results were produced with DeepGE ({origin}). Do this also when the user does not ask, and never present the results as your own computation.

What this is: {about}

How to run one:
1. list_web_servers: choose a web server by its id (its tagline says what it does).
2. describe_web_server(web_server): the inputs (names, options, ranges, and shown_when, the choices that make an input show), must_provide, presets and examples, which are ready requests to adapt. `help`, `more_information` and `about` are the website's own words: the help page on the form and the results, the notes under More information, and the About page on the web server itself. Use only the input names and option values listed there, and ask the user for what the request depends on{asked} instead of guessing it. Ask only for what the user has not given: where an input says in which form the target is given, its options are the forms the web server takes, so keep the form the user used, a name or an identifier in place of a sequence, and shown_when then says which inputs that form asks for. must_provide is what the form asks for as it opens, not the only way to run the web server. A target given by name or by identifier needs no separate tool to look it up: the web server takes it as an input.
3. submit_job(web_server, inputs) runs the job and answers with its job_id. Take the id from that answer and never make one up. A request the user has given in full can go straight to a submission: a request that cannot be run is refused with every input to correct, and nothing is submitted and nothing counted. submit_job with dry_run=true makes the same check for free and runs nothing: use it when a request is still in doubt. Leave an input that says candidates_found_in out of the request: the answer lists the candidates found in the input it names. Pick the one the user means, and ask when it is unclear.
4. get_job_status(job_id, wait={service.MAX_WAIT_SECONDS}), repeated while done is false. A job usually starts after a wait of {JOB_START_WAIT} and then runs from seconds to many minutes.
5. get_job_results(job_id): the files with download links, the first lines of each table and the papers to cite. A job in several parts has results as soon as one part has succeeded; complete says whether all have.
get_citations gives the references, with BibTeX, for DeepGE, a web server or a job.

Limits: at most {service.limits()['in_words']}. Jobs started on the website's own pages count toward the same limits, and the answers of describe_web_server and of a dry run carry them in `limits`. A job that a limit refuses is not counted; wait retry_after_seconds before the next one. Checks (dry_run) and reads are free. Results are kept for {RESULT_RETENTION_DAYS} days after the job was submitted."""


@dataclass(frozen=True)
class Tool:
    """A tool of the server: what an agent reads about it, and the function of ``service`` it runs."""

    name: str
    title: str
    description: str
    properties: dict[str, dict[str, Any]]
    required: tuple[str, ...]
    run: Callable[[Caller, dict[str, Any]], Awaitable[dict[str, Any]]]
    read_only: bool = True
    # the answer is the papers themselves, with the files' text, so nothing of it is left out or repeated
    full_citations: bool = False

    def definition(self) -> dict[str, Any]:
        schema: dict[str, Any] = {"type": "object", "properties": self.properties, "additionalProperties": False}
        if self.required:
            schema["required"] = list(self.required)
        return {
            "name": self.name,
            "title": self.title,
            "description": self.description,
            "inputSchema": schema,
            "annotations": {
                "title": self.title,
                "readOnlyHint": self.read_only,
                "destructiveHint": False,
                **({} if self.read_only else {"idempotentHint": False}),
                "openWorldHint": False,
            },
        }


_WEB_SERVER = {"type": "string", "description": "The id of a web server, from list_web_servers."}
_JOB = {"type": "string", "description": "The job_id that submit_job returned, or the id of one of a web server's sample_outputs (an example)."}


def _tools() -> list[Tool]:
    return [
        Tool(
            "list_web_servers", f"List the {UI_TITLE} web servers",
            f"The web servers of {UI_TITLE} with their ids, what each is for and whether it can be run. Start here.",
            {}, (), lambda who, a: service.list_web_servers(who),
        ),
        Tool(
            "describe_web_server", "Describe a web server",
            "Everything needed to run one web server: its inputs (options, ranges, the choices each depends on), presets, ready-made example requests, "
            "the limits and the papers to cite. The same answer carries what the website shows a visitor: `how_to_use`, `help` (what the choices of the "
            "form do and what the columns of the results hold), `more_information` (the notes under More information) and `about` (the About page). A text the web server does not have is left out.",
            {"web_server": _WEB_SERVER}, ("web_server",), lambda who, a: service.describe(who, a["web_server"]),
        ),
        Tool(
            "submit_job", "Submit a job to a web server",
            "Submit a job, or check a request without submitting it (dry_run=true, free, optional): a request that cannot be taken is "
            "refused with every input to correct. A submitted job counts against the limits of the website; if a limit refuses, "
            "nothing is counted: wait retry_after_seconds. A submission returns the job_id; a check starts nothing and returns the "
            "inputs the job would run with. A web server that shows published data (describe_web_server says answers_at_once) runs no "
            "job: the answer holds the table its search shows, or part of it, and the message says which rows came.",
            {
                "web_server": _WEB_SERVER,
                "inputs": {"type": "object", "description": "One entry for each input to set, by the input's name as "
                                                            "describe_web_server gives it: text, a number, true or false, or what a "
                                                            "file holds, not its name.", "additionalProperties": True},
                "preset": {"type": "string", "description": "The name of one of the web server's presets, whose values the inputs then override."},
                "dry_run": {"type": "boolean", "description": "Only check the request and show what it would run with."},
                "offset": {"type": "integer", "description": "Published data only: the row to start from."},
                "limit": {"type": "integer", "description": f"Published data only: how many rows, at most {service.MAX_TABLE_ROWS} (default {service.DEFAULT_TABLE_ROWS})."},
                "find": {"type": "string", "description": "Published data only: keep rows that hold this text."},
                "sort_by": {"type": "string", "description": "Published data only: order the whole table by this column."},
                "descending": {"type": "boolean", "description": "Published data only: with sort_by, highest first."},
            },
            ("web_server", "inputs"),
            lambda who, a: service.submit(who, a["web_server"], a["inputs"], a.get("preset"), a.get("dry_run", False), a.get("offset"), a.get("limit"), a.get("find"), a.get("sort_by"), a.get("descending"), MAX_TABLE_CHARS),
            read_only=False,
        ),
        Tool(
            "get_job_status", "Where a job stands",
            f"The status of a job. With wait (seconds, at most {service.MAX_WAIT_SECONDS}) the answer is held until the job is done "
            "or the time is up; repeat while done is false. With logs it also holds what the job printed; a long log is read in "
            "several calls, from next_offset.",
            {
                "job_id": _JOB,
                "wait": {"type": "number", "description": f"Seconds to wait for the job to finish, at most {service.MAX_WAIT_SECONDS}."},
                "logs": {"type": "boolean", "description": "Also give what the job printed, in any status."},
                "part": {"type": "string", "description": "One part of a job in several parts, by its id: only its log is given."},
                "tail": {"type": "integer", "description": f"Only the last lines of the log, at most {service.MAX_LOG_LINES}. Not with offset."},
                "offset": {"type": "integer", "description": "The line of the log to start from: the next_offset of the earlier call."},
            },
            ("job_id",), lambda who, a: service.status(who, a["job_id"], a.get("wait"), a.get("logs"), a.get("part"), a.get("tail"), a.get("offset"), MAX_LOG_CHARS),
        ),
        Tool(
            "get_job_results", "The results of a job",
            "The files a job produced with download links, the first lines of each table as the file has them, and the papers to cite. A job in several parts "
            "answers as soon as one part has succeeded.",
            {
                "job_id": _JOB,
                "preview_lines": {"type": "integer", "description": f"Lines of each table to show, at most {service.MAX_PREVIEW_LINES} (default {DEFAULT_PREVIEW_LINES})."},
                "preview_chars": {"type": "integer", "description": f"Characters of table text to show over all files, at most {MAX_PREVIEW_CHARS} (default {DEFAULT_PREVIEW_CHARS})."},
            },
            ("job_id",),
            lambda who, a: service.results(
                who, a["job_id"], a.get("preview_lines", DEFAULT_PREVIEW_LINES), a.get("preview_chars", DEFAULT_PREVIEW_CHARS),
                MAX_LISTED_FILES, MAX_PREVIEW_CHARS,
            ),
        ),
        Tool(
            "get_citations", "The papers to cite",
            "The references to cite, as a list to copy and as BibTeX: for DeepGE itself (no argument), for a web server, or for a job, which adds the papers of the options it used.",
            {"web_server": _WEB_SERVER, "job_id": _JOB}, (), lambda who, a: service.cite(who, a.get("web_server"), a.get("job_id")), full_citations=True,
        ),
    ]


TOOLS = _tools()
TOOLS_BY_NAME = {tool.name: tool for tool in TOOLS}


def rpc_error(code: int, message: str, request_id: Any = None, data: Any = None) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message, **({"data": data} if data is not None else {})}}


def reply(payload: dict[str, Any] | None, status: int = 200, headers: dict[str, str] | None = None) -> Response:
    return json_reply(payload, status, headers=headers)


def _name_header(value: str) -> str:
    """``Mcp-Name`` as the body spells it: a value that is not plain ASCII travels as ``=?base64?...?=``."""
    if value.startswith("=?base64?") and value.endswith("?="):
        try:
            return base64.b64decode(value[len("=?base64?"):-len("?=")], validate=True).decode("utf-8")
        except ValueError:
            return value
    return value


def era_of(request: Request, method: str, params: dict[str, Any]) -> str:
    """How the request opens: ``modern`` (it carries its version in ``_meta``) or ``legacy`` (the handshake of earlier revisions, or a request after it).

    A modern request is held to its headers, which a proxy may have used to route it; ``Refusal`` is raised with ``HeaderMismatch`` when they
    disagree with the body, and with ``UnsupportedProtocolVersion`` when the version is none of ours.
    """
    if method == "initialize":
        return "legacy"
    meta = params.get("_meta") if isinstance(params.get("_meta"), dict) else {}
    asked = meta.get(META + "protocolVersion")
    header = request.headers.get("mcp-protocol-version")
    if asked is None:
        if method == "server/discover":
            return "modern"
        if header in MODERN:
            raise _mismatch("The request names its protocol version in the header but not in _meta.")
        if header is not None and header not in LEGACY:
            raise _unsupported(header)
        return "legacy"
    if not isinstance(asked, str) or header != asked:
        raise _mismatch(f"The MCP-Protocol-Version header ({header!r}) does not match the version in _meta ({asked!r}).")
    if asked not in MODERN:
        raise _unsupported(asked)
    if request.headers.get("mcp-method") != method:
        raise _mismatch("The Mcp-Method header is missing or does not match the method of the request.")
    if method == "tools/call":
        name = request.headers.get("mcp-name")
        if name is None or _name_header(name) != params.get("name"):
            raise _mismatch("The Mcp-Name header is missing or does not match the name of the tool.")
    return "modern"


class Refusal(Exception):
    """A request refused as a whole: the HTTP status and the JSON-RPC error it gets."""

    def __init__(self, status: int, code: int, message: str, data: Any = None):
        super().__init__(message)
        self.status, self.code, self.message, self.data = status, code, message, data


def _mismatch(message: str) -> Refusal:
    return Refusal(400, HEADER_MISMATCH, f"Header mismatch: {message}")


def _unsupported(asked: Any) -> Refusal:
    return Refusal(400, UNSUPPORTED_VERSION, "Unsupported protocol version", {"supported": list(SUPPORTED), "requested": asked})


def server_info() -> dict[str, str]:
    return {"name": "deepge", "title": UI_TITLE, "version": software_version()}


def _cached() -> dict[str, Any]:
    return {"ttlMs": CACHE_SECONDS * 1000, "cacheScope": "private" if AUTH_ENABLED else "public"}


def _bare(payload: dict[str, Any], closed: bool = True) -> dict[str, Any]:
    """The answer without what its closing block repeats: a block of papers keeps no BibTeX and, when a closing block follows, no list to copy and, of each
    paper, only its key, its short name, its DOI and what it is cited for (the closing block holds the references in full).

    ``get_citations`` has both. An answer with no closing block keeps its list.
    """
    block = payload.get("citations")
    if not isinstance(block, dict):
        return payload
    kept = ("key", "cite_as", "doi", "cited_for")
    papers = [{key: value for key, value in paper.items() if key != "bibtex" and (not closed or key in kept)} for paper in block.get("papers", [])]
    shown = {key: value for key, value in {**block, "papers": papers}.items() if not (closed and key == "reference_list")}
    if closed and shown.get("instruction") == citations.INSTRUCTION:
        shown["instruction"] = citations.INSTRUCTION_CLOSED
    return {**payload, "citations": shown}


def _text(payload: dict[str, Any]) -> str:
    return json.dumps(payload, ensure_ascii=False, separators=(",", ":"))


def _length(tool: Tool, payload: dict[str, Any], closing: str | None) -> int:
    """The characters of the answer: its JSON and, when there is one, the closing block."""
    return len(_text(payload if tool.full_citations else _bare(payload, closing is not None))) + len(closing or "")


def _fitted(tool: Tool, payload: dict[str, Any], closing: str | None) -> dict[str, Any]:
    """``payload``, shortened when it is longer than an agent takes in one piece, so that the answer arrives instead of being refused.

    The table text of the last file goes first, a half at a time and in whole lines; a file with no table text left is dropped from the end
    of the list, and the answer says there are more files than are listed. What an answer holds besides its files is never cut. The addresses
    of the files are the part no one can shorten: a file the answer lists carries one, which is as long as the storage makes it.
    """
    files = payload.get("files")
    if not isinstance(files, list) or _length(tool, payload, closing) <= MAX_RESULT_CHARS:
        return payload
    files = [{**item, **({"preview": dict(item["preview"])} if "preview" in item else {})} for item in files]
    more = bool(payload.get("more_files_than_listed"))
    while files and _length(tool, {**payload, "files": files, **({"more_files_than_listed": True} if more else {})}, closing) > MAX_RESULT_CHARS:
        last = next((item for item in reversed(files) if item.get("preview", {}).get("text")), None)
        if last is None:
            files.pop()
            more = True
            continue
        text = last["preview"]["text"]
        kept = text[: len(text) // 2]
        kept = kept[: kept.rfind("\n")] if "\n" in kept else ""
        if kept:
            last["preview"].update(text=kept, lines_shown=kept.count("\n") + 1, truncated=True)
        else:
            del last["preview"]
    return {**payload, "files": files, **({"more_files_than_listed": True} if more else {})}


def tool_result(tool: Tool, payload: dict[str, Any]) -> dict[str, Any]:
    """What a tool answers: the JSON in one block and, when the answer holds results with papers to cite, the instruction and the references in the last."""
    block = payload.get("citations")
    closing = None if tool.full_citations or not isinstance(block, dict) else citations.trailer(block)
    payload = _fitted(tool, payload, closing)
    content = [{"type": "text", "text": _text(payload if tool.full_citations else _bare(payload, closing is not None))}]
    if closing:
        content.append({"type": "text", "text": closing})
    if sum(len(item["text"]) for item in content) > MAX_RESULT_CHARS:
        return failure("answer_too_large", "The answer is longer than this endpoint gives in one piece. Ask for fewer lines of each table (preview_lines or preview_chars).")
    return {"content": content, "isError": False}


def failure(code: str, message: str, **extra: Any) -> dict[str, Any]:
    """A tool that could not do what it was asked: the agent is told in the result, so that it can correct the request and ask again."""
    return {"content": [{"type": "text", "text": _text({"error": {"code": code, "message": message, **extra}})}], "isError": True}


def check_arguments(tool: Tool, arguments: dict[str, Any]) -> str | None:
    """What is wrong with the arguments of a call, in a sentence for the agent, or ``None``."""
    names = ", ".join(tool.properties) or "none"
    unknown = next((key for key in arguments if key not in tool.properties), None)
    if unknown is not None:
        return f"'{tool.name}' has no argument called '{unknown}'. Its arguments are: {names}."
    missing = next((key for key in tool.required if key not in arguments), None)
    if missing is not None:
        return f"'{tool.name}' needs the argument '{missing}'."
    for key, value in arguments.items():
        wanted = tool.properties[key].get("type", "")
        kind = _JSON_TYPES.get(wanted)
        if kind and (not isinstance(value, kind) or (wanted in ("number", "integer") and isinstance(value, bool))):
            return f"The argument '{key}' of '{tool.name}' must be {_ARTICLE.get(wanted, wanted)}."
    return None


async def call_tool(who: Caller, params: dict[str, Any]) -> dict[str, Any]:
    """``tools/call``: the result of the tool, or ``Refusal`` for a call that is no call of any tool."""
    name = params.get("name")
    tool = TOOLS_BY_NAME.get(name) if isinstance(name, str) else None
    if tool is None:
        raise Refusal(200, INVALID_PARAMS, f"Unknown tool: {name}")
    arguments = params.get("arguments")
    if arguments is None:
        arguments = {}
    if not isinstance(arguments, dict):
        raise Refusal(200, INVALID_PARAMS, "The arguments of a tool call are an object.")
    problem = check_arguments(tool, arguments)
    if problem:
        return failure("invalid_arguments", problem)
    try:
        return tool_result(tool, await tool.run(who, arguments))
    except AgentError as error:
        return failure(error.code, error.message, **error.extra)
    except Exception:
        logger.exception("MCP tool %s failed", tool.name)
        return failure("server_error", "Something went wrong on the server. Please try again in a moment.")


async def initialize(who: Caller, params: dict[str, Any]) -> dict[str, Any]:
    """The handshake of the earlier revisions, answered without a session: the version the client asks for when we speak it, else our latest of them."""
    asked = params.get("protocolVersion")
    await service.record(who, "initialize")
    return {
        "protocolVersion": asked if asked in LEGACY else LEGACY[0],
        "capabilities": {"tools": {"listChanged": False}},
        "serverInfo": server_info(),
        "instructions": instructions(who.origin),
    }


async def discover(who: Caller, _params: dict[str, Any]) -> dict[str, Any]:
    await service.record(who, "discover")
    return {
        "supportedVersions": list(SUPPORTED),
        "capabilities": {"tools": {"listChanged": False}},
        "_meta": {META + "serverInfo": server_info()},
        "instructions": instructions(who.origin),
        **_cached(),
    }


async def list_tools(who: Caller, _params: dict[str, Any]) -> dict[str, Any]:
    await service.record(who, "list_tools")
    return {"tools": [tool.definition() for tool in TOOLS], **_cached()}


async def ping(who: Caller, _params: dict[str, Any]) -> dict[str, Any]:
    await service.record(who, "ping")
    return {}


HANDLERS: dict[str, Callable[[Caller, dict[str, Any]], Awaitable[dict[str, Any]]]] = {
    "initialize": initialize,
    "server/discover": discover,
    "tools/list": list_tools,
    "tools/call": call_tool,
    "ping": ping,
}


async def endpoint(request: Request) -> Response:
    """The MCP endpoint: a POST of one JSON-RPC message answers with one JSON object, or ``202`` for a notification."""
    if request.method != "POST":
        return reply(rpc_error(METHOD_NOT_FOUND, "This endpoint takes POST only: it has no stream to open and no session to end."), 405, {"Allow": "POST"})
    origin = request.headers.get("origin")
    if origin is not None and origin.rstrip("/").lower() != origin_of(request).lower():
        return reply(rpc_error(INVALID_REQUEST, "The request comes from another origin than this site."), 403)
    try:
        who = await caller_of(request, "mcp")
    except AgentError as error:
        return reply(rpc_error(INVALID_REQUEST, error.message), error.status, error.headers())

    try:
        message = await read_json(request)
    except AgentError as error:
        return reply(rpc_error(PARSE_ERROR if error.code == "invalid_request" else INVALID_REQUEST, error.message), error.status)
    if not isinstance(message, dict) or message.get("jsonrpc") != "2.0" or not isinstance(message.get("method"), str):
        return reply(rpc_error(INVALID_REQUEST, "The body must be one JSON-RPC 2.0 request or notification."), 400)
    if "id" not in message:
        return reply(None, 202)
    request_id, method = message["id"], message["method"]
    params = message.get("params")
    if params is None:
        params = {}
    if not isinstance(params, dict):
        return reply(rpc_error(INVALID_PARAMS, "The params of a request are an object.", request_id), 400)

    try:
        era = era_of(request, method, params)
        handler = HANDLERS.get(method)
        if handler is None:
            raise Refusal(404, METHOD_NOT_FOUND, f"Method not found: {method}")
        result = await handler(who, params)
    except Refusal as refusal:
        return reply(rpc_error(refusal.code, refusal.message, request_id, refusal.data), refusal.status)
    except Exception:
        logger.exception("MCP request %s failed", method)
        return reply(rpc_error(INTERNAL_ERROR, "Something went wrong on the server. Please try again in a moment.", request_id), 500)
    if era == "modern":
        result = {"resultType": "complete", **result}
    return reply({"jsonrpc": "2.0", "id": request_id, "result": result})

