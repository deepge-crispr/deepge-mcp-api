#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Run the web servers of a DeepGE site from the command line, through the REST interface of the site.

This file needs Python and nothing else. Run it as `python3 deepge.py --help`. The Shell, R and JavaScript versions in the folders
beside this one have the same command line, say the same words and end with the same exit codes.
"""
import http.client
import json
import math
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

DEFAULT_SITE = "https://deepcrispr.info"
HOLD = 25  # seconds a status request asks the site to hold its answer: the most the site takes (the `wait` parameter of its schema)
PAUSE = 5  # seconds to rest when the site answered a status request at once
DEFAULT_LIMIT = 7200  # seconds that `wait` and `run` follow a job
TIMEOUT = 60  # seconds one request may take; a status request that the site holds for up to HOLD seconds fits in it
CLIENT = "deepge-client"

HELP = """deepge: run the web servers of a DeepGE site from the command line.

Usage: deepge <command> [arguments] [options]

Commands:
  servers                            List the web servers and what they do.
  describe <web_server>              Show what a web server takes and the text the website shows about it.
  check <web_server> <inputs.json>   Check a request without submitting it. Nothing is counted.
  submit <web_server> <inputs.json>  Submit a job, or get the table of a web server that shows published data.
  status <job_id>                    Show where a job stands, and with --logs what it printed.
  wait <job_id>                      Follow a job until it is done.
  results <job_id>                   Show the files of a job, the first lines of its tables and the papers to cite.
  cite [<web_server>]                Show the papers to cite (those of DeepGE itself when no web server is given).
  run <web_server> <inputs.json>     Check, submit, wait and show the results in one go.

Options:
  --json        Print the answer of the site as it came, instead of a summary.
  --help, -h    Show this help, or the help of a command: deepge <command> --help

Environment:
  DEEPGE_SITE        The address of the site. Default: https://deepcrispr.info
  DEEPGE_TOKEN       An access token, for a site with sign-in. It goes to the site only, and is never printed or saved.
  DEEPGE_WAIT_LIMIT  Seconds that "wait" and "run" follow a job before they stop. Default: 7200 (2 hours).

A command that shows results ends with the papers to cite. List them exactly as written.

Exit codes:
  0  done
  2  the command line is wrong
  3  the site refused the request as wrong or too large; nothing was submitted
  4  the site asked for a wait: a limit, or several large files at once; wait as long as the message says, then try again
  5  the job failed
  6  the site could not be reached, or answered something else
  7  signing in is needed
"""

INPUTS_FILE = """<inputs.json> holds the inputs of the web server as a JSON object, for example {"<input>": "<value>"}: "describe" lists the inputs and
gives ready examples. It may instead hold a whole request, {"inputs": {...}, "preset": "name"}, where "preset" is optional. Do not put "dry_run"
in the file."""

FILE_OPTION = """--file INPUT=PATH sends the file PATH as the value of the file input INPUT, as a part of the request, up to the size the site takes.
Give it once for each file input. Without it, the value of a file input in <inputs.json> is what the file holds: its text, never its name
or its path. A request sent as JSON is held to a smaller size, so a large file goes with --file."""

TABLE_OPTIONS = """A web server that shows published data answers at once with the table its search shows, and no job is run. --find TEXT keeps the rows
that hold TEXT, --sort-by COLUMN puts every row the search found in order of that column before any rows are taken (--descending: from
the highest), --offset N starts at row N (counted from 0) and --limit N gives at most N rows (100 unless asked, at most 10000). The
answer says which rows it holds and the --offset to ask again with."""

COMMANDS = {
    "servers": {
        "usage": "deepge servers [--json]",
        "options": ["--json"],
        "min": 0, "max": 0,
        "help": """List the web servers of the site: the id to use in the other commands, whether a program can run the web server, and what it
does.

With --json, print the answer of the site as it came.""",
    },
    "describe": {
        "usage": "deepge describe <web_server> [--json]",
        "options": ["--json"],
        "min": 1, "max": 1,
        "help": """Show what a web server takes and gives, as the site describes them: its inputs and their options, its presets,
ready examples and the text the website shows about it.
The answer is JSON, printed as the site sent it. --json prints the same.""",
    },
    "check": {
        "usage": "deepge check <web_server> <inputs.json> [--file INPUT=PATH] [--json]",
        "options": ["--json", "--file"],
        "min": 2, "max": 2,
        "help": """Check a request without submitting it. It says that the request is valid, or lists every input to correct. Nothing is submitted
and nothing is counted.

""" + INPUTS_FILE + """

""" + FILE_OPTION + """

With --json, print the answer of the site as it came.""",
    },
    "submit": {
        "usage": "deepge submit <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--json]",
        "options": ["--json", "--file", "--offset", "--limit", "--find", "--sort-by", "--descending"],
        "min": 2, "max": 2,
        "help": """Submit a job and print its job_id. A request that is wrong is refused with every input to correct, and costs nothing. Follow
