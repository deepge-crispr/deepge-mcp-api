#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Run the web servers of a DeepGE site from the command line, through the REST interface of the site.
#
# This file needs bash, curl and jq. Run it as `bash deepge.sh --help`. The Python, R and JavaScript versions in the folders beside this one
# have the same command line, say the same words and end with the same exit codes.
#
# What is said about an answer is made by jq and goes straight to the output, so that no byte of it changes on the way (a command
# substitution would cut the newlines at the end of a text).

set -u

DEFAULT_SITE=https://deepcrispr.info
HOLD=25 # seconds a status request asks the site to hold its answer: the most the site takes (the `wait` parameter of its schema)
PAUSE=5 # seconds to rest when the site answered a status request at once
DEFAULT_LIMIT=7200 # seconds that `wait` and `run` follow a job
TIMEOUT=60 # seconds one request may take; a status request that the site holds for up to HOLD seconds fits in it
DOWNLOAD_TIMEOUT=600 # seconds one file may take to download
UPLOAD_TIMEOUT=600 # seconds a request that carries files may take
FORM_ARGS=() # the parts of a request that carries files, as curl takes them
CLIENT=deepge-client

help_program() {
  cat <<'DEEPGE_HELP_TEXT'
deepge: run the web servers of a DeepGE site from the command line.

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
DEEPGE_HELP_TEXT
}

# the usage line, the options, the number of arguments and the help of each command
command_usage() {
  case $1 in
    servers) printf '%s\n' "deepge servers [--json]" ;;
    describe) printf '%s\n' "deepge describe <web_server> [--json]" ;;
    check) printf '%s\n' "deepge check <web_server> <inputs.json> [--file INPUT=PATH] [--json]" ;;
    submit) printf '%s\n' "deepge submit <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--json]" ;;
    status) printf '%s\n' "deepge status <job_id> [--wait SECONDS] [--logs] [--part ID] [--tail N] [--offset N] [--json]" ;;
    wait) printf '%s\n' "deepge wait <job_id> [--json]" ;;
    results) printf '%s\n' "deepge results <job_id> [--download DIR] [--force] [--json]" ;;
    cite) printf '%s\n' "deepge cite [<web_server> | --job <job_id>] [--json]" ;;
    run) printf '%s\n' "deepge run <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--download DIR] [--force] [--json]" ;;
  esac
}

command_options() {
  case $1 in
    servers) printf '%s' " --json " ;;
    describe) printf '%s' " --json " ;;
    check) printf '%s' " --json --file " ;;
    submit) printf '%s' " --json --file --offset --limit --find --sort-by --descending " ;;
    status) printf '%s' " --json --wait --logs --part --tail --offset " ;;
    wait) printf '%s' " --json " ;;
    results) printf '%s' " --json --download --force " ;;
    cite) printf '%s' " --json --job " ;;
    run) printf '%s' " --json --download --force --file --offset --limit --find --sort-by --descending " ;;
  esac
}

command_min() {
  case $1 in
    servers) printf '%s' 0 ;;
    describe) printf '%s' 1 ;;
    check) printf '%s' 2 ;;
    submit) printf '%s' 2 ;;
    status) printf '%s' 1 ;;
    wait) printf '%s' 1 ;;
    results) printf '%s' 1 ;;
    cite) printf '%s' 0 ;;
    run) printf '%s' 2 ;;
  esac
}

command_max() {
  case $1 in
    servers) printf '%s' 0 ;;
    describe) printf '%s' 1 ;;
    check) printf '%s' 2 ;;
    submit) printf '%s' 2 ;;
    status) printf '%s' 1 ;;
    wait) printf '%s' 1 ;;
    results) printf '%s' 1 ;;
    cite) printf '%s' 1 ;;
    run) printf '%s' 2 ;;
  esac
}

help_command() {
  case $1 in
    servers)
      cat <<'DEEPGE_HELP_TEXT'
List the web servers of the site: the id to use in the other commands, whether a program can run the web server, and what it
does.

With --json, print the answer of the site as it came.
DEEPGE_HELP_TEXT
      ;;
    describe)
      cat <<'DEEPGE_HELP_TEXT'
Show what a web server takes and gives, as the site describes them: its inputs and their options, its presets,
ready examples and the text the website shows about it.
The answer is JSON, printed as the site sent it. --json prints the same.
DEEPGE_HELP_TEXT
      ;;
    check)
      cat <<'DEEPGE_HELP_TEXT'
Check a request without submitting it. It says that the request is valid, or lists every input to correct. Nothing is submitted
and nothing is counted.

<inputs.json> holds the inputs of the web server as a JSON object, for example {"<input>": "<value>"}: "describe" lists the inputs and
gives ready examples. It may instead hold a whole request, {"inputs": {...}, "preset": "name"}, where "preset" is optional. Do not put "dry_run"
in the file.

--file INPUT=PATH sends the file PATH as the value of the file input INPUT, as a part of the request, up to the size the site takes.
Give it once for each file input. Without it, the value of a file input in <inputs.json> is what the file holds: its text, never its name
or its path. A request sent as JSON is held to a smaller size, so a large file goes with --file.

With --json, print the answer of the site as it came.
DEEPGE_HELP_TEXT
      ;;
    submit)
      cat <<'DEEPGE_HELP_TEXT'
Submit a job and print its job_id. A request that is wrong is refused with every input to correct, and costs nothing. Follow
the job with "wait" or "status".

<inputs.json> holds the inputs of the web server as a JSON object, for example {"<input>": "<value>"}: "describe" lists the inputs and
gives ready examples. It may instead hold a whole request, {"inputs": {...}, "preset": "name"}, where "preset" is optional. Do not put "dry_run"
in the file.

--file INPUT=PATH sends the file PATH as the value of the file input INPUT, as a part of the request, up to the size the site takes.
Give it once for each file input. Without it, the value of a file input in <inputs.json> is what the file holds: its text, never its name
or its path. A request sent as JSON is held to a smaller size, so a large file goes with --file.

A web server that shows published data answers at once with the table its search shows, and no job is run. --find TEXT keeps the rows
that hold TEXT, --sort-by COLUMN puts every row the search found in order of that column before any rows are taken (--descending: from
the highest), --offset N starts at row N (counted from 0) and --limit N gives at most N rows (100 unless asked, at most 10000). The
answer says which rows it holds and the --offset to ask again with.

