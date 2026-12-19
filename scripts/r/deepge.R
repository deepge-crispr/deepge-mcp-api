#!/usr/bin/env Rscript
# SPDX-License-Identifier: Apache-2.0
# Run the web servers of a DeepGE site from the command line, through the REST interface of the site.
#
# This file needs R with the packages httr2 and jsonlite. Run it as `Rscript deepge.R --help`. The Python, Shell and JavaScript versions in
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
  DEEPGE_WAIT_LIMIT  Seconds that \"wait\" and \"run\" follow a job before they stop. Default: 7200 (2 hours).

A command that shows results ends with the papers to cite. List them exactly as written.

Exit codes:
  0  done
  2  the command line is wrong
  3  the site refused the request as wrong or too large; nothing was submitted
  4  the site asked for a wait: a limit, or several large files at once; wait as long as the message says, then try again
  5  the job failed
  6  the site could not be reached, or answered something else
  7  signing in is needed
"

INPUTS_FILE <- "<inputs.json> holds the inputs of the web server as a JSON object, for example {\"<input>\": \"<value>\"}: \"describe\" lists the inputs and
gives ready examples. It may instead hold a whole request, {\"inputs\": {...}, \"preset\": \"name\"}, where \"preset\" is optional. Do not put \"dry_run\"
in the file."

FILE_OPTION <- "--file INPUT=PATH sends the file PATH as the value of the file input INPUT, as a part of the request, up to the size the site takes.
Give it once for each file input. Without it, the value of a file input in <inputs.json> is what the file holds: its text, never its name
or its path. A request sent as JSON is held to a smaller size, so a large file goes with --file."

TABLE_OPTIONS <- "A web server that shows published data answers at once with the table its search shows, and no job is run. --find TEXT keeps the rows
that hold TEXT, --sort-by COLUMN puts every row the search found in order of that column before any rows are taken (--descending: from
the highest), --offset N starts at row N (counted from 0) and --limit N gives at most N rows (100 unless asked, at most 10000). The
answer says which rows it holds and the --offset to ask again with."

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
    usage = "deepge check <web_server> <inputs.json> [--file INPUT=PATH] [--json]",
    options = c("--json", "--file"),
    min = 2L,
    max = 2L,
    help = paste0("Check a request without submitting it. It says that the request is valid, or lists every input to correct. Nothing is submitted
and nothing is counted.

", INPUTS_FILE, "

", FILE_OPTION, "

With --json, print the answer of the site as it came.")
  ),
  submit = list(
    usage = "deepge submit <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--json]",
    options = c("--json", "--file", "--offset", "--limit", "--find", "--sort-by", "--descending"),
    min = 2L,
    max = 2L,
    help = paste0("Submit a job and print its job_id. A request that is wrong is refused with every input to correct, and costs nothing. Follow
the job with \"wait\" or \"status\".

", INPUTS_FILE, "

", FILE_OPTION, "

", TABLE_OPTIONS, "

With --json, print the answer of the site as it came.")
  ),
  status = list(
    usage = "deepge status <job_id> [--wait SECONDS] [--logs] [--part ID] [--tail N] [--offset N] [--json]",
    options = c("--json", "--wait", "--logs", "--part", "--tail", "--offset"),
    min = 1L,
    max = 1L,
    help = "Show where a job stands, once. With --wait, the site holds its answer for up to SECONDS while the job is not done. The exit
code is 5 when the job failed. A job_id may also be the id of an example of a web server, which \"describe\" lists under sample_outputs.

--logs also shows what the job printed, in any status: a job that is still running shows the lines so far. --tail N shows only the last N
lines, --offset N starts at line N (counted from 0), and --part ID shows the log of one part of a job in several parts. A log that is not
shown whole says the --offset to ask again with. Any of the three shows the log, with or without --logs; --tail and --offset do not go
together.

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
    usage = "deepge run <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--download DIR] [--force] [--json]",
    options = c("--json", "--download", "--force", "--file", "--offset", "--limit", "--find", "--sort-by", "--descending"),
    min = 2L,
    max = 2L,
    help = paste0("Check the request, submit it, wait for the job and show the results, ending with the papers to cite. It stops at the first step
that fails, with the exit code of that step.

", INPUTS_FILE, "

", FILE_OPTION, "

", TABLE_OPTIONS, " Such a web server has no job to follow: the table is shown at once and \"run\" ends there.

With --json, the steps are told on stderr and the results are printed as the site sent them.")
  )
)

VALUE_OPTIONS <- c("--wait", "--download", "--job", "--file", "--offset", "--limit", "--find", "--sort-by", "--part", "--tail")
ALL_OPTIONS <- c("--json", "--force", "--logs", "--descending", VALUE_OPTIONS)
REPEATED_OPTIONS <- c("--file")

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
        options[[name]] <- if (name %in% REPEATED_OPTIONS) c(options[[name]], value) else value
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
  for (name in c("--offset", "--limit", "--tail")) {
    if (!is.null(options[[name]]) && !grepl("^[0-9]+$", options[[name]])) die(2, sprintf("%s takes a whole number.", name))
  }
  if (!is.null(options[["--tail"]]) && !is.null(options[["--offset"]])) die(2, "Give --tail or --offset, not both.")
  if (!is.null(options[["--descending"]]) && is.null(options[["--sort-by"]])) die(2, "--descending goes with --sort-by.")
  named <- character(0)
  for (given in options[["--file"]]) {
    at <- regexpr("=", given, fixed = TRUE)[1]
    name <- if (at > 0L) substr(given, 1L, at - 1L) else given
    path <- if (at > 0L) substr(given, at + 1L, nchar(given)) else ""
    if (!(grepl("^[A-Za-z0-9_]+$", name) && at > 0L && nzchar(path))) {
      die(2, "--file takes INPUT=PATH: the name of the input that takes a file, and the file to send for it.")
    }
    if (name %in% named) die(2, sprintf("--file names the input '%s' more than once.", name))
    named <- c(named, name)
  }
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
fetch_bytes <- function(settings, method, url, body = NULL, token = "", content_type = "application/json") {
  req <- httr2::request(url)
  req <- httr2::req_method(req, method)
  req <- httr2::req_user_agent(req, CLIENT)
  req <- httr2::req_headers(req, Accept = "application/json")
  if (nzchar(token)) req <- httr2::req_auth_bearer_token(req, token)
  if (!is.null(body)) req <- httr2::req_body_raw(req, body, type = content_type)
  req <- httr2::req_options(req, followlocation = FALSE)
  req <- httr2::req_timeout(req, TIMEOUT)
  req <- httr2::req_error(req, is_error = function(resp) FALSE)
  resp <- tryCatch(httr2::req_perform(req), error = function(e) NULL)
  if (is.null(resp)) die(6, sprintf("Could not reach %s. Check the address and your internet connection.", settings$site))
  list(status = httr2::resp_status(resp), data = tryCatch(httr2::resp_body_raw(resp), error = function(e) raw(0))) # an answer with no body has none to read
}

is_object <- function(x) is.list(x) && !is.null(names(x))

is_array <- function(x) is.list(x) && is.null(names(x))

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
  if (status == 429 || (status == 503 && !is.null(whole_number(error[["retry_after_seconds"]])))) {
    wait <- whole_number(error[["retry_after_seconds"]])
    advice <- if (!is.null(wait)) sprintf("Wait %s seconds.", wait) else "Wait before trying again."
    die(4, paste0(if (nzchar(message)) message else "A limit refused the request.", "\n", advice, " This program does not retry by itself."))
  }
  if ((status == 400 || status == 413) && nzchar(message)) die(3, message)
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
call_api <- function(settings, method, path, body = NULL, expect = 200L, content_type = "application/json") {
  reply <- fetch_bytes(settings, method, paste0(settings$site, "/api/v1/", path), body, settings$token, content_type)
  answer <- as_object(reply$data)
  if (reply$status >= 200 && reply$status < 300) {
    if (is.null(answer) || !(reply$status %in% expect)) not_the_api(settings, reply$status)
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

# The bytes of the file, read whole, or NULL when it cannot be read.
read_whole <- function(path) {
  tryCatch({
    if (is.na(file.size(path)) || isTRUE(file.info(path)$isdir)) stop("not a file")
    con <- suppressWarnings(file(path, "rb"))
    on.exit(close(con), add = TRUE)
    chunks <- list()
    repeat {
      piece <- readBin(con, "raw", n = 1048576L)
      if (length(piece) == 0L) break
      chunks[[length(chunks) + 1L]] <- piece
    }
    if (length(chunks) > 0L) do.call(c, chunks) else raw(0)
  }, error = function(e) NULL)
}

# The bytes of the file and whether it holds a whole request (with "inputs") rather than the inputs alone.
read_request <- function(path) {
  bytes <- read_whole(path)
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

# The files to send as parts of the request, as list(name = the input, filename = the name the part gives, bytes), each read whole; one that
# cannot be read ends the program.
read_files <- function(options) {
  files <- list()
  for (given in options[["--file"]]) {
    at <- regexpr("=", given, fixed = TRUE)[1]
    path <- substr(given, at + 1L, nchar(given))
    bytes <- read_whole(path)
    if (is.null(bytes)) die(2, sprintf("The file %s cannot be read.", path))
    files[[length(files) + 1L]] <- list(name = substr(given, 1L, at - 1L), filename = basename(path), bytes = bytes)
  }
  files
}

# A text as a JSON string in bytes, written as json.dumps(text, ensure_ascii=False) writes it: only what JSON requires is escaped.
json_string <- function(text) {
  pieces <- lapply(as.integer(charToRaw(text)), function(code) {
    if (code == 34L) {
      charToRaw("\\\"")
    } else if (code == 92L) {
      charToRaw("\\\\")
    } else if (code == 10L) {
      charToRaw("\\n")
    } else if (code == 13L) {
      charToRaw("\\r")
    } else if (code == 9L) {
      charToRaw("\\t")
    } else if (code == 8L) {
      charToRaw("\\b")
    } else if (code == 12L) {
      charToRaw("\\f")
    } else if (code < 32L) {
      charToRaw(sprintf("\\u%04x", code))
    } else {
      as.raw(code)
    }
  })
  c(charToRaw("\""), unlist(pieces), charToRaw("\""))
}

# The fields of a request that choose the rows of a table, as pieces of JSON text in bytes.
rows_asked <- function(options) {
  pieces <- list()
  for (pair in list(c("--offset", "offset"), c("--limit", "limit"))) {
    if (!is.null(options[[pair[1]]])) pieces <- c(pieces, list(charToRaw(paste0("\"", pair[2], "\":", sub("^0+([0-9])", "\\1", options[[pair[1]]])))))
  }
  if (!is.null(options[["--find"]])) pieces <- c(pieces, list(c(charToRaw("\"find\":"), json_string(options[["--find"]]))))
  if (!is.null(options[["--sort-by"]])) pieces <- c(pieces, list(c(charToRaw("\"sort_by\":"), json_string(options[["--sort-by"]]))))
  if (!is.null(options[["--descending"]])) pieces <- c(pieces, list(charToRaw("\"descending\":true")))
  pieces
}

# What is sent for a request: the text of its file, the rows asked for and the files to send.
request_of <- function(path, options) {
  request <- read_request(path)
  c(request, list(rows = rows_asked(options), files = read_files(options)))
}

# Bytes made of pieces, a comma between one and the next.
join_pieces <- function(pieces) {
  joined <- raw(0)
  for (index in seq_along(pieces)) joined <- c(joined, if (index > 1L) charToRaw(","), pieces[[index]])
  joined
}

# n random bytes as 2n hexadecimal digits.
random_hex <- function(n) {
  bytes <- tryCatch(suppressWarnings({
    con <- file("/dev/urandom", "rb")
    on.exit(close(con), add = TRUE)
    readBin(con, "raw", n)
  }), error = function(e) raw(0))
  if (length(bytes) < n) bytes <- as.raw(sample.int(256L, n, replace = TRUE) - 1L)
  paste(as.character(bytes), collapse = "")
}

# The body of a request and its content type: JSON, or a multipart body when there are files to send.
request_content <- function(request, dry_run) {
  pieces <- c(request$rows, if (dry_run) list(charToRaw("\"dry_run\":true")))
  extra <- if (length(pieces) > 0L) c(charToRaw(","), join_pieces(pieces)) else raw(0)
  body <- if (request$whole) {
    if (length(pieces) > 0L) c(trim_end(request$bytes[-length(request$bytes)]), extra, charToRaw("}")) else request$bytes
  } else {
    c(charToRaw("{\"inputs\":"), request$bytes, extra, charToRaw("}"))
  }
  if (length(request$files) == 0L) return(list(body = body, content_type = "application/json"))
  boundary <- paste0("deepge-", random_hex(12L))
  parts <- list(charToRaw(sprintf("--%s\r\nContent-Disposition: form-data; name=\"request\"\r\nContent-Type: application/json\r\n\r\n", boundary)), body, charToRaw("\r\n"))
  for (upload in request$files) {
    filename <- charToRaw(upload$filename)
    filename[filename %in% as.raw(c(0x0d, 0x0a, 0x22))] <- charToRaw("_")
    head <- c(charToRaw(sprintf("--%s\r\nContent-Disposition: form-data; name=\"%s\"; filename=\"", boundary, upload$name)), filename,
              charToRaw("\"\r\nContent-Type: application/octet-stream\r\n\r\n"))
    parts <- c(parts, list(head, upload$bytes, charToRaw("\r\n")))
  }
  parts <- c(parts, list(charToRaw(sprintf("--%s--\r\n", boundary))))
  list(body = do.call(c, parts), content_type = paste0("multipart/form-data; boundary=", boundary))
}

# A dry run of the request: its answer when it is valid; a request that is not valid ends the program with 3 and every input to correct.
check_request <- function(settings, server, request) {
  content <- request_content(request, TRUE)
  reply <- call_api(settings, "POST", paste0("workflows/", segment(server), "/jobs"), content$body, content_type = content$content_type)
  if (!identical(reply$answer[["valid"]], TRUE) || !identical(reply$answer[["dry_run"]], TRUE)) not_the_api(settings, 200L)
  reply
}

# The answer to a submission: a job that was submitted (with its job_id), or the table of a web server that shows published data.
submit_request <- function(settings, server, request) {
  content <- request_content(request, FALSE)
  reply <- call_api(settings, "POST", paste0("workflows/", segment(server), "/jobs"), content$body, expect = c(200L, 202L), content_type = content$content_type)
  answered <- identical(reply$answer[["answered_at_once"]], TRUE) && is_object(reply$answer[["table"]])
  if (!nzchar(text_of(reply$answer[["job_id"]])) && !answered) not_the_api(settings, 202L)
  reply
}

# ---------------------------------------------------------------------------------------------------------------------------------
# What is said about the answers

# The lines of a text, a last empty line included (strsplit leaves it out).
split_lines <- function(text) strsplit(paste0(text, "\n"), "\n", fixed = TRUE)[[1]]

# The line before the sentence for the Methods section of a paper, which the site gives with the papers to cite.
METHODS_LEAD <- "A sentence for the Methods section of a paper, where each number is a reference's place in the list below:"

# The last words of an answer with results: the sentence for the Methods section of a paper, when the site gives one with the references, and then the papers
# to cite, as the site wrote them, byte for byte, as the last lines.
papers_to_cite <- function(settings, citations) {
  block <- if (is_object(citations)) citations else list()
  reference_list <- block[["reference_list"]]
  head <- sprintf("The results were produced with DeepGE (%s).", settings$site)
  if (is.character(reference_list) && length(reference_list) == 1L && !is.na(reference_list) && reference_list != "") {
    sentence <- block[["methods_sentence"]]
    if (is.character(sentence) && length(sentence) == 1L && !is.na(sentence) && sentence != "") say(paste0(METHODS_LEAD, "\n\n", sentence, "\n\n"))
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

# What a job is said to be doing, by its status. These are the program's own words: the site's messages are written for an AI agent.
STATUS_WORDS <- list(
  pending = "The job is waiting its turn and starts by itself.",
  submitted = "The job is waiting its turn and starts by itself.",
  creating = "The job is starting while the model loads.",
  running = "The job is running.",
  restarting = "The job is running.",
  succeeded = "The job finished and its results are ready.",
  failed = "The job failed."
)

words_of <- function(answer) {
  status <- text_of(answer[["status"]])
  if (!nzchar(status)) return("")
  words <- STATUS_WORDS[[status]]
  if (is.null(words)) "The job is waiting to start." else words
}

status_text <- function(answer) {
  text <- title_of(answer)
  for (part in c(words_of(answer), text_of(answer[["note"]]))) if (nzchar(part)) text <- paste0(text, part, "\n")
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

# A number as one cell of a line of text: a whole number without a decimal point, any other number with the shortest digits that read back as
# the same number.
number_cell <- function(x) {
  if (is.infinite(x)) return(if (x > 0) "inf" else "-inf")
  if (x == trunc(x) && abs(x) < 1e15) {
    digits <- sprintf("%.0f", x)
    return(if (digits == "-0") "0" else digits)
  }
  sign <- if (x < 0) "-" else ""
  x <- abs(x)
  # Fifteen digits read back from every decimal that has no more (a number below 2.2250738585072014e-308 may need fewer); a number that has
  # more takes sixteen or seventeen. The reading is jsonlite's, which rounds as the C library does: that of as.numeric is not always to the
  # nearest number.
  for (precision in (if (x < 2.2250738585072014e-308) 0L else 14L):16L) {
    text <- sprintf(paste0("%.", precision, "e"), x)
    if (jsonlite::parse_json(text) == x) break
  }
  parts <- strsplit(text, "e", fixed = TRUE)[[1]]
  digits <- sub("0+$", "", gsub(".", "", parts[1], fixed = TRUE))
  exponent <- as.integer(parts[2])
  point <- exponent + 1L
  count <- nchar(digits)
  written <- if (point > -4L && point <= 16L) {
    if (point <= 0L) {
      paste0("0.", strrep("0", -point), digits)
    } else if (point >= count) {
      paste0(digits, strrep("0", point - count), ".0")
    } else {
      paste0(substr(digits, 1L, point), ".", substr(digits, point + 1L, count))
    }
  } else {
    paste0(substr(digits, 1L, 1L), if (count > 1L) paste0(".", substr(digits, 2L, count)) else "", "e", if (exponent < 0L) "-" else "+", sprintf("%02d", abs(exponent)))
  }
  paste0(sign, written)
}

# A value of a table as one cell of a line of text. Any other value, a list or an object, is written as JSON.
table_cell <- function(value) {
  if (is.null(value)) return("")
  if (is.logical(value) && length(value) == 1L && !is.na(value)) return(if (value) "true" else "false")
  if (is.numeric(value) && length(value) == 1L) return(number_cell(as.numeric(value)))
  text <- if (is.character(value) && length(value) == 1L) value else as.character(jsonlite::toJSON(value, auto_unbox = TRUE, null = "null"))
  gsub("[\t\r\n]+", " ", text)
}

# The digits of the sum of whole numbers given as digits.
whole_sum <- function(...) format(sum(as.numeric(c(...))), scientific = FALSE, trim = TRUE)

# The table of a web server that shows published data: which rows it holds, the sentence the page says of the search, then the rows.
table_text <- function(answer) {
  table <- if (is_object(answer[["table"]])) answer[["table"]] else list()
  rows <- Filter(is_array, if (is_array(table[["rows"]])) table[["rows"]] else list())
  offset <- whole_number(table[["offset"]])
  next_offset <- whole_number(table[["next_offset"]])
  total <- whole_number(if ("matching_rows" %in% names(table)) table[["matching_rows"]] else table[["total_rows"]])
  text <- ""
  if (length(rows) > 0L && !is.null(offset) && !is.null(next_offset) && !is.null(total)) {
    text <- paste0(text, sprintf("Rows %s to %s of %s.\n", whole_sum(offset, 1), whole_sum(next_offset), total))
  }
  if (identical(table[["more"]], TRUE) && !is.null(next_offset)) {
    text <- paste0(text, sprintf("The table goes on: ask again with --offset %s for the next rows.\n", next_offset))
  }
  if (nzchar(text_of(answer[["note"]]))) text <- paste0(text, answer[["note"]], "\n")
  columns <- if (is_array(table[["columns"]])) table[["columns"]] else list()
  if (length(columns) > 0L) text <- paste0(text, "\n", paste(vapply(columns, table_cell, ""), collapse = "\t"), "\n")
  paste0(text, paste0(vapply(rows, function(row) paste0(paste(vapply(row, table_cell, ""), collapse = "\t"), "\n"), ""), collapse = ""))
}

# What a job printed, as the status answer holds it: one log for a job, one for each part of a job in several parts.
logs_text <- function(answer) {
  text <- ""
  for (entry in if (is_array(answer[["logs"]])) answer[["logs"]] else list()) {
    if (!is_object(entry)) next
    part <- text_of(entry[["part"]])
    title <- text_of(entry[["title"]])
    whose <- if (nzchar(part)) sprintf("%s (%s)", if (nzchar(title)) title else part, text_of(entry[["status"]])) else "the job"
    offset <- whole_number(entry[["offset"]])
    shown <- whole_number(entry[["lines_shown"]])
    total <- whole_number(entry[["total_lines"]])
    where <- if (!is.null(offset) && !is.null(shown) && !is.null(total) && as.numeric(shown) > 0) {
      sprintf(", lines %s to %s of %s", whole_sum(offset, 1), whole_sum(offset, shown), total)
    } else if (is.null(total) || total == "0") {
      ", no lines yet"
    } else {
      ""
    }
    text <- paste0(text, sprintf("\nLog of %s%s:\n", whose, where))
    lines <- sub("\n+$", "", text_of(entry[["text"]]))
    if (nzchar(lines)) text <- paste0(text, lines, "\n")
    next_offset <- whole_number(entry[["next_offset"]])
    if (identical(entry[["more"]], TRUE) && !is.null(next_offset)) {
      text <- paste0(text, sprintf("The log goes on: ask again with %s--offset %s.\n", if (nzchar(part)) sprintf("--part %s ", part) else "", next_offset))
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
  reply <- check_request(settings, args[1], request_of(args[2], options))
  if (settings$json) say_raw(reply$data) else say(paste0(VALID, "\n"))
  0L
}

tell_submitted <- function(settings, answer, data, stream) {
  if (settings$json) {
    say_raw(data, stream)
  } else {
    links <- answer[["links"]]
    page <- if (is.list(links)) text_of(links[["web"]]) else ""
    say(paste0("job_id: ", answer[["job_id"]], "\n", if (nzchar(page)) paste0("The job was submitted and its page is ", page, "\n") else ""), stream)
  }
}

# The answer of a web server that shows published data: the table, and last of all the papers to cite.
tell_table <- function(settings, answer, data) {
  if (settings$json) {
    say_raw(data)
  } else {
    say(paste0(table_text(answer), "\n"))
    papers_to_cite(settings, answer[["citations"]])
  }
}

command_submit <- function(settings, args, options) {
  reply <- submit_request(settings, args[1], request_of(args[2], options))
  if (identical(reply$answer[["answered_at_once"]], TRUE)) {
    tell_table(settings, reply$answer, reply$data)
  } else {
    tell_submitted(settings, reply$answer, reply$data, stdout())
  }
  0L
}

# The query of a status request: how long to hold the answer, and which part of the log to give.
status_query <- function(options) {
  pieces <- character(0)
  if (!is.null(options[["--wait"]])) pieces <- c(pieces, paste0("wait=", options[["--wait"]]))
  if (!is.null(options[["--logs"]])) pieces <- c(pieces, "logs=true")
  for (pair in list(c("--part", "part"), c("--tail", "tail"), c("--offset", "offset"))) {
    if (!is.null(options[[pair[1]]])) pieces <- c(pieces, paste0(pair[2], "=", segment(options[[pair[1]]])))
  }
  if (length(pieces) > 0L) paste0("?", paste(pieces, collapse = "&")) else ""
}

command_status <- function(settings, args, options) {
  reply <- call_api(settings, "GET", job_path(args[1], status_query(options)))
  if (settings$json) say_raw(reply$data) else say(paste0(status_text(reply$answer), logs_text(reply$answer)))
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
      if (settings$json) say_raw(reply$data, stream) else {
        words <- words_of(answer)
        say(paste0(status, if (nzchar(words)) paste0(": ", words) else "", "\n"), stream)
      }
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
  request <- request_of(args[2], options)
  stream <- if (settings$json) stderr() else stdout()
  check_request(settings, server, request)
  say(paste0(VALID, "\n"), stream)
  reply <- submit_request(settings, server, request)
  if (identical(reply$answer[["answered_at_once"]], TRUE)) {
    tell_table(settings, reply$answer, reply$data)
    return(0L)
  }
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