the job with "wait" or "status".

""" + INPUTS_FILE + """

""" + FILE_OPTION + """

""" + TABLE_OPTIONS + """

With --json, print the answer of the site as it came.""",
    },
    "status": {
        "usage": "deepge status <job_id> [--wait SECONDS] [--logs] [--part ID] [--tail N] [--offset N] [--json]",
        "options": ["--json", "--wait", "--logs", "--part", "--tail", "--offset"],
        "min": 1, "max": 1,
        "help": """Show where a job stands, once. With --wait, the site holds its answer for up to SECONDS while the job is not done. The exit
code is 5 when the job failed. A job_id may also be the id of an example of a web server, which "describe" lists under sample_outputs.

--logs also shows what the job printed, in any status: a job that is still running shows the lines so far. --tail N shows only the last N
lines, --offset N starts at line N (counted from 0), and --part ID shows the log of one part of a job in several parts. A log that is not
shown whole says the --offset to ask again with. Any of the three shows the log, with or without --logs; --tail and --offset do not go
together.

With --json, print the answer of the site as it came.""",
    },
    "wait": {
        "usage": "deepge wait <job_id> [--json]",
        "options": ["--json"],
        "min": 1, "max": 1,
        "help": """Follow a job until it is done, printing its status each time it changes. The exit code is 5 when the job failed, and 6 when it
did not end within DEEPGE_WAIT_LIMIT seconds (the job keeps running; follow it again).

With --json, print the answer of the site as it came, each time the status changes.""",
    },
    "results": {
        "usage": "deepge results <job_id> [--download DIR] [--force] [--json]",
        "options": ["--json", "--download", "--force"],
        "min": 1, "max": 1,
        "help": """Show the files of a job, the first lines of its tables and the papers to cite. With --download, write every file to DIR (made if
it is not there) under its own name. A file that is already there is not replaced unless --force is given. The papers to cite come
last: list them exactly as written.

With --json, print the answer of the site as it came; the papers to cite are in it.""",
    },
    "cite": {
        "usage": "deepge cite [<web_server> | --job <job_id>] [--json]",
        "options": ["--json", "--job"],
        "min": 0, "max": 1,
        "help": """Show the papers to cite: those of DeepGE itself, of a web server, or of a job (the papers of its web server and those that the
options of the job add). List them exactly as written.

With --json, print the answer of the site as it came.""",
    },
    "run": {
        "usage": "deepge run <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--download DIR] [--force] [--json]",
        "options": ["--json", "--download", "--force", "--file", "--offset", "--limit", "--find", "--sort-by", "--descending"],
        "min": 2, "max": 2,
        "help": """Check the request, submit it, wait for the job and show the results, ending with the papers to cite. It stops at the first step
that fails, with the exit code of that step.

""" + INPUTS_FILE + """

""" + FILE_OPTION + """

""" + TABLE_OPTIONS + """ Such a web server has no job to follow: the table is shown at once and "run" ends there.

