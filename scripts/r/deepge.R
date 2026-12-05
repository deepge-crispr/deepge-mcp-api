#!/usr/bin/env Rscript
# SPDX-License-Identifier: Apache-2.0
# Run the web servers of a DeepGE site from the command line, through the REST interface of the site.
#
# This file needs R with the packages httr2 and jsonlite. Run it as `Rscript deepge.R --help`. The Python, shell and JavaScript versions in
# the folders beside this one have the same command line, say the same words and end with the same exit codes.
#
# The functions can be used from R as well: after source("deepge.R"), deepge_main(c("servers")) does what `Rscript deepge.R servers` does and
# returns the exit code instead of ending R.

DEFAULT_SITE <- "https://deepcrispr.info"
HOLD <- 25 # seconds a status request asks the site to hold its answer: the most the site takes (the `wait` parameter of its schema)
PAUSE <- 5 # seconds to rest when the site answered a status request at once
DEFAULT_LIMIT <- 7200 # seconds that `wait` and `run` follow a job
TIMEOUT <- 60 # seconds one request may take; a status request that the site holds for up to HOLD seconds fits in it
CLIENT <- "deepge-client"

HELP <- "deepge: run the web servers of a DeepGE site from the command line.

Usage: deepge <command> [arguments] [options]

Commands:
  servers                            List the web servers and what they do.
  describe <web_server>              Show what a web server takes and the text the website shows about it.
  check <web_server> <inputs.json>   Check a request without submitting it. Nothing is counted.
  submit <web_server> <inputs.json>  Submit a job and print its job_id.
  status <job_id>                    Show where a job stands.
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
  DEEPGE_WAIT_LIMIT  Seconds that \"wait\" and \"run\" follow a job before they stop. Default: 7200 (2 hours).

A command that shows results ends with the papers to cite. List them exactly as written.

Exit codes:
  0  done
  2  the command line is wrong
  3  the site refused the request as wrong; nothing was submitted
  4  a limit refused the request; wait as long as the message says, then try again
  5  the job failed
  6  the site could not be reached, or answered something else
  7  signing in is needed
"