With --json, print the answer of the site as it came.
DEEPGE_HELP_TEXT
      ;;
    status)
      cat <<'DEEPGE_HELP_TEXT'
Show where a job stands, once. With --wait, the site holds its answer for up to SECONDS while the job is not done. The exit
code is 5 when the job failed. A job_id may also be the id of an example of a web server, which "describe" lists under sample_outputs.

--logs also shows what the job printed, in any status: a job that is still running shows the lines so far. --tail N shows only the last N
lines, --offset N starts at line N (counted from 0), and --part ID shows the log of one part of a job in several parts. A log that is not
shown whole says the --offset to ask again with. Any of the three shows the log, with or without --logs; --tail and --offset do not go
together.

With --json, print the answer of the site as it came.
DEEPGE_HELP_TEXT
      ;;
    wait)
      cat <<'DEEPGE_HELP_TEXT'
Follow a job until it is done, printing its status each time it changes. The exit code is 5 when the job failed, and 6 when it
did not end within DEEPGE_WAIT_LIMIT seconds (the job keeps running; follow it again).

With --json, print the answer of the site as it came, each time the status changes.
DEEPGE_HELP_TEXT
      ;;
    results)
      cat <<'DEEPGE_HELP_TEXT'
Show the files of a job, the first lines of its tables and the papers to cite. With --download, write every file to DIR (made if
it is not there) under its own name. A file that is already there is not replaced unless --force is given. The papers to cite come
last: list them exactly as written.

With --json, print the answer of the site as it came; the papers to cite are in it.
DEEPGE_HELP_TEXT
      ;;
    cite)
      cat <<'DEEPGE_HELP_TEXT'
Show the papers to cite: those of DeepGE itself, of a web server, or of a job (the papers of its web server and those that the
options of the job add). List them exactly as written.

With --json, print the answer of the site as it came.
DEEPGE_HELP_TEXT
      ;;
    run)
      cat <<'DEEPGE_HELP_TEXT'
Check the request, submit it, wait for the job and show the results, ending with the papers to cite. It stops at the first step
that fails, with the exit code of that step.

<inputs.json> holds the inputs of the web server as a JSON object, for example {"<input>": "<value>"}: "describe" lists the inputs and
gives ready examples. It may instead hold a whole request, {"inputs": {...}, "preset": "name"}, where "preset" is optional. Do not put "dry_run"
in the file.

--file INPUT=PATH sends the file PATH as the value of the file input INPUT, as a part of the request, up to the size the site takes.
Give it once for each file input. Without it, the value of a file input in <inputs.json> is what the file holds: its text, never its name
or its path. A request sent as JSON is held to a smaller size, so a large file goes with --file.

A web server that shows published data answers at once with the table its search shows, and no job is run. --find TEXT keeps the rows
that hold TEXT, --sort-by COLUMN puts every row the search found in order of that column before any rows are taken (--descending: from
the highest), --offset N starts at row N (counted from 0) and --limit N gives at most N rows (100 unless asked, at most 10000). The
answer says which rows it holds and the --offset to ask again with. Such a web server has no job to follow: the table is shown at once and "run" ends there.

With --json, the steps are told on stderr and the results are printed as the site sent them.
DEEPGE_HELP_TEXT
      ;;
  esac
}

VALID='The request is valid. Nothing was submitted and nothing was counted.'

# The pieces jq programs are made of: what the answers are said to be in words.
JQ_DEFS='
def text: if type == "string" then . else "" end;
def obj: type == "object";
def whole: if type == "number" then ((if . < 0 then -((-.) | floor) else floor end) | tostring) else null end;
def lines($prefix): split("\n") | map($prefix + . + "\n") | add;
def pad($w): . as $s | $s + ([range(0; $w - ($s | length)) | " "] | join(""));
def parts_of($notes):
  [ (.parts | if type == "array" then .[] else empty end) | select(obj)
    | "  " + (.title | text) + ": " + (.status | text) + (if $notes and ((.note | text) != "") then " (" + .note + ")" else "" end) + "\n" ]
  | if length > 0 then "Parts:\n" + add else "" end;
def title_of: "Job " + (.job_id | text) + (if ((.web_server | text) != "") then " (" + .web_server + ")" else "" end) + ": " + (.status | text) + "\n";
def last_messages: (.log_tail | text) as $t | if $t != "" then "Last messages of the job:\n" + ($t | lines("  ")) else "" end;
def status_text:
  title_of
  + ((.message | text) | if . != "" then . + "\n" else "" end)
  + ((.note | text) | if . != "" then . + "\n" else "" end)
  + (if .results_ready == true and ((.results_deleted_after | text) != "") then "Results are kept until " + .results_deleted_after + ".\n" else "" end)
  + parts_of(false) + last_messages;