With --json, the steps are told on stderr and the results are printed as the site sent them.""",
    },
}
VALUE_OPTIONS = ("--wait", "--download", "--job", "--file", "--offset", "--limit", "--find", "--sort-by", "--part", "--tail")
ALL_OPTIONS = ("--json", "--force", "--logs", "--descending") + VALUE_OPTIONS
REPEATED_OPTIONS = ("--file",)

VALID = "The request is valid. Nothing was submitted and nothing was counted."


class Stop(Exception):
    """End the program with an exit code, after what was to be said has been said."""

    def __init__(self, code):
        super().__init__(code)
        self.code = code


def say(text, stream=None):
    stream = stream or sys.stdout
    stream.buffer.write(text.encode("utf-8", "replace"))
    stream.buffer.flush()


def say_raw(data, stream=None):
    stream = stream or sys.stdout
    stream.buffer.write(data + b"\n")
    stream.buffer.flush()


def die(code, message):
    say(message + "\n", sys.stderr)
    raise Stop(code)


def not_the_api(settings, status):
    die(6, "The answer of %s is not what the DeepGE API gives (HTTP %d)." % (settings.site, status))


# ---------------------------------------------------------------------------------------------------------------------------------
# The command line


def parse_command_line(argv):
    """The command, its arguments and its options; the help of the program or of the command is shown here, a wrong line ends here."""
    if not argv:
        die(2, 'No command given. Run "deepge --help" to see the commands.')
    if argv[0] in ("--help", "-h", "help"):
        say(HELP)
        raise Stop(0)
    command = argv[0]
    if command not in COMMANDS:
        die(2, "Unknown command '%s'. Run \"deepge --help\" to see the commands." % command)
    spec, rest = COMMANDS[command], argv[1:]
    if "--help" in rest or "-h" in rest:
        say("Usage: %s\n\n%s\n" % (spec["usage"], spec["help"]))
        raise Stop(0)
    arguments, options, i = [], {}, 0
    while i < len(rest):
        token = rest[i]
        i += 1
        if len(token) > 1 and token.startswith("-"):
            name, equals, value = token.partition("=") if token.startswith("--") else (token, "", "")
            if name not in ALL_OPTIONS:
                die(2, "Unknown option '%s'. Run \"deepge %s --help\" to see the options." % (token, command))
            if name not in spec["options"]:
                die(2, "'deepge %s' does not take %s." % (command, name))
            if name in VALUE_OPTIONS:
                if not equals:
                    if i >= len(rest) or (len(rest[i]) > 1 and rest[i].startswith("-")):
                        die(2, "%s needs a value." % name)
                    value, i = rest[i], i + 1
                if value == "":
                    die(2, "%s needs a value." % name)
                if name in REPEATED_OPTIONS:
                    options.setdefault(name, []).append(value)
                else:
                    options[name] = value
            else:
                if equals:
                    die(2, "%s takes no value." % name)
                options[name] = True
        else:
            arguments.append(token)
    if "--force" in options and "--download" not in options:
        die(2, "--force goes with --download.")
    if "--wait" in options and not re.fullmatch(r"[0-9]+(\.[0-9]+)?", options["--wait"]):
        die(2, "--wait takes a number of seconds.")
    if command == "cite" and "--job" in options and arguments:
        die(2, "Give a web server or --job, not both.")
    for name in ("--offset", "--limit", "--tail"):
        if name in options and not re.fullmatch(r"[0-9]+", options[name]):
            die(2, "%s takes a whole number." % name)
    if "--tail" in options and "--offset" in options:
        die(2, "Give --tail or --offset, not both.")
    if "--descending" in options and "--sort-by" not in options:
        die(2, "--descending goes with --sort-by.")
    named = []
    for given in options.get("--file", []):
        name, equals, path = given.partition("=")
        if not (re.fullmatch(r"[A-Za-z0-9_]+", name) and equals and path):
            die(2, "--file takes INPUT=PATH: the name of the input that takes a file, and the file to send for it.")
        if name in named:
            die(2, "--file names the input '%s' more than once." % name)
        named.append(name)
    if len(arguments) < spec["min"]:
        die(2, "Missing argument. Usage: %s" % spec["usage"])
    if len(arguments) > spec["max"]:
        die(2, "Too many arguments. Usage: %s" % spec["usage"])
    return command, arguments, options


# ---------------------------------------------------------------------------------------------------------------------------------
# The site and the requests to it


class Settings:
    """Where the site is and who asks, from the environment; what is wrong with it ends the program."""

    def __init__(self, options):
        self.json = "--json" in options
        site = ((os.environ.get("DEEPGE_SITE") or "").strip() or DEFAULT_SITE).rstrip("/")
        found = re.fullmatch(r"(https?)://([^/?#]+)((?:/[^?#]*)?)", site)
        if not found or "@" in found.group(2):
            die(2, "DEEPGE_SITE must be an address that starts with http:// or https://, such as https://deepcrispr.info, and holds no user name or password.")
        self.site = site
        token = os.environ.get("DEEPGE_TOKEN") or ""
        if "\n" in token or "\r" in token:
            die(2, "DEEPGE_TOKEN must be one line of text.")
        host = re.match(r"\[[^\]]*\]|[^:]*", found.group(2)).group(0).lower()
        on_this_computer = host in ("localhost", "[::1]") or re.fullmatch(r"127(\.[0-9]{1,3}){3}", host) is not None
        if token and found.group(1) != "https" and not on_this_computer:
            die(2, "DEEPGE_TOKEN is not sent over an unencrypted connection to another computer. Use an address that starts with https:// as DEEPGE_SITE.")
        self.token = token
        limit = os.environ.get("DEEPGE_WAIT_LIMIT") or ""
        if limit and not re.fullmatch(r"[1-9][0-9]*", limit):
            die(2, "DEEPGE_WAIT_LIMIT takes a whole number of seconds, greater than zero.")
        self.limit = int(limit) if limit else DEFAULT_LIMIT


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """A redirect is not followed: it would carry the request, and the token with it, to another address."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect)


def fetch(settings, method, url, body=None, token=None, content_type="application/json"):
    """One request. The answer is (status, bytes); a site that cannot be reached ends the program."""
    headers = {"Accept": "application/json", "User-Agent": CLIENT}
    if token:
        headers["Authorization"] = "Bearer " + token
    if body is not None:
        headers["Content-Type"] = content_type
    request = urllib.request.Request(url, data=body, method=method, headers=headers)
    try:
        try:
            with OPENER.open(request, timeout=TIMEOUT) as answer:
                return answer.status, answer.read()
        except urllib.error.HTTPError as error:
            with error:
                return error.code, error.read()
    except (OSError, http.client.HTTPException, ValueError):
        die(6, "Could not reach %s. Check the address and your internet connection." % settings.site)