COMMANDS <- list(
  servers = list(
    usage = "deepge servers [--json]",
    options = c("--json"),
    min = 0L,
    max = 0L,
    help = "List the web servers of the site: the id to use in the other commands, whether a program can run the web server, and what it
does.

With --json, print the answer of the site as it came."
  ),
  describe = list(
    usage = "deepge describe <web_server> [--json]",
    options = c("--json"),
    min = 1L,
    max = 1L,
    help = "Show what a web server takes and gives, as the site describes them: its inputs and their options, its presets,
ready examples and the text the website shows about it.
The answer is JSON, printed as the site sent it. --json prints the same."
  ),
  check = list(
    usage = "deepge check <web_server> <inputs.json> [--json]",
    options = c("--json"),
    min = 2L,
    max = 2L,
    help = "Check a request without submitting it. It says that the request is valid, or lists every input to correct. Nothing is submitted
and nothing is counted.

<inputs.json> holds the inputs of the web server as a JSON object, for example {\"<input>\": \"<value>\"}: \"describe\" lists the inputs and
gives ready examples. It may instead hold a whole request, {\"inputs\": {...}, \"preset\": \"name\"}, where \"preset\" is optional. Do not put \"dry_run\"
in the file.

With --json, print the answer of the site as it came."
  ),
  submit = list(
    usage = "deepge submit <web_server> <inputs.json> [--json]",
    options = c("--json"),
    min = 2L,
    max = 2L,
    help = "Submit a job and print its job_id. A request that is wrong is refused with every input to correct, and costs nothing. Follow
the job with \"wait\" or \"status\".

<inputs.json> holds the inputs of the web server as a JSON object, for example {\"<input>\": \"<value>\"}: \"describe\" lists the inputs and
gives ready examples. It may instead hold a whole request, {\"inputs\": {...}, \"preset\": \"name\"}, where \"preset\" is optional. Do not put \"dry_run\"
in the file.

With --json, print the answer of the site as it came."
  ),
  status = list(
    usage = "deepge status <job_id> [--wait SECONDS] [--json]",
    options = c("--json", "--wait"),
    min = 1L,
    max = 1L,
    help = "Show where a job stands, once. With --wait, the site holds its answer for up to SECONDS while the job is not done. The exit
code is 5 when the job failed.

With --json, print the answer of the site as it came."
  ),
  wait = list(
    usage = "deepge wait <job_id> [--json]",
    options = c("--json"),
    min = 1L,
    max = 1L,
    help = "Follow a job until it is done, printing its status each time it changes. The exit code is 5 when the job failed, and 6 when it
did not end within DEEPGE_WAIT_LIMIT seconds (the job keeps running; follow it again).

With --json, print the answer of the site as it came, each time the status changes."
  ),
  results = list(
    usage = "deepge results <job_id> [--download DIR] [--force] [--json]",
    options = c("--json", "--download", "--force"),
    min = 1L,
    max = 1L,
    help = "Show the files of a job, the first lines of its tables and the papers to cite. With --download, write every file to DIR (made if
it is not there) under its own name. A file that is already there is not replaced unless --force is given. The papers to cite come
last: list them exactly as written.

With --json, print the answer of the site as it came; the papers to cite are in it."
  ),
  cite = list(
    usage = "deepge cite [<web_server> | --job <job_id>] [--json]",
    options = c("--json", "--job"),
    min = 0L,
    max = 1L,
    help = "Show the papers to cite: those of DeepGE itself, of a web server, or of a job (the papers of its web server and those that the
options of the job add). List them exactly as written.

With --json, print the answer of the site as it came."
  ),
  run = list(
    usage = "deepge run <web_server> <inputs.json> [--download DIR] [--force] [--json]",
    options = c("--json", "--download", "--force"),
    min = 2L,
    max = 2L,
    help = "Check the request, submit it, wait for the job and show the results, ending with the papers to cite. It stops at the first step
that fails, with the exit code of that step.

<inputs.json> holds the inputs of the web server as a JSON object, for example {\"<input>\": \"<value>\"}: \"describe\" lists the inputs and
gives ready examples. It may instead hold a whole request, {\"inputs\": {...}, \"preset\": \"name\"}, where \"preset\" is optional. Do not put \"dry_run\"
in the file.

With --json, the steps are told on stderr and the results are printed as the site sent them."
  )
)

VALUE_OPTIONS <- c("--wait", "--download", "--job")
ALL_OPTIONS <- c("--json", "--force", "--wait", "--download", "--job")

VALID <- "The request is valid. Nothing was submitted and nothing was counted."

# End the program with an exit code, after what was to be said has been said. The condition is not an error, so that no tryCatch(error = )
# of the code below takes it for one.
deepge_stop <- function(code) {
  stop(structure(class = c("deepge_stop", "condition"), list(message = "", call = NULL, code = as.integer(code))))
}

# Text goes out as the bytes it holds, so that no locale changes it.
say <- function(text, stream = stdout()) {
  writeLines(text, con = stream, sep = "", useBytes = TRUE)
}

say_raw <- function(data, stream = stdout()) {
  text <- rawToChar(data)
  Encoding(text) <- "UTF-8"
  writeLines(text, con = stream, sep = "\n", useBytes = TRUE)
}

die <- function(code, message) {
  say(paste0(message, "\n"), stderr())
  deepge_stop(code)
}

not_the_api <- function(settings, status) {
  die(6, sprintf("The answer of %s is not what the DeepGE API gives (HTTP %d).", settings$site, as.integer(status)))
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The command line

# The command, its arguments and its options; the help of the program or of the command is shown here, a wrong line ends here.
parse_command_line <- function(argv) {
  if (length(argv) == 0L) die(2, "No command given. Run \"deepge --help\" to see the commands.")
  if (argv[1] %in% c("--help", "-h", "help")) {
    say(HELP)
    deepge_stop(0)
  }
  command <- argv[1]
  if (!(command %in% names(COMMANDS))) die(2, sprintf("Unknown command '%s'. Run \"deepge --help\" to see the commands.", command))
  spec <- COMMANDS[[command]]
  rest <- argv[-1]
  if ("--help" %in% rest || "-h" %in% rest) {
    say(sprintf("Usage: %s\n\n%s\n", spec$usage, spec$help))
    deepge_stop(0)
  }
  args <- character(0)
  options <- list()
  i <- 1L
  while (i <= length(rest)) {
    token <- rest[i]
    i <- i + 1L
    if (nchar(token) > 1L && startsWith(token, "-")) {
      name <- token
      equals <- FALSE
      value <- ""
      if (startsWith(token, "--") && grepl("=", token, fixed = TRUE)) {
        at <- regexpr("=", token, fixed = TRUE)[1]
        name <- substr(token, 1L, at - 1L)
        equals <- TRUE
        value <- substr(token, at + 1L, nchar(token))
      }
      if (!(name %in% ALL_OPTIONS)) die(2, sprintf("Unknown option '%s'. Run \"deepge %s --help\" to see the options.", token, command))
      if (!(name %in% spec$options)) die(2, sprintf("'deepge %s' does not take %s.", command, name))
      if (name %in% VALUE_OPTIONS) {
        if (!equals) {
          if (i > length(rest) || (nchar(rest[i]) > 1L && startsWith(rest[i], "-"))) die(2, sprintf("%s needs a value.", name))
          value <- rest[i]
          i <- i + 1L
        }
        if (value == "") die(2, sprintf("%s needs a value.", name))
        options[[name]] <- value
      } else {
        if (equals) die(2, sprintf("%s takes no value.", name))
        options[[name]] <- TRUE
      }
    } else {
      args <- c(args, token)
    }
  }
  if (!is.null(options[["--force"]]) && is.null(options[["--download"]])) die(2, "--force goes with --download.")
  if (!is.null(options[["--wait"]]) && !grepl("^[0-9]+(\\.[0-9]+)?$", options[["--wait"]])) die(2, "--wait takes a number of seconds.")
  if (command == "cite" && !is.null(options[["--job"]]) && length(args) > 0L) die(2, "Give a web server or --job, not both.")
  if (length(args) < spec$min) die(2, sprintf("Missing argument. Usage: %s", spec$usage))
  if (length(args) > spec$max) die(2, sprintf("Too many arguments. Usage: %s", spec$usage))
  list(command = command, args = args, options = options)
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The site and the requests to it

# Where the site is and who asks, from the environment; what is wrong with it ends the program.
new_settings <- function(options) {
  if (!requireNamespace("httr2", quietly = TRUE) || !requireNamespace("jsonlite", quietly = TRUE)) {
    die(2, "This script needs the R packages httr2 and jsonlite.")
  }
  site <- trimws(Sys.getenv("DEEPGE_SITE", ""))
  if (!nzchar(site)) site <- DEFAULT_SITE
  site <- sub("/+$", "", site)
  found <- regmatches(site, regexec("^(https?)://([^/?#]+)((/[^?#]*)?)$", site))[[1]]
  if (length(found) == 0L || grepl("@", found[3], fixed = TRUE)) {
    die(2, "DEEPGE_SITE must be an address that starts with http:// or https://, such as https://deepcrispr.info, and holds no user name or password.")
  }
  token <- Sys.getenv("DEEPGE_TOKEN", "")
  if (grepl("[\r\n]", token)) die(2, "DEEPGE_TOKEN must be one line of text.")
  host <- tolower(regmatches(found[3], regexpr("^(\\[[^]]*\\]|[^:]*)", found[3])))
  on_this_computer <- host %in% c("localhost", "[::1]") || grepl("^127(\\.[0-9]{1,3}){3}$", host)
  if (nzchar(token) && found[2] != "https" && !on_this_computer) {
    die(2, "DEEPGE_TOKEN is not sent over an unencrypted connection to another computer. Use an address that starts with https:// as DEEPGE_SITE.")
  }
  limit <- Sys.getenv("DEEPGE_WAIT_LIMIT", "")
  if (nzchar(limit) && !grepl("^[1-9][0-9]*$", limit)) die(2, "DEEPGE_WAIT_LIMIT takes a whole number of seconds, greater than zero.")
  list(
    json = !is.null(options[["--json"]]), site = site, token = token,
    limit = if (nzchar(limit)) as.numeric(limit) else DEFAULT_LIMIT
  )
}

# One request. The answer is list(status, data); a site that cannot be reached ends the program. A redirect is not followed: it would carry
# the request, and the token with it, to another address.
fetch_bytes <- function(settings, method, url, body = NULL, token = "") {
  req <- httr2::request(url)
  req <- httr2::req_method(req, method)
  req <- httr2::req_user_agent(req, CLIENT)
  req <- httr2::req_headers(req, Accept = "application/json")
  if (nzchar(token)) req <- httr2::req_auth_bearer_token(req, token)
  if (!is.null(body)) req <- httr2::req_body_raw(req, body, type = "application/json")
  req <- httr2::req_options(req, followlocation = FALSE)
  req <- httr2::req_timeout(req, TIMEOUT)
  req <- httr2::req_error(req, is_error = function(resp) FALSE)
  resp <- tryCatch(httr2::req_perform(req), error = function(e) NULL)
  if (is.null(resp)) die(6, sprintf("Could not reach %s. Check the address and your internet connection.", settings$site))
  list(status = httr2::resp_status(resp), data = tryCatch(httr2::resp_body_raw(resp), error = function(e) raw(0))) # an answer with no body has none to read
}

is_object <- function(x) is.list(x) && !is.null(names(x))

# The JSON object in the bytes, or NULL when they are anything else.
as_object <- function(data) {
  value <- tryCatch({
    text <- rawToChar(data)
    Encoding(text) <- "UTF-8"
    if (validUTF8(text)) jsonlite::parse_json(text, simplifyVector = FALSE) else NULL
  }, error = function(e) NULL)
  if (is_object(value)) value else NULL
}

text_of <- function(value) if (is.character(value) && length(value) == 1L && !is.na(value)) value else ""

# A number of an answer as the digits of a whole number, or NULL.
whole_number <- function(value) {
  if (is.numeric(value) && length(value) == 1L && is.finite(value)) format(trunc(value), scientific = FALSE, trim = TRUE) else NULL
}

# Say why the site did not take a request, in the words of the site where it has some, and end with the exit code of that kind of refusal.
refuse <- function(settings, status, answer, data) {
  error <- if (!is.null(answer) && is_object(answer[["error"]])) answer[["error"]] else list()
  message <- text_of(error[["message"]])
  code <- error[["code"]]
  if (settings$json && !is.null(answer)) say_raw(data)
  if (status >= 300 && status < 400) {
    die(6, sprintf("The site answered HTTP %d and sent the request on to another address. Set DEEPGE_SITE to the address the site is published at.", as.integer(status)))
  }
  if (status == 401) {
    lines <- if (nzchar(message)) message else character(0)
    lines <- c(lines, if (nzchar(settings$token)) {
      sprintf("The token in DEEPGE_TOKEN was not accepted by %s. Set it to a current access token.", settings$site)
    } else {
      sprintf("Set DEEPGE_TOKEN to an access token for %s.", settings$site)
    })
    die(7, paste(lines, collapse = "\n"))
  }
  if (status == 429) {
    wait <- whole_number(error[["retry_after_seconds"]])
    advice <- if (!is.null(wait)) sprintf("Wait %s seconds.", wait) else "Wait before trying again."
    die(4, paste0(if (nzchar(message)) message else "A limit refused the request.", "\n", advice, " This program does not retry by itself."))
  }
  if (status == 422 && identical(code, "invalid_inputs")) {
    lines <- if (nzchar(message)) message else character(0)
    problems <- error[["problems"]]
    for (problem in if (is.list(problems)) problems else list()) {
      if (!is_object(problem)) next
      lines <- c(lines, sprintf("  %s: %s", text_of(problem[["input"]]), text_of(problem[["message"]])))
      options <- problem[["options"]]
      if (is.list(options) && length(options) > 0L) {
        shown <- vapply(options, text_of, "")
        total <- whole_number(problem[["options_total"]])
        more <- if (!is.null(total)) as.numeric(total) - length(shown) else 0
        lines <- c(lines, sprintf("    Options: %s%s", paste(shown, collapse = ", "), if (more > 0) sprintf(" and %s more", format(more, scientific = FALSE, trim = TRUE)) else ""))
      }
    }
    die(3, paste(lines, collapse = "\n"))
  }
  if (status == 409 && identical(code, "results_not_ready") && identical(error[["job_status"]], "failed")) {
    die(5, if (nzchar(message)) message else "This job has no results because it failed.")
  }
  die(6, if (nzchar(message)) sprintf("The site answered HTTP %d: %s", as.integer(status), message) else sprintf("The site answered HTTP %d.", as.integer(status)))
}

# One request to the REST interface. The answer is list(answer, data); a refusal ends the program with its exit code.
call_api <- function(settings, method, path, body = NULL, expect = 200L) {
  reply <- fetch_bytes(settings, method, paste0(settings$site, "/api/v1/", path), body, settings$token)
  answer <- as_object(reply$data)
  if (reply$status >= 200 && reply$status < 300) {
    if (is.null(answer) || reply$status != expect) not_the_api(settings, reply$status)
    return(list(answer = answer, data = reply$data))
  }
  refuse(settings, reply$status, answer, reply$data)
}

# Every byte but a letter, a digit and _ . - ~ is written as %XX
segment <- function(value) {
  bytes <- charToRaw(enc2utf8(value))
  code <- as.integer(bytes)
  keep <- (code >= 48L & code <= 57L) | (code >= 65L & code <= 90L) | (code >= 97L & code <= 122L) | code %in% utf8ToInt("_.-~")
  paste0(ifelse(keep, intToUtf8(code, multiple = TRUE), sprintf("%%%02X", code)), collapse = "")
}

job_path <- function(job_id, tail = "") paste0("jobs/", segment(job_id), tail)

# ---------------------------------------------------------------------------------------------------------------------------------
# The request: the text of the file goes into the body as it is, so that a number is sent as it was written

# The bytes of the file and whether it holds a whole request (with "inputs") rather than the inputs alone.
read_request <- function(path) {
  bytes <- tryCatch({
    size <- file.size(path)
    if (is.na(size) || isTRUE(file.info(path)$isdir)) stop("not a file")
    con <- file(path, "rb")
    on.exit(close(con), add = TRUE)
    readBin(con, "raw", n = size)
  }, error = function(e) NULL)
  if (is.null(bytes)) die(2, sprintf("The file %s cannot be read.", path))
  if (length(bytes) >= 3L && all(bytes[1:3] == as.raw(c(0xEF, 0xBB, 0xBF)))) bytes <- bytes[-(1:3)]
  parsed <- tryCatch({
    text <- rawToChar(bytes)
    Encoding(text) <- "UTF-8"
    if (!validUTF8(text)) stop("not UTF-8")
    list(value = jsonlite::parse_json(text, simplifyVector = FALSE))
  }, error = function(e) NULL)
  if (is.null(parsed)) die(2, sprintf("The file %s does not hold valid JSON.", path))
  value <- parsed$value
  if (!is_object(value)) {
    die(2, sprintf("The file %s must hold a JSON object: the inputs of the web server, or a whole request with \"inputs\" and optionally \"preset\".", path))
  }
  if ("dry_run" %in% names(value)) die(2, sprintf("The file %s has a \"dry_run\" entry. Remove it: \"check\" never submits, and \"submit\" always does.", path))
  list(bytes = trim_end(bytes), whole = is_object(value[["inputs"]]) && all(names(value) %in% c("inputs", "preset")))
}

trim_end <- function(bytes) {
  while (length(bytes) > 0L && bytes[length(bytes)] %in% as.raw(c(0x20, 0x09, 0x0d, 0x0a))) bytes <- bytes[-length(bytes)]
  bytes
}

request_body <- function(request, dry_run) {
  if (request$whole) {
    if (!dry_run) return(request$bytes)
    return(c(trim_end(request$bytes[-length(request$bytes)]), charToRaw(",\"dry_run\":true}")))
  }
  c(charToRaw("{\"inputs\":"), request$bytes, charToRaw(if (dry_run) ",\"dry_run\":true}" else "}"))
}

# A dry run of the request: its answer when it is valid; a request that is not valid ends the program with 3 and every input to correct.
check_request <- function(settings, server, request) {
  reply <- call_api(settings, "POST", paste0("workflows/", segment(server), "/jobs"), request_body(request, TRUE))
  if (!identical(reply$answer[["valid"]], TRUE) || !identical(reply$answer[["dry_run"]], TRUE)) not_the_api(settings, 200L)
  reply
}

submit_request <- function(settings, server, request) {
  reply <- call_api(settings, "POST", paste0("workflows/", segment(server), "/jobs"), request_body(request, FALSE), expect = 202L)
  if (!nzchar(text_of(reply$answer[["job_id"]]))) not_the_api(settings, 202L)
  reply
}

# ---------------------------------------------------------------------------------------------------------------------------------
# What is said about the answers

# The lines of a text, a last empty line included (strsplit leaves it out).
split_lines <- function(text) strsplit(paste0(text, "\n"), "\n", fixed = TRUE)[[1]]

# The last words of an answer with results: the papers to cite, as the site wrote them, byte for byte.
papers_to_cite <- function(settings, citations) {
  block <- if (is_object(citations)) citations else list()
  reference_list <- block[["reference_list"]]
  head <- sprintf("The results were produced with DeepGE (%s).", settings$site)
  if (is.character(reference_list) && length(reference_list) == 1L && !is.na(reference_list) && reference_list != "") {
    say(paste0(head, " Please list these references exactly as written:\n\n"))
    say(paste0(reference_list, "\n"))
    return(invisible(NULL))
  }
  sections <- if (is.list(block[["sections"]])) block[["sections"]] else list()
  texts <- character(0)
  for (item in sections) {
    if (is_object(item) && is.character(item[["text"]]) && length(item[["text"]]) == 1L && !is.na(item[["text"]]) && item[["text"]] != "") texts <- c(texts, item[["text"]])
  }
  say(paste0(head, "\n", if (length(texts) > 0L) paste0("\n", paste(texts, collapse = "\n\n"), "\n") else ""))
}

parts_of <- function(answer, with_notes) {
  lines <- character(0)
  parts <- answer[["parts"]]
  for (part in if (is.list(parts)) parts else list()) {
    if (is_object(part)) {
      line <- sprintf("  %s: %s", text_of(part[["title"]]), text_of(part[["status"]]))
      lines <- c(lines, paste0(line, if (with_notes && nzchar(text_of(part[["note"]]))) sprintf(" (%s)", part[["note"]]) else ""))
    }
  }
  if (length(lines) > 0L) paste0("Parts:\n", paste0(lines, "\n", collapse = "")) else ""
}

title_of <- function(answer) {
  name <- text_of(answer[["web_server"]])
  paste0("Job ", text_of(answer[["job_id"]]), if (nzchar(name)) sprintf(" (%s)", name) else "", ": ", text_of(answer[["status"]]), "\n")
}

last_messages <- function(answer) {
  tail <- text_of(answer[["log_tail"]])
  if (nzchar(tail)) paste0("Last messages of the job:\n", paste0("  ", split_lines(tail), "\n", collapse = "")) else ""
}

status_text <- function(answer) {
  text <- title_of(answer)
  for (field in c("message", "note")) if (nzchar(text_of(answer[[field]]))) text <- paste0(text, answer[[field]], "\n")
  if (identical(answer[["results_ready"]], TRUE) && nzchar(text_of(answer[["results_deleted_after"]]))) {
    text <- paste0(text, sprintf("Results are kept until %s.\n", answer[["results_deleted_after"]]))
  }
  paste0(text, parts_of(answer, FALSE), last_messages(answer))
}

results_text <- function(answer, files) {
  text <- title_of(answer)
  if (identical(answer[["complete"]], FALSE)) text <- paste0(text, "Not every part of the job has succeeded: these are the results of the parts that have.\n")
  if (nzchar(text_of(answer[["results_deleted_after"]]))) text <- paste0(text, sprintf("Results are kept until %s.\n", answer[["results_deleted_after"]]))
  if (is_object(answer[["links"]]) && nzchar(text_of(answer[["links"]][["web"]]))) text <- paste0(text, sprintf("Web page: %s\n", answer[["links"]][["web"]]))
  if (nzchar(text_of(answer[["note"]]))) text <- paste0(text, answer[["note"]], "\n")
  text <- paste0(text, parts_of(answer, TRUE))
  if (length(files) > 0L) {
    text <- paste0(text, "\nFiles:\n")
    for (item in files) {
      size <- whole_number(item[["size_bytes"]])
      text <- paste0(text, sprintf("  %s (%s%s)\n", text_of(item[["name"]]), text_of(item[["kind"]]), if (!is.null(size)) sprintf(", %s bytes", size) else ""))
    }
    if (identical(answer[["more_files_than_listed"]], TRUE)) text <- paste0(text, "The job left more files than are listed here.\n")
  }
  for (item in files) {
    preview <- item[["preview"]]
    if (is_object(preview) && nzchar(text_of(preview[["text"]]))) {
      text <- paste0(text, sprintf("\n%s, first lines:\n", text_of(item[["name"]])))
      text <- paste0(text, paste0("  ", split_lines(preview[["text"]]), "\n", collapse = ""))
      if (identical(preview[["truncated"]], TRUE)) text <- paste0(text, "  The table goes on.\n")
    }
  }
  text
}

saved_text <- function(saved, folder) {
  paste0(sprintf("Saved %d file%s to %s:\n", length(saved), if (length(saved) == 1L) "" else "s", folder), paste0("  ", saved, "\n", collapse = ""))
}

# ---------------------------------------------------------------------------------------------------------------------------------
# Writing the files of a job to a folder

has_control <- function(text) any(utf8ToInt(enc2utf8(text)) < 32L | utf8ToInt(enc2utf8(text)) == 127L)

# A text for a message, with a control character shown as ? so that it cannot act on the screen.
printable <- function(text) {
  code <- utf8ToInt(enc2utf8(text))
  intToUtf8(ifelse(code < 32L | code == 127L, 63L, code))
}

# Whether there is anything at the path, a link that leads nowhere included (Sys.readlink answers NA where there is nothing).
lexists <- function(path) {
  link <- Sys.readlink(path)
  file.exists(path) || (!is.na(link) && nzchar(link))
}

valid_name <- function(name) !is.na(name) && !(name %in% c("", ".", "..")) && !grepl("[/\\\\]", name) && !has_control(name)

# Write every file of a job to `folder` under its own name; each file is written whole or not at all.
# Everything is checked before anything is written. The answer is list(saved = the paths written, failure = NULL or list(exit code, message)).
download_files <- function(settings, files, folder, force) {
  file_names <- vapply(files, function(item) if (is.character(item[["name"]]) && length(item[["name"]]) == 1L) item[["name"]] else NA_character_, "")
  none <- character(0)
  for (index in seq_along(file_names)) {
    if (!valid_name(file_names[index])) {
      return(list(saved = none, failure = list(6, sprintf("The site gave a file name that cannot be written safely: %s. Nothing was written.", printable(text_of(file_names[index]))))))
    }
    if (file_names[index] %in% file_names[seq_len(index - 1L)]) {
      return(list(saved = none, failure = list(6, sprintf("The site listed the file name %s more than once. Nothing was written.", file_names[index]))))
    }
  }
  base <- sub("/+$", "", folder)
  targets <- paste0(base, "/", file_names)
  found <- character(0)
  if (!force) for (path in targets) if (lexists(path)) found <- c(found, path)
  if (length(found) > 0L) {
    return(list(saved = none, failure = list(2, paste0(paste0(found, " already exists.\n", collapse = ""), "Nothing was written. Use --force to replace existing files, or choose another folder."))))
  }
  dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  if (!dir.exists(folder)) return(list(saved = none, failure = list(2, sprintf("The folder %s cannot be created.", folder))))
  saved <- character(0)
  for (index in seq_along(files)) {
    item <- files[[index]]
    name <- file_names[index]
    url <- item[["url"]]
    if (is.character(url) && length(url) == 1L && startsWith(url, "/")) url <- paste0(settings$site, url)
    if (!(is.character(url) && length(url) == 1L && grepl("^https?://", url) && !has_control(url))) {
      return(list(saved = saved, failure = list(6, sprintf("The file %s has no address to download it from.", name))))
    }
    part <- paste0(base, "/.", name, ".part")
    req <- httr2::request(url)
    req <- httr2::req_user_agent(req, CLIENT)
    req <- httr2::req_options(req, followlocation = FALSE)
    req <- httr2::req_timeout(req, TIMEOUT)
    req <- httr2::req_error(req, is_error = function(resp) FALSE)
    resp <- tryCatch(httr2::req_perform(req, path = part), error = function(e) NULL)
    status <- if (is.null(resp)) NA_integer_ else httr2::resp_status(resp)
    size <- item[["size_bytes"]]
    done <- !is.na(status) && status == 200L && file.exists(part) &&
      (!(is.numeric(size) && length(size) == 1L && size == trunc(size)) || file.size(part) == size) &&
      isTRUE(suppressWarnings(file.rename(part, targets[index])))
    if (done) {
      saved <- c(saved, targets[index])
      next
    }
    unlink(part)
    return(list(saved = saved, failure = list(6, sprintf("The file %s could not be downloaded%s.", name, if (!is.na(status) && status != 200L) sprintf(" (HTTP %d)", status) else ""))))
  }
  list(saved = saved, failure = NULL)
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The commands

command_servers <- function(settings, args, options) {
  reply <- call_api(settings, "GET", "workflows")
  if (settings$json) {
    say_raw(reply$data)
    return(0L)
  }
  servers <- reply$answer[["web_servers"]]
  if (!is.list(servers)) not_the_api(settings, 200L)
  servers <- Filter(is_object, servers)
  ids <- vapply(servers, function(s) text_of(s[["id"]]), "")
  runnable <- vapply(servers, function(s) if (identical(s[["submittable"]], TRUE)) "yes" else "no", "")
  taglines <- vapply(servers, function(s) text_of(s[["tagline"]]), "")
  pad <- function(text, width) paste0(text, strrep(" ", pmax(0L, width - nchar(text))))
  width <- max(c(nchar("Web server"), nchar(ids))) + 2L
  say(paste0(pad("Web server", width), pad("Can be run", 12L), "What it does\n"))
  say(paste0(pad(ids, width), pad(runnable, 12L), taglines, "\n", collapse = ""))
  0L
}

command_describe <- function(settings, args, options) {
  reply <- call_api(settings, "GET", paste0("workflows/", segment(args[1])))
  say_raw(reply$data)
  0L
}

command_check <- function(settings, args, options) {
  reply <- check_request(settings, args[1], read_request(args[2]))
  if (settings$json) say_raw(reply$data) else say(paste0(VALID, "\n"))
  0L
}

tell_submitted <- function(settings, answer, data, stream) {
  if (settings$json) {
    say_raw(data, stream)
  } else {
    message <- text_of(answer[["message"]])
    say(paste0("job_id: ", answer[["job_id"]], "\n", if (nzchar(message)) paste0(message, "\n") else ""), stream)
  }
}

command_submit <- function(settings, args, options) {
  reply <- submit_request(settings, args[1], read_request(args[2]))
  tell_submitted(settings, reply$answer, reply$data, stdout())
  0L
}

command_status <- function(settings, args, options) {
  reply <- call_api(settings, "GET", job_path(args[1], if (!is.null(options[["--wait"]])) paste0("?wait=", options[["--wait"]]) else ""))
  if (settings$json) say_raw(reply$data) else say(status_text(reply$answer))
  if (identical(reply$answer[["status"]], "failed")) 5L else 0L
}

now <- function() proc.time()[["elapsed"]]

# Follow a job until it is done, telling its status each time it changes. A job that failed ends the program with 5, one that goes on too long with 6.
follow <- function(settings, job_id, stream) {
  started <- now()
  last <- NULL
  repeat {
    remaining <- settings$limit - (now() - started)
    if (remaining <= 0) {
      die(6, sprintf("The job did not end within %s seconds. It keeps running on the site. Follow it again with \"wait\".", format(settings$limit, scientific = FALSE, trim = TRUE)))
    }
    asked <- now()
    reply <- call_api(settings, "GET", job_path(job_id, sprintf("?wait=%d", as.integer(min(HOLD, ceiling(remaining))))))
    answer <- reply$answer
    status <- text_of(answer[["status"]])
    if (is.null(last) || status != last) {
      if (settings$json) say_raw(reply$data, stream) else say(paste0(status, ": ", text_of(answer[["message"]]), "\n"), stream)
      last <- status
    }
    if (identical(answer[["done"]], TRUE)) {
      if (status == "failed") {
        if (!settings$json) say(last_messages(answer), stream)
        deepge_stop(5)
      }
      return(invisible(NULL))
    }
    if (now() - asked < 1) Sys.sleep(max(0, min(PAUSE, settings$limit - (now() - started))))
  }
}

command_wait <- function(settings, args, options) {
  follow(settings, args[1], stdout())
  0L
}

# The results of a job: what the site lists, the files written when asked, and last of all the papers to cite.
show_results <- function(settings, job_id, options) {
  reply <- call_api(settings, "GET", job_path(job_id, "/results"))
  answer <- reply$answer
  files <- if (is.list(answer[["files"]])) Filter(is_object, answer[["files"]]) else list()
  folder <- options[["--download"]]
  outcome <- if (!is.null(folder)) download_files(settings, files, folder, !is.null(options[["--force"]])) else list(saved = character(0), failure = NULL)
  if (settings$json) {
    say_raw(reply$data)
    say(if (length(outcome$saved) > 0L) saved_text(outcome$saved, folder) else "", stderr())
  } else {
    say(paste0(results_text(answer, files), if (length(outcome$saved) > 0L) paste0("\n", saved_text(outcome$saved, folder)) else "", "\n"))
    papers_to_cite(settings, answer[["citations"]])
  }
  if (!is.null(outcome$failure)) die(outcome$failure[[1]], outcome$failure[[2]])
}

command_results <- function(settings, args, options) {
  show_results(settings, args[1], options)
  0L
}

command_cite <- function(settings, args, options) {
  if (!is.null(options[["--job"]])) {
    reply <- call_api(settings, "GET", job_path(options[["--job"]], "/citations"))
    block <- reply$answer
  } else if (length(args) > 0L) {
    reply <- call_api(settings, "GET", paste0("workflows/", segment(args[1]), "/citations"))
    block <- reply$answer
  } else {
    reply <- call_api(settings, "GET", "")
    block <- reply$answer[["citations"]]
  }
  if (settings$json) say_raw(reply$data) else papers_to_cite(settings, block)
  0L
}

command_run <- function(settings, args, options) {
  server <- args[1]
  request <- read_request(args[2])
  stream <- if (settings$json) stderr() else stdout()
  check_request(settings, server, request)
  say(paste0(VALID, "\n"), stream)
  reply <- submit_request(settings, server, request)
  tell_submitted(settings, reply$answer, reply$data, stream)
  follow(settings, reply$answer[["job_id"]], stream)
  show_results(settings, reply$answer[["job_id"]], options)
  0L
}

HANDLERS <- list(
  servers = command_servers, describe = command_describe, check = command_check, submit = command_submit, status = command_status,
  wait = command_wait, results = command_results, cite = command_cite, run = command_run
)

# Does what `Rscript deepge.R <arguments>` does, and answers the exit code.
deepge_main <- function(argv) {
  tryCatch({
    parsed <- parse_command_line(argv)
    settings <- new_settings(parsed$options)
    HANDLERS[[parsed$command]](settings, parsed$args, parsed$options)
  }, deepge_stop = function(condition) condition$code)
}

# The command line is read only when the file is run, not when it is sourced.
if (sys.nframe() == 0L) quit(save = "no", status = deepge_main(commandArgs(trailingOnly = TRUE)))