def results_text:
  . as $a
  | [ ($a.files | if type == "array" then .[] else empty end) | select(obj) ] as $files
  | title_of
  + (if $a.complete == false then "Not every part of the job has succeeded: these are the results of the parts that have.\n" else "" end)
  + (if (($a.results_deleted_after | text) != "") then "Results are kept until " + $a.results_deleted_after + ".\n" else "" end)
  + (if ($a.links | obj) and (($a.links.web | text) != "") then "Web page: " + $a.links.web + "\n" else "" end)
  + (if (($a.note | text) != "") then $a.note + "\n" else "" end)
  + ($a | parts_of(true))
  + (if ($files | length) > 0 then
       "\nFiles:\n"
       + ([ $files[] | "  " + (.name | text) + " (" + (.kind | text) + ((.size_bytes | whole) | if . != null then ", " + . + " bytes" else "" end) + ")\n" ] | add)
       + (if $a.more_files_than_listed == true then "The job left more files than are listed here.\n" else "" end)
     else "" end)
  + ([ $files[] | select((.preview | obj) and ((.preview.text | text) != ""))
       | "\n" + (.name | text) + ", first lines:\n" + (.preview.text | lines("  ")) + (if .preview.truncated == true then "  The table goes on.\n" else "" end) ] | add // "");
def servers_text:
  [ .web_servers[] | select(obj) | [(.id | text), (if .submittable == true then "yes" else "no" end), (.tagline | text)] ] as $rows
  | (([("Web server" | length)] + [$rows[][0] | length] | max) + 2) as $w
  | ("Web server" | pad($w)) + ("Can be run" | pad(12)) + "What it does\n"
    + ([ $rows[] | (.[0] | pad($w)) + (.[1] | pad(12)) + .[2] + "\n" ] | add // "");
def table_cell:
  if . == null then ""
  elif type == "boolean" then (if . then "true" else "false" end)
  elif type == "number" then (if . == floor and . < 1e15 and . > -1e15 then (floor | tostring) else tostring end)
  elif type == "string" then gsub("[\t\r\n]+"; " ")
  else tojson end;
def table_text:
  (.table | if obj then . else {} end) as $t
  | [ ($t.rows | if type == "array" then .[] else empty end) | select(type == "array") ] as $rows
  | ($t.offset | whole) as $offset
  | ($t.next_offset | whole) as $next
  | ((if ($t | has("matching_rows")) then $t.matching_rows else $t.total_rows end) | whole) as $total
  | (if ($rows | length) > 0 and $offset != null and $next != null and $total != null
       then "Rows " + ((($offset | tonumber) + 1) | tostring) + " to " + $next + " of " + $total + ".\n" else "" end)
  + (if $t.more == true and $next != null then "The table goes on: ask again with --offset " + $next + " for the next rows.\n" else "" end)
  + ((.note | text) | if . != "" then . + "\n" else "" end)
  + (($t.columns | if type == "array" then . else [] end) as $c | if ($c | length) > 0 then "\n" + ($c | map(table_cell) | join("\t")) + "\n" else "" end)
  + ([ $rows[] | (map(table_cell) | join("\t")) + "\n" ] | add // "");
def logs_text:
  [ (.logs | if type == "array" then .[] else empty end) | select(obj)
    | (.part | text) as $part
    | (if $part != "" then (((.title | text) | if . != "" then . else $part end) + " (" + (.status | text) + ")") else "the job" end) as $whose
    | (.offset | whole) as $offset | (.lines_shown | whole) as $shown | (.total_lines | whole) as $total
    | (if $offset != null and $shown != null and $total != null and ($shown | tonumber) > 0
         then ", lines " + ((($offset | tonumber) + 1) | tostring) + " to " + ((($offset | tonumber) + ($shown | tonumber)) | tostring) + " of " + $total
         else (if $total == null or $total == "0" then ", no lines yet" else "" end) end) as $where
    | "\nLog of " + $whose + $where + ":\n"
      + ((.text | text | sub("\n+$"; "")) | if . != "" then . + "\n" else "" end)
      + ((.next_offset | whole) as $next | if .more == true and $next != null then "The log goes on: ask again with " + (if $part != "" then "--part " + $part + " " else "" end) + "--offset " + $next + ".\n" else "" end) ]
  | add // "";
def citations_text($head):
  (if obj then . else {} end) as $c
  | $c.reference_list as $r
  | if ($r | type) == "string" and $r != "" then $head + " Please list these references exactly as written:\n\n" + $r + "\n"
    else ([ ($c.sections | if type == "array" then .[] else empty end) | select(obj) | .text | select(type == "string" and . != "") ]) as $t
      | $head + "\n" + (if ($t | length) > 0 then "\n" + ($t | join("\n\n")) + "\n" else "" end)
    end;
def refusal_text:
  (.error | if obj then . else {} end) as $e
  | ([ ($e.message | text) | select(. != "") ]
     + [ ($e.problems | if type == "array" then .[] else empty end) | select(obj)
         | ("  " + (.input | text) + ": " + (.message | text)),
           ((.options | if type == "array" and length > 0 then . else null end) as $o
            | if $o != null then
                ([$o[] | text]) as $shown
                | ((.options_total | whole) as $t | if $t != null then (($t | tonumber) - ($shown | length)) else 0 end) as $more
                | "    Options: " + ($shown | join(", ")) + (if $more > 0 then " and " + ($more | tostring) + " more" else "" end)
              else empty end) ])
  | join("\n") + "\n";
def file_lines:
  [ (.files | if type == "array" then .[] else empty end) | select(obj) ] | .[]
  | (.name | text) as $n
  | ($n | explode | any(. < 32 or . == 127)) as $control
  | ($n != "" and $n != "." and $n != ".." and ($n | contains("/") | not) and ($n | contains("\\") | not) and ($control | not)) as $ok
  | (if $ok then "1" else "0" end),
    ($n | explode | map(if . < 32 or . == 127 then 63 else . end) | implode),
    (.size_bytes | if type == "number" and . == floor then tostring else "" end),
    (.url | if type == "string" and (explode | any(. < 32 or . == 127) | not) then . else "" end);
'

# ---------------------------------------------------------------------------------------------------------------------------------
# Saying things

die() {
  printf '%s\n' "$2" >&2
  exit "$1"
}

not_the_api() { die 6 "The answer of $SITE is not what the DeepGE API gives (HTTP $1)."; }

emit() { if [ "$1" = err ]; then printf '%s' "$2" >&2; else printf '%s' "$2"; fi; }
emit_raw() { if [ "$1" = err ]; then printf '%s\n' "$2" >&2; else printf '%s\n' "$2"; fi; }

# The text a jq program makes of an answer, to the output as it is
jq_emit() { # jq_emit out|err JSON PROGRAM [jq options]
  local stream=$1 json=$2 program=$3
  shift 3
  if [ "$stream" = err ]; then printf '%s' "$json" | jq -j "$@" "$JQ_DEFS $program" >&2; else printf '%s' "$json" | jq -j "$@" "$JQ_DEFS $program"; fi
}

# One value of the answer as text, cut at its end by the shell (for a word, not for a text that must stay as it is)
jq_value() { printf '%s' "$1" | jq -r "$JQ_DEFS $2" 2>/dev/null; }

is_object() { printf '%s' "$1" | jq -e 'type == "object"' > /dev/null 2>&1; }

# ---------------------------------------------------------------------------------------------------------------------------------
# The command line

# Sets COMMAND, ARGS and the options OPT_*; the help of the program or of the command is shown here, a wrong line ends here.
parse_command_line() {
  if [ $# -eq 0 ]; then die 2 'No command given. Run "deepge --help" to see the commands.'; fi
  case $1 in --help | -h | help) help_program; exit 0 ;; esac
  COMMAND=$1
  shift
  case $COMMAND in
    servers | describe | check | submit | status | wait | results | cite | run) ;;
    *) die 2 "Unknown command '$COMMAND'. Run \"deepge --help\" to see the commands." ;;
  esac
  local arg
  for arg in "$@"; do
    if [ "$arg" = --help ] || [ "$arg" = -h ]; then
      printf 'Usage: %s\n\n' "$(command_usage "$COMMAND")"
      help_command "$COMMAND"
      exit 0
    fi
  done
  ARGS=()
  OPT_JSON=0 OPT_FORCE=0 OPT_LOGS=0 OPT_DESCENDING=0 OPT_WAIT='' OPT_DOWNLOAD='' OPT_JOB='' OPT_OFFSET='' OPT_LIMIT='' OPT_FIND='' OPT_SORT_BY='' OPT_PART='' OPT_TAIL=''
  OPT_FILES=()
  local token name value equals allowed
  allowed=$(command_options "$COMMAND")
  while [ $# -gt 0 ]; do
    token=$1
    shift
    if [ "${#token}" -gt 1 ] && [ "${token:0:1}" = - ]; then
      name=$token equals=0 value=
      if [ "${token:0:2}" = -- ] && [[ $token == *=* ]]; then
        name=${token%%=*} value=${token#*=} equals=1
      fi
      case $name in
        --json | --force | --logs | --descending | --wait | --download | --job | --file | --offset | --limit | --find | --sort-by | --part | --tail) ;;
        *) die 2 "Unknown option '$token'. Run \"deepge $COMMAND --help\" to see the options." ;;
      esac
      case $allowed in *" $name "*) ;; *) die 2 "'deepge $COMMAND' does not take $name." ;; esac
      case $name in
        --wait | --download | --job | --file | --offset | --limit | --find | --sort-by | --part | --tail)
          if [ $equals = 0 ]; then
            if [ $# -eq 0 ] || { [ "${#1}" -gt 1 ] && [ "${1:0:1}" = - ]; }; then die 2 "$name needs a value."; fi
            value=$1
            shift
          fi
          if [ -z "$value" ]; then die 2 "$name needs a value."; fi
          case $name in
            --wait) OPT_WAIT=$value ;;
            --download) OPT_DOWNLOAD=$value ;;
            --job) OPT_JOB=$value ;;
            --file) OPT_FILES+=("$value") ;;
            --offset) OPT_OFFSET=$value ;;
            --limit) OPT_LIMIT=$value ;;
            --find) OPT_FIND=$value ;;
            --sort-by) OPT_SORT_BY=$value ;;
            --part) OPT_PART=$value ;;
            --tail) OPT_TAIL=$value ;;
          esac
          ;;
        *)
          if [ $equals = 1 ]; then die 2 "$name takes no value."; fi
          case $name in --json) OPT_JSON=1 ;; --force) OPT_FORCE=1 ;; --logs) OPT_LOGS=1 ;; --descending) OPT_DESCENDING=1 ;; esac
          ;;
      esac
    else
      ARGS+=("$token")
    fi
  done
  local re='^[0-9]+(\.[0-9]+)?$'
  if [ "$OPT_FORCE" = 1 ] && [ -z "$OPT_DOWNLOAD" ]; then die 2 '--force goes with --download.'; fi
  if [ -n "$OPT_WAIT" ] && ! [[ $OPT_WAIT =~ $re ]]; then die 2 '--wait takes a number of seconds.'; fi
  if [ "$COMMAND" = cite ] && [ -n "$OPT_JOB" ] && [ ${#ARGS[@]} -gt 0 ]; then die 2 'Give a web server or --job, not both.'; fi
  re='^[0-9]+$'
  if [ -n "$OPT_OFFSET" ] && ! [[ $OPT_OFFSET =~ $re ]]; then die 2 '--offset takes a whole number.'; fi
  if [ -n "$OPT_LIMIT" ] && ! [[ $OPT_LIMIT =~ $re ]]; then die 2 '--limit takes a whole number.'; fi
  if [ -n "$OPT_TAIL" ] && ! [[ $OPT_TAIL =~ $re ]]; then die 2 '--tail takes a whole number.'; fi
  if [ -n "$OPT_TAIL" ] && [ -n "$OPT_OFFSET" ]; then die 2 'Give --tail or --offset, not both.'; fi
  if [ "$OPT_DESCENDING" = 1 ] && [ -z "$OPT_SORT_BY" ]; then die 2 '--descending goes with --sort-by.'; fi
  local given file_name file_path files_named=' '
  re='^[A-Za-z0-9_]+$'
  for given in ${OPT_FILES[@]+"${OPT_FILES[@]}"}; do
    file_name=${given%%=*} file_path=''
    if [[ $given == *=* ]]; then file_path=${given#*=}; fi
    if ! [[ $file_name =~ $re ]] || [ -z "$file_path" ]; then die 2 '--file takes INPUT=PATH: the name of the input that takes a file, and the file to send for it.'; fi
    case $files_named in *" $file_name "*) die 2 "--file names the input '$file_name' more than once." ;; esac
    files_named+="$file_name "
  done
  if [ ${#ARGS[@]} -lt "$(command_min "$COMMAND")" ]; then die 2 "Missing argument. Usage: $(command_usage "$COMMAND")"; fi
  if [ ${#ARGS[@]} -gt "$(command_max "$COMMAND")" ]; then die 2 "Too many arguments. Usage: $(command_usage "$COMMAND")"; fi
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The site and the requests to it

# Sets SITE, TOKEN and LIMIT from the environment; what is wrong with it ends the program.
load_settings() {
  if ! command -v curl > /dev/null 2>&1 || ! command -v jq > /dev/null 2>&1; then die 2 'This script needs curl and jq.'; fi
  local site=${DEEPGE_SITE-} re host authority scheme limit
  site=${site#"${site%%[![:space:]]*}"}
  site=${site%"${site##*[![:space:]]}"}
  [ -n "$site" ] || site=$DEFAULT_SITE
  while [[ $site == */ ]]; do site=${site%/}; done
  re='^(https?)://([^/?#]+)((/[^?#]*)?)$'
  if ! [[ $site =~ $re ]] || [[ ${BASH_REMATCH[2]} == *@* ]]; then
    die 2 "DEEPGE_SITE must be an address that starts with http:// or https://, such as https://deepcrispr.info, and holds no user name or password."
  fi
  scheme=${BASH_REMATCH[1]}
  authority=${BASH_REMATCH[2]}
  SITE=$site
  TOKEN=${DEEPGE_TOKEN-}
  if [[ $TOKEN == *$'\n'* || $TOKEN == *$'\r'* ]]; then die 2 'DEEPGE_TOKEN must be one line of text.'; fi
  re='^(\[[^]]*\]|[^:]*)'
  [[ $authority =~ $re ]]
  host=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')
  re='^127(\.[0-9]{1,3}){3}$'
  if [ -n "$TOKEN" ] && [ "$scheme" != https ] && [ "$host" != localhost ] && [ "$host" != '[::1]' ] && ! [[ $host =~ $re ]]; then
    die 2 "DEEPGE_TOKEN is not sent over an unencrypted connection to another computer. Use an address that starts with https:// as DEEPGE_SITE."
  fi
  limit=${DEEPGE_WAIT_LIMIT-}
  re='^[1-9][0-9]*$'
  if [ -n "$limit" ] && ! [[ $limit =~ $re ]]; then die 2 'DEEPGE_WAIT_LIMIT takes a whole number of seconds, greater than zero.'; fi
  LIMIT=${limit:-$DEFAULT_LIMIT}
}

# One request. Sets HTTP_STATUS and HTTP_BODY; a site that cannot be reached ends the program. A redirect is not followed: it would carry the
# request, and the token with it, to another address. The token goes to curl through a pipe, not on its command line.
http() { # http METHOD URL [BODY]
  local method=$1 url=$2 out rc escaped timeout=$TIMEOUT
  local -a args=(-q -sS --proto '=http,https' --connect-timeout 15 -X "$method" -A "$CLIENT" -H 'Accept: application/json' -H 'Expect:' -w $'\n%{http_code}')
  if [ $# -ge 3 ]; then
    if [ ${#FORM_ARGS[@]} -gt 0 ]; then
      args+=("${FORM_ARGS[@]}")
      timeout=$UPLOAD_TIMEOUT
    else
      args+=(-H 'Content-Type: application/json' --data-binary @-)
    fi
  fi
  args+=(--max-time "$timeout")
  if [ -n "$TOKEN" ]; then
    escaped=${TOKEN//\\/\\\\}
    escaped=${escaped//\"/\\\"}
    if [ $# -ge 3 ]; then
      out=$(printf '%s' "$3" | curl "${args[@]}" -K <(printf 'header = "Authorization: Bearer %s"\n' "$escaped") "$url" 2> /dev/null)
    else
      out=$(curl "${args[@]}" -K <(printf 'header = "Authorization: Bearer %s"\n' "$escaped") "$url" 2> /dev/null < /dev/null)
    fi
  elif [ $# -ge 3 ]; then
    out=$(printf '%s' "$3" | curl "${args[@]}" "$url" 2> /dev/null)
  else
    out=$(curl "${args[@]}" "$url" 2> /dev/null < /dev/null)
  fi
  rc=$?
  if [ $rc -ne 0 ]; then die 6 "Could not reach $SITE. Check the address and your internet connection."; fi
  HTTP_STATUS=${out##*$'\n'}
  HTTP_BODY=${out%$'\n'*}
}

# Say why the site did not take a request, in the words of the site where it has some, and end with the exit code of that kind of refusal.
refuse() {
  local status=$HTTP_STATUS message='' code='' job_status='' wait
  if is_object "$HTTP_BODY"; then
    message=$(jq_value "$HTTP_BODY" '(.error | if obj then (.message | text) else "" end)')
    code=$(jq_value "$HTTP_BODY" '(.error | if obj then (.code | text) else "" end)')
    job_status=$(jq_value "$HTTP_BODY" '(.error | if obj then (.job_status | text) else "" end)')
    if [ "$OPT_JSON" = 1 ]; then printf '%s\n' "$HTTP_BODY"; fi
  fi
  if [ "${status:0:1}" = 3 ]; then
    die 6 "The site answered HTTP $status and sent the request on to another address. Set DEEPGE_SITE to the address the site is published at."
  fi
  if [ "$status" = 401 ]; then
    if [ -n "$message" ]; then printf '%s\n' "$message" >&2; fi
    if [ -n "$TOKEN" ]; then
      die 7 "The token in DEEPGE_TOKEN was not accepted by $SITE. Set it to a current access token."
    fi
    die 7 "Set DEEPGE_TOKEN to an access token for $SITE."
  fi
  wait=$(jq_value "$HTTP_BODY" '(.error | if obj then (.retry_after_seconds | whole) else null end) // empty')
  if [ "$status" = 429 ] || { [ "$status" = 503 ] && [ -n "$wait" ]; }; then
    if [ -n "$wait" ]; then
      die 4 "${message:-A limit refused the request.}"$'\n'"Wait $wait seconds. This program does not retry by itself."
    fi
    die 4 "${message:-A limit refused the request.}"$'\n'"Wait before trying again. This program does not retry by itself."
  fi
  if { [ "$status" = 400 ] || [ "$status" = 413 ]; } && [ -n "$message" ]; then die 3 "$message"; fi
  if [ "$status" = 422 ] && [ "$code" = invalid_inputs ]; then
    jq_emit err "$HTTP_BODY" refusal_text
    exit 3
  fi
  if [ "$status" = 409 ] && [ "$code" = results_not_ready ] && [ "$job_status" = failed ]; then
    die 5 "${message:-This job has no results because it failed.}"
  fi
  if [ -n "$message" ]; then die 6 "The site answered HTTP $status: $message"; fi
  die 6 "The site answered HTTP $status."
}

# One request to the REST interface; the answer is in HTTP_BODY, and a refusal ends the program with its exit code.
api() { # api METHOD PATH EXPECTED_STATUS [BODY]
  local method=$1 path=$2 expect=$3
  if [ $# -ge 4 ]; then http "$method" "$SITE/api/v1/$path" "$4"; else http "$method" "$SITE/api/v1/$path"; fi
  if [ "${HTTP_STATUS:0:1}" = 2 ]; then
    if ! is_object "$HTTP_BODY"; then not_the_api "$HTTP_STATUS"; fi
    case " $expect " in *" $HTTP_STATUS "*) ;; *) not_the_api "$HTTP_STATUS" ;; esac
    return 0
  fi
  refuse
}

# Every byte but a letter, a digit and _ . - ~ is written as %XX
segment() {
  local LC_ALL=C text=$1 out='' c encoded i
  for ((i = 0; i < ${#text}; i++)); do
    c=${text:i:1}
    case $c in
      [A-Za-z0-9_.~-]) out+=$c ;;
      *) printf -v encoded '%%%02X' "'$c"; out+=$encoded ;;
    esac
  done
  printf '%s' "$out"
}

job_path() { printf 'jobs/%s%s' "$(segment "$1")" "${2-}"; }

# ---------------------------------------------------------------------------------------------------------------------------------
# The request: the text of the file goes into the body as it is, so that a number is sent as it was written

# Sets REQUEST_TEXT and REQUEST_WHOLE (1 when the file holds a whole request, with "inputs", rather than the inputs alone).
read_request() {
  local path=$1 text
  if ! text=$(cat -- "$path" 2> /dev/null); then die 2 "The file $path cannot be read."; fi
  text=${text#$'\xEF\xBB\xBF'}
  if command -v iconv > /dev/null 2>&1 && ! printf '%s' "$text" | iconv -f UTF-8 -t UTF-8 > /dev/null 2>&1; then
    die 2 "The file $path does not hold valid JSON."
  fi
  if ! printf '%s' "$text" | jq -e -s 'length == 1' > /dev/null 2>&1; then die 2 "The file $path does not hold valid JSON."; fi
  if ! printf '%s' "$text" | jq -e 'type == "object"' > /dev/null 2>&1; then
    die 2 "The file $path must hold a JSON object: the inputs of the web server, or a whole request with \"inputs\" and optionally \"preset\"."
  fi
  if [ "$(printf '%s' "$text" | jq -r 'has("dry_run")')" = true ]; then
    die 2 "The file $path has a \"dry_run\" entry. Remove it: \"check\" never submits, and \"submit\" always does."
  fi
  REQUEST_WHOLE=0
  if [ "$(printf '%s' "$text" | jq -r 'if (.inputs | type) == "object" and ((keys - ["inputs", "preset"]) | length) == 0 then "whole" else "inputs" end')" = whole ]; then REQUEST_WHOLE=1; fi
  REQUEST_TEXT=${text%"${text##*[![:space:]]}"}
}

# The files to send as parts of the request, each checked to be readable; one that is not ends the program.
read_files() {
  local given file_path
  FILE_NAMES=() FILE_PATHS=()
  for given in ${OPT_FILES[@]+"${OPT_FILES[@]}"}; do
    file_path=${given#*=}
    if [ -d "$file_path" ] || [ ! -r "$file_path" ]; then die 2 "The file $file_path cannot be read."; fi
    FILE_NAMES+=("${given%%=*}") FILE_PATHS+=("$file_path")
  done
}

# Sets REQUEST_BODY: the request with the rows asked for, as a dry run (1) or as a submission (0); and FORM_ARGS, the parts of the request, when
# there are files to send.
request_body() {
  local trimmed pieces='' index file_path base escaped
  if [ -n "$OPT_OFFSET" ] && [ "$COMMAND" != status ]; then pieces+="\"offset\":$((10#$OPT_OFFSET))"; fi
  if [ -n "$OPT_LIMIT" ]; then pieces+="${pieces:+,}\"limit\":$((10#$OPT_LIMIT))"; fi
  if [ -n "$OPT_FIND" ]; then pieces+="${pieces:+,}\"find\":$(printf '%s' "$OPT_FIND" | jq -Rs .)"; fi
  if [ -n "$OPT_SORT_BY" ]; then pieces+="${pieces:+,}\"sort_by\":$(printf '%s' "$OPT_SORT_BY" | jq -Rs .)"; fi
  if [ "$OPT_DESCENDING" = 1 ]; then pieces+="${pieces:+,}\"descending\":true"; fi
  if [ "$1" = 1 ]; then pieces+="${pieces:+,}\"dry_run\":true"; fi
  if [ "$REQUEST_WHOLE" = 1 ]; then
    if [ -n "$pieces" ]; then
      trimmed=${REQUEST_TEXT%\}}
      trimmed=${trimmed%"${trimmed##*[![:space:]]}"}
      REQUEST_BODY="$trimmed,$pieces}"
    else
      REQUEST_BODY=$REQUEST_TEXT
    fi
  elif [ -n "$pieces" ]; then
    REQUEST_BODY="{\"inputs\":$REQUEST_TEXT,$pieces}"
  else
    REQUEST_BODY="{\"inputs\":$REQUEST_TEXT}"
  fi
  FORM_ARGS=()
  if [ ${#FILE_NAMES[@]} -gt 0 ]; then
    FORM_ARGS=(-F 'request=<-;type=application/json')
    for ((index = 0; index < ${#FILE_NAMES[@]}; index++)); do
      file_path=${FILE_PATHS[index]}
      base=${file_path##*/}
      base=${base//[$'\r\n"']/_}
      escaped=${file_path//\\/\\\\}
      escaped=${escaped//\"/\\\"}
      FORM_ARGS+=(-F "${FILE_NAMES[index]}=@\"$escaped\";type=application/octet-stream;filename=\"$base\"")
    done
  fi
}

# A dry run of the request: a request that is not valid ends the program with 3 and every input to correct.
check_request() { # check_request WEB_SERVER
  request_body 1
  api POST "workflows/$(segment "$1")/jobs" 200 "$REQUEST_BODY"
  if [ "$(jq_value "$HTTP_BODY" '(.valid == true) and (.dry_run == true)')" != true ]; then not_the_api 200; fi
}

# Sets JOB_ID, or ANSWERED_AT_ONCE (1) for the table of a web server that shows published data
submit_request() { # submit_request WEB_SERVER
  request_body 0
  api POST "workflows/$(segment "$1")/jobs" "200 202" "$REQUEST_BODY"
  JOB_ID=$(jq_value "$HTTP_BODY" '.job_id | text')
  ANSWERED_AT_ONCE=0
  if [ -n "$JOB_ID" ]; then return 0; fi
  if [ "$(jq_value "$HTTP_BODY" '(.answered_at_once == true) and (.table | obj)')" = true ]; then
    ANSWERED_AT_ONCE=1
    return 0
  fi
  not_the_api 202
}

# ---------------------------------------------------------------------------------------------------------------------------------
# What is said about the answers

# The last words of an answer with results: the papers to cite, as the site wrote them, byte for byte.
papers_to_cite() { # papers_to_cite JSON JQ_PATH_OF_THE_BLOCK
  local block
  block=$(printf '%s' "$1" | jq -c "$2")
  printf '%s' "$block" | jq -j --arg head "The results were produced with DeepGE ($SITE)." "$JQ_DEFS"' citations_text($head)'
}

saved_text() { # saved_text FOLDER PATH...
  local folder=$1 path
  shift
  printf 'Saved %d file%s to %s:\n' $# "$([ $# -eq 1 ] || printf s)" "$folder"
  for path in "$@"; do printf '  %s\n' "$path"; done
}

# The answer of a web server that shows published data: the table, and last of all the papers to cite.
tell_table() {
  if [ "$OPT_JSON" = 1 ]; then
    printf '%s\n' "$HTTP_BODY"
  else
    jq_emit out "$HTTP_BODY" table_text
    printf '\n'
    papers_to_cite "$HTTP_BODY" .citations
  fi
}

tell_submitted() { # tell_submitted out|err
  if [ "$OPT_JSON" = 1 ]; then
    emit_raw "$1" "$HTTP_BODY"
  else
    jq_emit "$1" "$HTTP_BODY" '"job_id: " + (.job_id | text) + "\n" + ((.message | text) | if . != "" then . + "\n" else "" end)'
  fi
}

# ---------------------------------------------------------------------------------------------------------------------------------
# Writing the files of a job to a folder

# Write every file of the results in JSON to FOLDER under its own name; each file is written whole or not at all. Everything is checked before
# anything is written. Sets SAVED (the paths written) and, when the writing stopped, FAIL_CODE and FAIL_MESSAGE.
download_files() { # download_files JSON FOLDER FORCE
  local json=$1 folder=$2 force=$3 valid shown size url base seen=$'\n' index name target part result rc status written re ok
  local -a names=() sizes=() urls=() targets=()
  SAVED=() FAIL_CODE='' FAIL_MESSAGE=''
  base=$folder
  while [[ $base == */ ]]; do base=${base%/}; done
  while IFS= read -r valid && IFS= read -r shown && IFS= read -r size && IFS= read -r url; do
    if [ "$valid" != 1 ]; then
      FAIL_CODE=6 FAIL_MESSAGE="The site gave a file name that cannot be written safely: $shown. Nothing was written."
      return 0
    fi
    case $seen in
      *$'\n'"$shown"$'\n'*)
        FAIL_CODE=6 FAIL_MESSAGE="The site listed the file name $shown more than once. Nothing was written."
        return 0
        ;;
    esac
    seen+="$shown"$'\n'
    names+=("$shown") sizes+=("$size") urls+=("$url") targets+=("$base/$shown")
  done < <(printf '%s' "$json" | jq -r "$JQ_DEFS"' file_lines')
  if [ "$force" != 1 ]; then
    local found=''
    for target in ${targets[@]+"${targets[@]}"}; do
      if [ -e "$target" ] || [ -L "$target" ]; then found+="$target already exists."$'\n'; fi
    done
    if [ -n "$found" ]; then
      FAIL_CODE=2 FAIL_MESSAGE="${found}Nothing was written. Use --force to replace existing files, or choose another folder."
      return 0
    fi
  fi
  if ! mkdir -p -- "$folder" 2> /dev/null; then
    FAIL_CODE=2 FAIL_MESSAGE="The folder $folder cannot be created."
    return 0
  fi
  for ((index = 0; index < ${#names[@]}; index++)); do
    name=${names[index]} size=${sizes[index]} url=${urls[index]} target=${targets[index]}
    if [[ $url == /* ]]; then url=$SITE$url; fi
    re='^https?://'
    if ! [[ $url =~ $re ]]; then
      FAIL_CODE=6 FAIL_MESSAGE="The file $name has no address to download it from."
      return 0
    fi
    part=$base/.$name.part
    result=$(curl -q -sS --proto '=http,https' --connect-timeout 15 --max-time "$DOWNLOAD_TIMEOUT" -A "$CLIENT" -H 'Expect:' -o "$part" -w '%{http_code} %{size_download}' "$url" 2> /dev/null < /dev/null)
    rc=$?
    ok=0 status=''
    if [ $rc -eq 0 ]; then
      status=${result%% *} written=${result##* }
      if [ "$status" = 200 ] && { [ -z "$size" ] || [ "$written" = "$size" ]; }; then
        if [ -L "$target" ]; then rm -f -- "$target"; fi
        if [ ! -d "$target" ] && mv -f -- "$part" "$target" 2> /dev/null; then ok=1; fi
      fi
    fi
    if [ $ok = 1 ]; then
      SAVED+=("$target")
      continue
    fi
    rm -f -- "$part"
    FAIL_CODE=6 FAIL_MESSAGE="The file $name could not be downloaded$([ -n "$status" ] && [ "$status" != 200 ] && printf ' (HTTP %s)' "$status")."
    return 0
  done
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The commands

command_servers() {
  api GET workflows 200
  if [ "$OPT_JSON" = 1 ]; then
    printf '%s\n' "$HTTP_BODY"
    return 0
  fi
  if ! printf '%s' "$HTTP_BODY" | jq -e '.web_servers | type == "array"' > /dev/null 2>&1; then not_the_api 200; fi
  jq_emit out "$HTTP_BODY" servers_text
  return 0
}

command_describe() {
  api GET "workflows/$(segment "${ARGS[0]}")" 200
  printf '%s\n' "$HTTP_BODY"
  return 0
}

command_check() {
  read_request "${ARGS[1]}"
  read_files
  check_request "${ARGS[0]}"
  if [ "$OPT_JSON" = 1 ]; then printf '%s\n' "$HTTP_BODY"; else printf '%s\n' "$VALID"; fi
  return 0
}

command_submit() {
  read_request "${ARGS[1]}"
  read_files
  submit_request "${ARGS[0]}"
  if [ "$ANSWERED_AT_ONCE" = 1 ]; then tell_table; else tell_submitted out; fi
  return 0
}

# The query of a status request: how long to hold the answer, and which part of the log to give.
status_query() {
  local query=''
  if [ -n "$OPT_WAIT" ]; then query+="${query:+&}wait=$OPT_WAIT"; fi
  if [ "$OPT_LOGS" = 1 ]; then query+="${query:+&}logs=true"; fi
  if [ -n "$OPT_PART" ]; then query+="${query:+&}part=$(segment "$OPT_PART")"; fi
  if [ -n "$OPT_TAIL" ]; then query+="${query:+&}tail=$(segment "$OPT_TAIL")"; fi
  if [ -n "$OPT_OFFSET" ]; then query+="${query:+&}offset=$(segment "$OPT_OFFSET")"; fi
  printf '%s' "${query:+?}$query"
}

command_status() {
  api GET "$(job_path "${ARGS[0]}" "$(status_query)")" 200
  if [ "$OPT_JSON" = 1 ]; then printf '%s\n' "$HTTP_BODY"; else jq_emit out "$HTTP_BODY" 'status_text + logs_text'; fi
  if [ "$(jq_value "$HTTP_BODY" '.status | text')" = failed ]; then return 5; fi
  return 0
}

# Follow a job until it is done, telling its status each time it changes. A job that failed ends the program with 5, one that goes on too long with 6.
follow() { # follow JOB_ID out|err
  local job=$1 stream=$2 started=$SECONDS last='' seen_one=0 remaining asked hold status
  while :; do
    remaining=$((LIMIT - (SECONDS - started)))
    if [ $remaining -le 0 ]; then die 6 "The job did not end within $LIMIT seconds. It keeps running on the site. Follow it again with \"wait\"."; fi
    asked=$SECONDS
    hold=$((remaining < HOLD ? remaining : HOLD))
    api GET "$(job_path "$job" "?wait=$hold")" 200
    status=$(jq_value "$HTTP_BODY" '.status | text')
    if [ $seen_one = 0 ] || [ "$status" != "$last" ]; then
      if [ "$OPT_JSON" = 1 ]; then emit_raw "$stream" "$HTTP_BODY"; else jq_emit "$stream" "$HTTP_BODY" '(.status | text) + ": " + (.message | text) + "\n"'; fi
      last=$status seen_one=1
    fi
    if [ "$(jq_value "$HTTP_BODY" '.done == true')" = true ]; then
      if [ "$status" = failed ]; then
        if [ "$OPT_JSON" != 1 ]; then jq_emit "$stream" "$HTTP_BODY" last_messages; fi
        exit 5
      fi
      return 0
    fi
    if [ $((SECONDS - asked)) -lt 1 ]; then
      hold=$((LIMIT - (SECONDS - started)))
      sleep $((hold < PAUSE ? (hold > 0 ? hold : 0) : PAUSE))
    fi
  done
}

command_wait() {
  follow "${ARGS[0]}" out
  return 0
}

# The results of a job: what the site lists, the files written when asked, and last of all the papers to cite.
show_results() { # show_results JOB_ID
  local json
  api GET "$(job_path "$1" /results)" 200
  json=$HTTP_BODY
  SAVED=() FAIL_CODE='' FAIL_MESSAGE=''
  if [ -n "$OPT_DOWNLOAD" ]; then download_files "$json" "$OPT_DOWNLOAD" "$OPT_FORCE"; fi
  if [ "$OPT_JSON" = 1 ]; then
    printf '%s\n' "$json"
    if [ ${#SAVED[@]} -gt 0 ]; then saved_text "$OPT_DOWNLOAD" "${SAVED[@]}" >&2; fi
  else
    jq_emit out "$json" results_text
    if [ ${#SAVED[@]} -gt 0 ]; then
      printf '\n'
      saved_text "$OPT_DOWNLOAD" "${SAVED[@]}"
    fi
    printf '\n'
    papers_to_cite "$json" .citations
  fi
  if [ -n "$FAIL_CODE" ]; then die "$FAIL_CODE" "$FAIL_MESSAGE"; fi
  return 0
}

command_results() {
  show_results "${ARGS[0]}"
  return 0
}

command_cite() {
  local path=.
  if [ -n "$OPT_JOB" ]; then
    api GET "$(job_path "$OPT_JOB" /citations)" 200
  elif [ ${#ARGS[@]} -gt 0 ]; then
    api GET "workflows/$(segment "${ARGS[0]}")/citations" 200
  else
    api GET '' 200
    path=.citations
  fi
  if [ "$OPT_JSON" = 1 ]; then printf '%s\n' "$HTTP_BODY"; else papers_to_cite "$HTTP_BODY" "$path"; fi
  return 0
}

command_run() {
  local stream=out
  if [ "$OPT_JSON" = 1 ]; then stream=err; fi
  read_request "${ARGS[1]}"
  read_files
  check_request "${ARGS[0]}"
  emit "$stream" "$VALID"$'\n'
  submit_request "${ARGS[0]}"
  if [ "$ANSWERED_AT_ONCE" = 1 ]; then
    tell_table
    return 0
  fi
  tell_submitted "$stream"
  follow "$JOB_ID" "$stream"
  show_results "$JOB_ID"
  return 0
}

main() {
  parse_command_line "$@"
  load_settings
  case $COMMAND in
    servers) command_servers ;;
    describe) command_describe ;;
    check) command_check ;;
    submit) command_submit ;;
    status) command_status ;;
    wait) command_wait ;;
    results) command_results ;;
    cite) command_cite ;;
    run) command_run ;;
  esac
}

main "$@"
exit $?