def strict(_name):
    raise ValueError("not JSON")  # NaN and Infinity are not JSON


def as_object(data):
    """The JSON object in the bytes, or None when they are anything else."""
    try:
        value = json.loads(data.decode("utf-8"), parse_constant=strict)
    except ValueError:
        return None
    return value if isinstance(value, dict) else None


def text_of(value):
    return value if isinstance(value, str) else ""


def whole_number(value):
    """A number of an answer as the digits of a whole number, or None."""
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        return None
    return str(int(value))


def refuse(settings, status, answer, data):
    """Say why the site did not take a request, in the words of the site where it has some, and end with the exit code of that kind of refusal."""
    error = answer.get("error") if answer else None
    error = error if isinstance(error, dict) else {}
    message, code = text_of(error.get("message")), error.get("code")
    if settings.json and answer is not None:
        say_raw(data)
    if 300 <= status < 400:
        die(6, "The site answered HTTP %d and sent the request on to another address. Set DEEPGE_SITE to the address the site is published at." % status)
    if status == 401:
        lines = [message] if message else []
        if settings.token:
            lines.append("The token in DEEPGE_TOKEN was not accepted by %s. Set it to a current access token." % settings.site)
        else:
            lines.append("Set DEEPGE_TOKEN to an access token for %s." % settings.site)
        die(7, "\n".join(lines))
    if status == 429 or (status == 503 and whole_number(error.get("retry_after_seconds"))):
        wait = whole_number(error.get("retry_after_seconds"))
        advice = "Wait %s seconds." % wait if wait else "Wait before trying again."
        die(4, (message or "A limit refused the request.") + "\n" + advice + " This program does not retry by itself.")
    if status in (400, 413) and message:
        die(3, message)
    if status == 422 and code == "invalid_inputs":
        lines = [message] if message else []
        problems = error.get("problems")
        for problem in problems if isinstance(problems, list) else []:
            if not isinstance(problem, dict):
                continue
            lines.append("  %s: %s" % (text_of(problem.get("input")), text_of(problem.get("message"))))
            options = problem.get("options")
            if isinstance(options, list) and options:
                shown = [text_of(item) for item in options]
                total = whole_number(problem.get("options_total"))
                more = int(total) - len(shown) if total else 0
                lines.append("    Options: %s%s" % (", ".join(shown), " and %d more" % more if more > 0 else ""))
        die(3, "\n".join(lines))
    if status == 409 and code == "results_not_ready" and error.get("job_status") == "failed":
        die(5, message or "This job has no results because it failed.")
    die(6, "The site answered HTTP %d: %s" % (status, message) if message else "The site answered HTTP %d." % status)


def call(settings, method, path, body=None, expect=(200,), content_type="application/json"):
    """One request to the REST interface. The answer is (object, bytes); a refusal ends the program with its exit code."""
    status, data = fetch(settings, method, settings.site + "/api/v1/" + path, body, settings.token, content_type)
    answer = as_object(data)
    if 200 <= status < 300:
        if answer is None or status not in expect:
            not_the_api(settings, status)
        return answer, data
    refuse(settings, status, answer, data)


def segment(value):
    return urllib.parse.quote(value, safe="")


def job_path(job_id, tail=""):
    return "jobs/" + segment(job_id) + tail


# ---------------------------------------------------------------------------------------------------------------------------------
# The request: the text of the file goes into the body as it is, so that a number is sent as it was written


def read_request(path):
    """The text of the file and whether it holds a whole request (with "inputs") rather than the inputs alone."""
    try:
        with open(path, "rb") as handle:
            text = handle.read().decode("utf-8")
    except UnicodeDecodeError:
        die(2, "The file %s does not hold valid JSON." % path)
    except OSError:
        die(2, "The file %s cannot be read." % path)
    if text.startswith("\ufeff"):
        text = text[1:]
    try:
        value = json.loads(text, parse_constant=strict)
    except ValueError:
        die(2, "The file %s does not hold valid JSON." % path)
    if not isinstance(value, dict):
        die(2, "The file %s must hold a JSON object: the inputs of the web server, or a whole request with \"inputs\" and optionally \"preset\"." % path)
    if "dry_run" in value:
        die(2, "The file %s has a \"dry_run\" entry. Remove it: \"check\" never submits, and \"submit\" always does." % path)
    return text.rstrip(), isinstance(value.get("inputs"), dict) and set(value) <= {"inputs", "preset"}


def read_files(options):
    """The files to send as parts of the request, as (input, name, bytes), each read whole; one that cannot be read ends the program."""
    files = []
    for spec in options.get("--file", []):
        name, _, path = spec.partition("=")
        try:
            with open(path, "rb") as handle:
                files.append((name, os.path.basename(path), handle.read()))
        except OSError:
            die(2, "The file %s cannot be read." % path)
    return files


def rows_asked(options):
    """The fields of a request that choose the rows of a table, as pieces of JSON text."""
    pieces = []
    for option, field in (("--offset", "offset"), ("--limit", "limit")):
        if option in options:
            pieces.append('"%s":%d' % (field, int(options[option])))
    if "--find" in options:
        pieces.append('"find":' + json.dumps(options["--find"], ensure_ascii=False))
    if "--sort-by" in options:
        pieces.append('"sort_by":' + json.dumps(options["--sort-by"], ensure_ascii=False))
    if "--descending" in options:
        pieces.append('"descending":true')
    return pieces


def request_of(path, options):
    """What is sent for a request: the text of its file, the rows asked for and the files to send."""
    text, whole = read_request(path)
    return {"text": text, "whole": whole, "rows": rows_asked(options), "files": read_files(options)}


def request_content(request, dry_run):
    """The body of a request and its content type: JSON, or a multipart body when there are files to send."""
    pieces = request["rows"] + (['"dry_run":true'] if dry_run else [])
    text = request["text"]
    if request["whole"]:
        text = text[:-1].rstrip() + "," + ",".join(pieces) + "}" if pieces else text
    else:
        text = '{"inputs":' + text + ("," + ",".join(pieces) if pieces else "") + "}"
    body = text.encode("utf-8")
    if not request["files"]:
        return body, "application/json"
    boundary = "deepge-" + os.urandom(12).hex()
    chunks = [("--%s\r\nContent-Disposition: form-data; name=\"request\"\r\nContent-Type: application/json\r\n\r\n" % boundary).encode(), body, b"\r\n"]
    for name, filename, data in request["files"]:
        filename = re.sub(r'[\r\n"]', "_", filename)
        chunks += [("--%s\r\nContent-Disposition: form-data; name=\"%s\"; filename=\"%s\"\r\nContent-Type: application/octet-stream\r\n\r\n" % (boundary, name, filename)).encode("utf-8"), data, b"\r\n"]
    chunks.append(("--%s--\r\n" % boundary).encode())
    return b"".join(chunks), "multipart/form-data; boundary=" + boundary


def check_request(settings, server, request):
    """A dry run of the request: its answer when it is valid; a request that is not valid ends the program with 3 and every input to correct."""
    body, content_type = request_content(request, True)
    answer, data = call(settings, "POST", "workflows/" + segment(server) + "/jobs", body, content_type=content_type)
    if answer.get("valid") is not True or answer.get("dry_run") is not True:
        not_the_api(settings, 200)
    return answer, data


def submit_request(settings, server, request):
    """The answer to a submission: a job that was submitted (with its job_id), or the table of a web server that shows published data."""
    body, content_type = request_content(request, False)
    answer, data = call(settings, "POST", "workflows/" + segment(server) + "/jobs", body, expect=(200, 202), content_type=content_type)
    if not text_of(answer.get("job_id")) and not (answer.get("answered_at_once") is True and isinstance(answer.get("table"), dict)):
        not_the_api(settings, 202)
    return answer, data


# ---------------------------------------------------------------------------------------------------------------------------------
# What is said about the answers


# The line before the sentence for the Methods section of a paper, which the site gives with the papers to cite.
METHODS_LEAD = "A sentence for the Methods section of a paper, where each number is a reference's place in the list below:"


def papers_to_cite(settings, citations):
    """The last words of an answer with results: the sentence for the Methods section of a paper, when the site gives one with the references, and then the
    papers to cite, as the site wrote them, byte for byte, as the last lines."""
    citations = citations if isinstance(citations, dict) else {}
    reference_list = citations.get("reference_list")
    head = "The results were produced with DeepGE (%s)." % settings.site
    if isinstance(reference_list, str) and reference_list != "":
        sentence = citations.get("methods_sentence")
        if isinstance(sentence, str) and sentence != "":
            say(METHODS_LEAD + "\n\n" + sentence + "\n\n")
        say(head + " Please list these references exactly as written:\n\n")
        say(reference_list + "\n")
        return
    sections = citations.get("sections") if isinstance(citations.get("sections"), list) else []
    texts = [item["text"] for item in sections if isinstance(item, dict) and isinstance(item.get("text"), str) and item["text"] != ""]
    say(head + "\n" + ("\n" + "\n\n".join(texts) + "\n" if texts else ""))


def parts_of(answer, with_notes):
    parts = answer.get("parts")
    lines = []
    for part in parts if isinstance(parts, list) else []:
        if isinstance(part, dict):
            line = "  %s: %s" % (text_of(part.get("title")), text_of(part.get("status")))
            lines.append(line + (" (%s)" % part["note"] if with_notes and text_of(part.get("note")) else ""))
    return "Parts:\n" + "".join(line + "\n" for line in lines) if lines else ""


def title_of(answer):
    name = text_of(answer.get("web_server"))
    return "Job %s%s: %s\n" % (text_of(answer.get("job_id")), " (%s)" % name if name else "", text_of(answer.get("status")))


def last_messages(answer):
    tail = text_of(answer.get("log_tail"))
    return "Last messages of the job:\n" + "".join("  %s\n" % line for line in tail.split("\n")) if tail else ""


# What a job is said to be doing, by its status. These are the program's own words: the site's messages are written for an AI agent.
STATUS_WORDS = {
    "pending": "The job is waiting its turn and starts by itself.",
    "submitted": "The job is waiting its turn and starts by itself.",
    "creating": "The job is starting while the model loads.",
    "running": "The job is running.",
    "restarting": "The job is running.",
    "succeeded": "The job finished and its results are ready.",
    "failed": "The job failed.",
}


def words_of(answer):
    status = text_of(answer.get("status"))
    return STATUS_WORDS.get(status, "The job is waiting to start.") if status else ""


def status_text(answer):
    text = title_of(answer)
    for part in (words_of(answer), text_of(answer.get("note"))):
        text += part + "\n" if part else ""
    if answer.get("results_ready") is True and text_of(answer.get("results_deleted_after")):
        text += "Results are kept until %s.\n" % answer["results_deleted_after"]
    return text + parts_of(answer, False) + last_messages(answer)


def results_text(answer, files):
    text = title_of(answer)
    if answer.get("complete") is False:
        text += "Not every part of the job has succeeded: these are the results of the parts that have.\n"
    if text_of(answer.get("results_deleted_after")):
        text += "Results are kept until %s.\n" % answer["results_deleted_after"]
    links = answer.get("links")
    if isinstance(links, dict) and text_of(links.get("web")):
        text += "Web page: %s\n" % links["web"]
    if text_of(answer.get("note")):
        text += answer["note"] + "\n"
    text += parts_of(answer, True)
    if files:
        text += "\nFiles:\n"
        for item in files:
            size = whole_number(item.get("size_bytes"))
            text += "  %s (%s%s)\n" % (text_of(item.get("name")), text_of(item.get("kind")), ", %s bytes" % size if size is not None else "")
        if answer.get("more_files_than_listed") is True:
            text += "The job left more files than are listed here.\n"
    for item in files:
        preview = item.get("preview")
        if isinstance(preview, dict) and text_of(preview.get("text")) != "":
            text += "\n%s, first lines:\n" % text_of(item.get("name"))
            text += "".join("  %s\n" % line for line in preview["text"].split("\n"))
            if preview.get("truncated") is True:
                text += "  The table goes on.\n"
    return text


def table_cell(value):
    """A value of a table as one cell of a line of text."""
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(int(value)) if float(value).is_integer() and abs(value) < 1e15 else repr(value)
    return re.sub(r"[\t\r\n]+", " ", str(value))


def table_text(answer):
    """The table of a web server that shows published data: which rows it holds, the sentence the page says of the search, then the rows."""
    table = answer.get("table") if isinstance(answer.get("table"), dict) else {}
    rows = [row for row in table.get("rows") if isinstance(row, list)] if isinstance(table.get("rows"), list) else []
    offset, next_offset = whole_number(table.get("offset")), whole_number(table.get("next_offset"))
    total = whole_number(table.get("matching_rows", table.get("total_rows")))
    text = ""
    if rows and offset is not None and next_offset is not None and total is not None:
        text += "Rows %d to %d of %s.\n" % (int(offset) + 1, int(next_offset), total)
    if table.get("more") is True and next_offset is not None:
        text += "The table goes on: ask again with --offset %s for the next rows.\n" % next_offset
    if text_of(answer.get("note")):
        text += answer["note"] + "\n"
    columns = table.get("columns") if isinstance(table.get("columns"), list) else []
    if columns:
        text += "\n" + "\t".join(table_cell(column) for column in columns) + "\n"
    return text + "".join("\t".join(table_cell(value) for value in row) + "\n" for row in rows)


def logs_text(answer):
    """What a job printed, as the status answer holds it: one log for a job, one for each part of a job in several parts."""
    text = ""
    for entry in answer.get("logs") if isinstance(answer.get("logs"), list) else []:
        if not isinstance(entry, dict):
            continue
        part = text_of(entry.get("part"))
        whose = "%s (%s)" % (text_of(entry.get("title")) or part, text_of(entry.get("status"))) if part else "the job"
        offset, shown, total = whole_number(entry.get("offset")), whole_number(entry.get("lines_shown")), whole_number(entry.get("total_lines"))
        if offset is not None and shown is not None and total is not None and int(shown) > 0:
            where = ", lines %d to %d of %s" % (int(offset) + 1, int(offset) + int(shown), total)
        else:
            where = ", no lines yet" if total in (None, "0") else ""
        text += "\nLog of %s%s:\n" % (whose, where)
        lines = text_of(entry.get("text")).rstrip("\n")
        text += lines + "\n" if lines else ""
        next_offset = whole_number(entry.get("next_offset"))
        if entry.get("more") is True and next_offset is not None:
            text += "The log goes on: ask again with %s--offset %s.\n" % ("--part %s " % part if part else "", next_offset)
    return text


def saved_text(saved, folder):
    return "Saved %d file%s to %s:\n" % (len(saved), "" if len(saved) == 1 else "s", folder) + "".join("  %s\n" % path for path in saved)


# ---------------------------------------------------------------------------------------------------------------------------------
# Writing the files of a job to a folder


def has_control(text):
    return any(ord(c) < 32 or ord(c) == 127 for c in text)


def printable(text):
    """A text for a message, with a control character shown as ? so that it cannot act on the screen."""
    return "".join("?" if ord(c) < 32 or ord(c) == 127 else c for c in text)


def valid_name(name):
    return isinstance(name, str) and name not in ("", ".", "..") and "/" not in name and "\\" not in name and not has_control(name)


def download(settings, files, folder, force):
    """Write every file of a job to `folder` under its own name; each file is written whole or not at all.

    Everything is checked before anything is written. The answer is the paths written and, when the writing stopped, (exit code, message).
    """
    names = [item.get("name") for item in files]
    for index, name in enumerate(names):
        if not valid_name(name):
            return [], (6, "The site gave a file name that cannot be written safely: %s. Nothing was written." % printable(text_of(name)))
        if name in names[:index]:
            return [], (6, "The site listed the file name %s more than once. Nothing was written." % name)
    targets = [folder.rstrip("/") + "/" + name for name in names]
    found = [path for path in targets if os.path.lexists(path)] if not force else []
    if found:
        return [], (2, "".join("%s already exists.\n" % path for path in found) + "Nothing was written. Use --force to replace existing files, or choose another folder.")
    try:
        os.makedirs(folder, exist_ok=True)
    except OSError:
        return [], (2, "The folder %s cannot be created." % folder)
    saved = []
    for item, name, target in zip(files, names, targets):
        url = item.get("url")
        if isinstance(url, str) and url.startswith("/"):
            url = settings.site + url
        if not (isinstance(url, str) and re.match(r"https?://", url) and not has_control(url)):
            return saved, (6, "The file %s has no address to download it from." % name)
        part = folder.rstrip("/") + "/." + name + ".part"
        size, status = item.get("size_bytes"), None
        whole_size = int(size) if isinstance(size, (int, float)) and not isinstance(size, bool) and math.isfinite(size) and size == int(size) else None
        try:
            with OPENER.open(urllib.request.Request(url, headers={"User-Agent": CLIENT}), timeout=TIMEOUT) as answer, open(part, "wb") as handle:
                status, written = answer.status, 0
                for chunk in iter(lambda: answer.read(65536), b""):
                    handle.write(chunk)
                    written += len(chunk)
            if status != 200 or (whole_size is not None and written != whole_size):
                raise OSError("incomplete")
            os.replace(part, target)
        except urllib.error.HTTPError as error:
            status = error.code
            error.close()
        except (OSError, http.client.HTTPException, ValueError):
            pass
        else:
            saved.append(target)
            continue
        try:
            os.remove(part)
        except OSError:
            pass
        return saved, (6, "The file %s could not be downloaded%s." % (name, " (HTTP %d)" % status if status and status != 200 else ""))
    return saved, None


# ---------------------------------------------------------------------------------------------------------------------------------
# The commands


def command_servers(settings, arguments, options):
    answer, data = call(settings, "GET", "workflows")
    if settings.json:
        say_raw(data)
        return 0
    servers = answer.get("web_servers")
    if not isinstance(servers, list):
        not_the_api(settings, 200)
    rows = [(text_of(s.get("id")), "yes" if s.get("submittable") is True else "no", text_of(s.get("tagline"))) for s in servers if isinstance(s, dict)]
    width = max([len("Web server")] + [len(row[0]) for row in rows]) + 2
    say("Web server".ljust(width) + "Can be run".ljust(12) + "What it does\n")
    for name, runnable, tagline in rows:
        say(name.ljust(width) + runnable.ljust(12) + tagline + "\n")
    return 0


def command_describe(settings, arguments, options):
    answer, data = call(settings, "GET", "workflows/" + segment(arguments[0]))
    say_raw(data)
    return 0


def command_check(settings, arguments, options):
    answer, data = check_request(settings, arguments[0], request_of(arguments[1], options))
    if settings.json:
        say_raw(data)
    else:
        say(VALID + "\n")
    return 0


def tell_submitted(settings, answer, data, stream):
    if settings.json:
        say_raw(data, stream)
    else:
        links = answer.get("links")
        page = text_of(links.get("web")) if isinstance(links, dict) else ""
        say("job_id: %s\n%s" % (answer["job_id"], "The job was submitted and its page is %s\n" % page if page else ""), stream)


def tell_table(settings, answer, data):
    """The answer of a web server that shows published data: the table, and last of all the papers to cite."""
    if settings.json:
        say_raw(data)
    else:
        say(table_text(answer) + "\n")
        papers_to_cite(settings, answer.get("citations"))


def command_submit(settings, arguments, options):
    answer, data = submit_request(settings, arguments[0], request_of(arguments[1], options))
    if answer.get("answered_at_once") is True:
        tell_table(settings, answer, data)
    else:
        tell_submitted(settings, answer, data, sys.stdout)
    return 0


def status_query(options):
    """The query of a status request: how long to hold the answer, and which part of the log to give."""
    pieces = ["wait=" + options["--wait"]] if "--wait" in options else []
    pieces += ["logs=true"] if "--logs" in options else []
    pieces += ["%s=%s" % (field, segment(options[option])) for option, field in (("--part", "part"), ("--tail", "tail"), ("--offset", "offset")) if option in options]
    return "?" + "&".join(pieces) if pieces else ""


def command_status(settings, arguments, options):
    answer, data = call(settings, "GET", job_path(arguments[0], status_query(options)))
    if settings.json:
        say_raw(data)
    else:
        say(status_text(answer) + logs_text(answer))
    return 5 if answer.get("status") == "failed" else 0


def follow(settings, job_id, stream):
    """Follow a job until it is done, telling its status each time it changes. A job that failed ends the program with 5, one that goes on too long with 6."""
    started, last = time.monotonic(), None
    while True:
        remaining = settings.limit - (time.monotonic() - started)
        if remaining <= 0:
            die(6, "The job did not end within %d seconds. It keeps running on the site. Follow it again with \"wait\"." % settings.limit)
        asked = time.monotonic()
        answer, data = call(settings, "GET", job_path(job_id, "?wait=%d" % min(HOLD, math.ceil(remaining))))
        status = text_of(answer.get("status"))
        if status != last:
            if settings.json:
                say_raw(data, stream)
            else:
                words = words_of(answer)
                say("%s: %s\n" % (status, words) if words else "%s\n" % status, stream)
            last = status
        if answer.get("done") is True:
            if status == "failed":
                if not settings.json:
                    say(last_messages(answer), stream)
                raise Stop(5)
            return
        if time.monotonic() - asked < 1:
            time.sleep(max(0, min(PAUSE, settings.limit - (time.monotonic() - started))))


def command_wait(settings, arguments, options):
    follow(settings, arguments[0], sys.stdout)
    return 0


def show_results(settings, job_id, options):
    """The results of a job: what the site lists, the files written when asked, and last of all the papers to cite."""
    answer, data = call(settings, "GET", job_path(job_id, "/results"))
    files = [item for item in answer.get("files") if isinstance(item, dict)] if isinstance(answer.get("files"), list) else []
    folder = options.get("--download")
    saved, failure = download(settings, files, folder, "--force" in options) if folder else ([], None)
    if settings.json:
        say_raw(data)
        say(saved_text(saved, folder) if saved else "", sys.stderr)
    else:
        say(results_text(answer, files) + ("\n" + saved_text(saved, folder) if saved else "") + "\n")
        papers_to_cite(settings, answer.get("citations"))
    if failure:
        die(failure[0], failure[1])


def command_results(settings, arguments, options):
    show_results(settings, arguments[0], options)
    return 0


def command_cite(settings, arguments, options):
    if "--job" in options:
        answer, data = call(settings, "GET", job_path(options["--job"], "/citations"))
        block = answer
    elif arguments:
        answer, data = call(settings, "GET", "workflows/" + segment(arguments[0]) + "/citations")
        block = answer
    else:
        answer, data = call(settings, "GET", "")
        block = answer.get("citations")
    if settings.json:
        say_raw(data)
    else:
        papers_to_cite(settings, block)
    return 0


def command_run(settings, arguments, options):
    server, request = arguments[0], request_of(arguments[1], options)
    stream = sys.stderr if settings.json else sys.stdout
    check_request(settings, server, request)
    say(VALID + "\n", stream)
    answer, data = submit_request(settings, server, request)
    if answer.get("answered_at_once") is True:
        tell_table(settings, answer, data)
        return 0
    tell_submitted(settings, answer, data, stream)
    follow(settings, answer["job_id"], stream)
    show_results(settings, answer["job_id"], options)
    return 0


HANDLERS = {
    "servers": command_servers, "describe": command_describe, "check": command_check, "submit": command_submit, "status": command_status,
    "wait": command_wait, "results": command_results, "cite": command_cite, "run": command_run,
}


def main(argv):
    try:
        command, arguments, options = parse_command_line(argv)
        return HANDLERS[command](Settings(options), arguments, options)
    except Stop as stop:
        return stop.code
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
