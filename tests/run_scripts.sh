#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Try the scripts of the kit against a DeepGE site: a compact matrix, for each language that is installed, with one PASS, FAIL or SKIP line a case.
#
#   tests/run_scripts.sh [--really] SITE_ADDRESS
#
# The cases that submit a job (and the real jobs they make) run only against this computer (localhost, 127.x.x.x or [::1]), such as the local
# site of the DeepGE repository started with `python tests/local_instance.py`. Against any other address only reads run, and the rest is
# skipped. --really lets the job cases run against another address: never use it on the public site, whose jobs are real work for real people.
#
# A site with room for many jobs a minute runs every job case. A site that runs with its own, smaller limit cannot, so the job cases are
# skipped and the limit is tried instead: checks are shown to cost nothing, the limit is used up, and every language is shown to stop at
# once with exit code 4. Start the local site with RATE_LIMITS set high for the first kind, and
# without it for the second.
#
# The programs are found on the PATH: python3 for Python, Rscript (with httr2 and jsonlite) for R, node for JavaScript and pwsh (PowerShell 7),
# or else powershell (Windows PowerShell 5.1), for PowerShell; sh, curl and jq are needed by the Shell version, and bash, curl and jq by this test. A language
# that is not installed is skipped. The Shell version runs under sh; DEEPGE_TEST_SH names another shell to run it under, such as `dash`, `bash --posix`
# or `busybox sh`. The exit code is 1 when a case failed.
set -u

REALLY=0
if [ "${1-}" = --really ]; then
  REALLY=1
  shift
fi
BASE=${1-}
if [ $# -ne 1 ] || [[ $BASE != http://* && $BASE != https://* ]]; then
  echo "Usage: tests/run_scripts.sh [--really] SITE_ADDRESS   (for example http://127.0.0.1:8008)" >&2
  exit 2
fi
for tool in curl jq; do
  command -v $tool > /dev/null 2>&1 || {
    echo "This test needs $tool." >&2
    exit 2
  }
done
BASE=${BASE%/}
KIT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# whether the address is this computer: the host, exactly
re='^https?://([^/?#]+)'
[[ $BASE =~ $re ]]
authority=${BASH_REMATCH[1]-}
re='^(\[[^]]*\]|[^:]*)'
[[ $authority =~ $re ]]
host=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')
re='^127(\.[0-9]{1,3}){3}$'
SUBMIT=0
if [ "$host" = localhost ] || [ "$host" = '[::1]' ] || [[ $host =~ $re ]] || [ $REALLY = 1 ]; then SUBMIT=1; fi

FAILS=0
pass() { echo "PASS $1 $2${3:+: $3}"; }
fail() {
  echo "FAIL $1 $2${3:+: $3}"
  FAILS=$((FAILS + 1))
}
skip() { echo "SKIP $1 $2${3:+: $3}"; }

unset DEEPGE_TOKEN DEEPGE_WAIT_LIMIT
export DEEPGE_SITE=$BASE

# the languages that can run here
LANGS=()
if command -v python3 > /dev/null 2>&1; then LANGS+=(python); else skip python all "python3 is not installed"; fi
LANGS+=(shell)
if command -v Rscript > /dev/null 2>&1 && Rscript -e 'quit(status = !all(vapply(c("httr2", "jsonlite"), requireNamespace, TRUE, quietly = TRUE)))' > /dev/null 2>&1; then
  LANGS+=(r)
else
  skip r all "Rscript with httr2 and jsonlite is not installed"
fi
if command -v node > /dev/null 2>&1 && node -e 'process.exit(typeof fetch === "function" ? 0 : 1)' > /dev/null 2>&1; then
  LANGS+=(js)
else
  skip js all "node with fetch is not installed"
fi
POWERSHELL=''
for candidate in pwsh powershell; do
  if command -v "$candidate" > /dev/null 2>&1 && "$candidate" -NoProfile -Command "if (\$PSVersionTable.PSVersion -ge [version]'5.1') { exit 0 } else { exit 1 }" > /dev/null 2>&1; then
    POWERSHELL=$candidate
    break
  fi
done
if [ -n "$POWERSHELL" ]; then
  LANGS+=(powershell)
else
  skip powershell all "pwsh (PowerShell 7) or powershell (Windows PowerShell 5.1) is not installed"
fi

# DEEPGE_TEST_ONLY="python r" tries only the languages named: python, shell, r, js and powershell
if [ -n "${DEEPGE_TEST_ONLY-}" ]; then
  KEPT=()
  for l in "${LANGS[@]}"; do case " $DEEPGE_TEST_ONLY " in *" $l "*) KEPT+=("$l") ;; esac; done
  LANGS=("${KEPT[@]}")
fi

command_of() {
  case $1 in
    python) CMD=(python3 "$KIT/scripts/python/deepge.py") ;;
    shell) CMD=(${DEEPGE_TEST_SH:-sh} "$KIT/scripts/shell/deepge.sh") ;;
    r) CMD=(Rscript "$KIT/scripts/r/deepge.R") ;;
    js) CMD=(node "$KIT/scripts/javascript/deepge.mjs") ;;
    powershell) CMD=("$POWERSHELL" -NoProfile -ExecutionPolicy Bypass -File "$KIT/scripts/powershell/deepge.ps1") ;;
  esac
}

# run LANGUAGE CASE EXPECTED_EXIT ARGS...: the output is left in $WORK/out and $WORK/err; true when the exit code was the expected one
run() {
  local lang=$1 name=$2 want=$3 got
  shift 3
  command_of "$lang"
  "${CMD[@]}" "$@" > "$WORK/out" 2> "$WORK/err" < /dev/null
  got=$?
  if [ "$got" = "$want" ]; then pass "$lang" "$name"; else fail "$lang" "$name" "exit $got, wanted $want"; fi
  [ "$got" = "$want" ]
}
# said LANGUAGE CASE out|err PATTERN: a line of the output is as expected
said() { if grep -q -- "$4" "$WORK/$3"; then pass "$1" "$2"; else fail "$1" "$2" "no line like $4 in $3"; fi; }
# unsaid LANGUAGE CASE STREAM PATTERN: no line of the output (out or err) is like the pattern
unsaid() { if grep -q -- "$4" "$WORK/$3"; then fail "$1" "$2" "a line like $4 is in $3"; else pass "$1" "$2"; fi; }
# same LANGUAGE CASE FILE FILE: the same bytes
same() { if cmp -s "$3" "$4"; then pass "$1" "$2"; else fail "$1" "$2" "not the same bytes"; fi; }
# isjson LANGUAGE CASE JQ_CONDITION: the output is JSON and the condition holds
isjson() { if jq -e "$3" "$WORK/out" > /dev/null 2>&1; then pass "$1" "$2"; else fail "$1" "$2" "the output is not the JSON expected"; fi; }
# The line that says what the sentence for the Methods section of a paper is, as the five scripts print it before the sentence
METHODS_LEAD="A sentence for the Methods section of a paper, where each number is a reference's place in the list below:"
# sentence_before_papers LANGUAGE CASE FILE: when the site gives a sentence for the Methods section of a paper (SENTENCE holds it), the output
# ends with the block the documents of the kit show: the line that says what the sentence is, a blank line, the sentence, a blank line, the line
# that heads the papers, a blank line and the papers (REFS holds them)
sentence_before_papers() {
  if [ ! -s "$WORK/sentence" ]; then skip "$1" "$2" "this site gives no sentence for the Methods section"; return; fi
  {
    printf '%s\n\n' "$METHODS_LEAD"
    cat "$WORK/sentence"
    printf '\n\nThe results were produced with DeepGE (%s). Please list these references exactly as written:\n\n' "$BASE"
    cat "$WORK/refs"
  } > "$WORK/block"
  tail -c "$(wc -c < "$WORK/block")" "$WORK/$3" > "$WORK/tail_block"
  same "$1" "$2" "$WORK/block" "$WORK/tail_block"
}
# ends_with_papers LANGUAGE CASE FILE: the output ends with the papers to cite, as the site gave them (REFS holds them), with the sentence
# for the Methods section of a paper before them when the site gives one
ends_with_papers() {
  tail -c "$(wc -c < "$WORK/refs")" "$WORK/$3" > "$WORK/tail"
  same "$1" "$2" "$WORK/refs" "$WORK/tail"
  sentence_before_papers "$1" "${2}_and_the_sentence_before_them" "$3"
}
# fetch_refs ROUTE BLOCK: the papers of a route of the site, as the site gave them, with the closing newline the scripts add, and its sentence
# for the Methods section of a paper. BLOCK is the jq path of the block of papers in the answer: empty when the answer is the block, and
# .citations when the answer holds it
fetch_refs() {
  curl -sS "$BASE/api/v1/$1" > "$WORK/answer"
  jq -j "$2.reference_list" "$WORK/answer" > "$WORK/refs"
  printf '\n' >> "$WORK/refs"
  jq -j "$2.methods_sentence // empty" "$WORK/answer" > "$WORK/sentence"
}

# a web server that can be run, and a request for it that is valid (found with a direct dry run: this checks and submits nothing)
SERVER='' REQUEST=$WORK/request.json
find_request() {
  local id
  for id in $(curl -sS "$BASE/api/v1/workflows" | jq -r '.web_servers[] | select(.submittable == true and .answers_at_once != true) | .id' | head -n 8); do
    curl -sS "$BASE/api/v1/workflows/$id" | jq -c '.examples[0].inputs // empty' > "$REQUEST"
    [ -s "$REQUEST" ] || continue
    if [ "$(curl -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d "{\"inputs\": $(cat "$REQUEST"), \"dry_run\": true}" "$BASE/api/v1/workflows/$id/jobs")" = 200 ]; then
      SERVER=$id
      return 0
    fi
  done
  return 1
}

# a web server that shows published data and a search for it that finds rows (a read: nothing is submitted, no job is made)
LOOKUP='' LOOKUP_REQUEST=$WORK/lookup.json LOOKUP_COLUMN=''
find_lookup() {
  local id
  for id in $(curl -sS "$BASE/api/v1/workflows" | jq -r '.web_servers[] | select(.answers_at_once == true) | .id' | head -n 4); do
    curl -sS "$BASE/api/v1/workflows/$id" | jq -c '.examples[0].inputs // empty' > "$LOOKUP_REQUEST"
    [ -s "$LOOKUP_REQUEST" ] || continue
    if [ "$(curl -sS -H 'Content-Type: application/json' -d "{\"inputs\": $(cat "$LOOKUP_REQUEST"), \"limit\": 2}" "$BASE/api/v1/workflows/$id/jobs" | jq -r '.table.rows | length')" = 2 ]; then
      LOOKUP=$id
      LOOKUP_COLUMN=$(curl -sS -H 'Content-Type: application/json' -d "{\"inputs\": $(cat "$LOOKUP_REQUEST"), \"limit\": 1}" "$BASE/api/v1/workflows/$id/jobs" | jq -r '.table.columns[0]')
      return 0
    fi
  done
  return 1
}

# the papers a search answers with, as the site gave them, with the closing newline the scripts add
fetch_lookup_refs() {
  curl -sS -H 'Content-Type: application/json' -d "{\"inputs\": $(cat "$LOOKUP_REQUEST"), \"limit\": 2}" "$BASE/api/v1/workflows/$LOOKUP/jobs" > "$WORK/answer"
  jq -j '.citations.reference_list' "$WORK/answer" > "$WORK/refs"
  printf '\n' >> "$WORK/refs"
  jq -j '.citations.methods_sentence // empty' "$WORK/answer" > "$WORK/sentence"
}

cases_cli() {
  local l=$1 saved=$DEEPGE_SITE
  run "$l" help 0 --help && said "$l" help_text out '^Usage: deepge <command>'
  run "$l" help_short 0 -h
  run "$l" help_of_a_command 0 check --help
  run "$l" no_command 2
  run "$l" unknown_command 2 frobnicate
  run "$l" unknown_option 2 servers --bogus
  run "$l" missing_argument 2 check
  export DEEPGE_SITE=http://127.0.0.1:9
  run "$l" unreachable 6 servers && said "$l" unreachable_words err '^Could not reach '
  export DEEPGE_SITE=$saved
}

cases_read() {
  local l=$1 id
  id=$(curl -sS "$BASE/api/v1/workflows" | jq -r 'first(.web_servers[] | select(.submittable == true and .answers_at_once != true)) | .id')
  run "$l" servers 0 servers && said "$l" servers_header out '^Web server  '
  run "$l" servers_json 0 servers --json && isjson "$l" servers_json_is_json '.web_servers | length > 0'
  same "$l" servers_json_as_sent <(
    curl -sS "$BASE/api/v1/workflows"
    echo
  ) "$WORK/out"
  run "$l" describe_unknown 6 describe NoSuchWebServerXyz
  run "$l" status_unknown_job 6 status 00000000-0000-4000-8000-000000000000
  run "$l" results_unknown_job 6 results 00000000-0000-4000-8000-000000000000
  run "$l" cite_site 0 cite
  run "$l" cite_unknown 6 cite NoSuchWebServerXyz
  if [ -n "$id" ]; then
    run "$l" describe 0 describe "$id" && isjson "$l" describe_is_json ".id == \"$id\""
    same "$l" describe_as_sent <(
      curl -sS "$BASE/api/v1/workflows/$id"
      echo
    ) "$WORK/out"
    run "$l" cite_server 0 cite "$id"
    fetch_refs "workflows/$id/citations" ''
    if [ "$(wc -c < "$WORK/refs")" -gt 1 ]; then ends_with_papers "$l" cite_server_papers_as_written out; fi
  fi
}

cases_check() {
  local l=$1
  echo '{"no_such_input_xyz": 1}' > "$WORK/wrong.json"
  run "$l" check_valid 0 check "$SERVER" "$REQUEST" && said "$l" check_says_nothing_was_submitted out 'Nothing was submitted'
  run "$l" check_valid_json 0 check "$SERVER" "$REQUEST" --json && isjson "$l" check_json_is_the_answer '.valid == true'
  run "$l" check_wrong 3 check "$SERVER" "$WORK/wrong.json" && said "$l" check_names_the_input err 'no_such_input_xyz'
  run "$l" check_not_json 2 check "$SERVER" "$KIT/README.md"
  run "$l" check_missing_file 2 check "$SERVER" "$WORK/no_such_file.json"
  run "$l" submit_wrong 3 submit "$SERVER" "$WORK/wrong.json"
  run "$l" rows_for_a_web_server_that_runs_jobs 3 submit "$SERVER" "$REQUEST" --limit 1
}

# the rows of a table: the rows asked for, put in order, found by their text, and a request that is refused
cases_table() {
  local l=$1 tab
  tab=$(printf '\t')
  fetch_lookup_refs
  run "$l" table 0 submit "$LOOKUP" "$LOOKUP_REQUEST" --limit 2 && said "$l" table_says_which_rows out '^Rows 1 to 2 of [0-9][0-9]*\.'
  said "$l" table_has_columns out "^[^$tab]*$tab[^$tab]*"
  if [ "$(wc -c < "$WORK/refs")" -gt 1 ]; then ends_with_papers "$l" table_ends_with_the_papers_as_written out; fi
  run "$l" table_json 0 submit "$LOOKUP" "$LOOKUP_REQUEST" --limit 2 --json && isjson "$l" table_json_is_the_answer '.answered_at_once == true and (.table.rows | length) == 2'
  same "$l" table_json_as_sent <(
    curl -sS -H 'Content-Type: application/json' -d "{\"inputs\": $(cat "$LOOKUP_REQUEST"), \"limit\": 2}" "$BASE/api/v1/workflows/$LOOKUP/jobs"
    echo
  ) "$WORK/out"
  run "$l" table_offset 0 submit "$LOOKUP" "$LOOKUP_REQUEST" --limit 1 --offset 1 --json && isjson "$l" table_offset_is_asked '.table.offset == 1 and (.table.rows | length) == 1'
  run "$l" table_sorted 0 submit "$LOOKUP" "$LOOKUP_REQUEST" --limit 1 --sort-by "$LOOKUP_COLUMN" --descending --json && isjson "$l" table_sorted_is_asked ".table.sorted_by == \"$LOOKUP_COLUMN\" and .table.descending == true"
  run "$l" table_find_nothing 0 submit "$LOOKUP" "$LOOKUP_REQUEST" --find zzzqqqxxx --json && isjson "$l" table_find_nothing_is_none '.table.matching_rows == 0 and (.table.rows | length) == 0'
  run "$l" table_wrong_column 3 submit "$LOOKUP" "$LOOKUP_REQUEST" --sort-by NoSuchColumnXyz && said "$l" table_wrong_column_is_named err 'NoSuchColumnXyz'
  run "$l" table_limit_is_not_a_number 2 submit "$LOOKUP" "$LOOKUP_REQUEST" --limit abc
  run "$l" table_descending_needs_a_column 2 submit "$LOOKUP" "$LOOKUP_REQUEST" --descending
  run "$l" table_run 0 run "$LOOKUP" "$LOOKUP_REQUEST" --limit 1 && said "$l" table_run_says_which_rows out '^Rows 1 to 1 of [0-9][0-9]*\.'
  if [ "$(wc -c < "$WORK/refs")" -gt 1 ]; then
    run "$l" table_run_papers 0 run "$LOOKUP" "$LOOKUP_REQUEST" --limit 2 && ends_with_papers "$l" table_run_ends_with_the_papers_as_written out
  fi
}

cases_job() {
  local l=$1 job
  run "$l" submit 0 submit "$SERVER" "$REQUEST" || return
  job=$(sed -n 's/^job_id: //p' "$WORK/out" | head -n 1)
  if [ -n "$job" ]; then pass "$l" submit_prints_the_job_id; else
    fail "$l" submit_prints_the_job_id
    return
  fi
  said "$l" submit_says_where_the_job_is out '^The job was submitted and its page is http'
  unsaid "$l" submit_has_no_instruction_for_an_agent out 'Ask for the status\|`done`'
  run "$l" wait 0 wait "$job" && unsaid "$l" wait_has_no_instruction_for_an_agent out 'Ask for the status\|`done`'
  run "$l" status 0 status "$job" && said "$l" status_says_done out ': succeeded$' && said "$l" status_says_it_in_words out '^The job finished and its results are ready\.$'
  run "$l" status_wait 0 status "$job" --wait 1
  run "$l" status_logs 0 status "$job" --logs && said "$l" status_logs_are_headed out '^Log of the job'
  run "$l" status_logs_json 0 status "$job" --tail 1 --json && isjson "$l" status_logs_json_holds_the_log '(.logs | length) == 1 and (.logs[0].lines_shown <= 1)'
  run "$l" status_tail_and_offset 2 status "$job" --tail 1 --offset 0
  run "$l" status_part_of_a_job_in_one_piece 3 status "$job" --part NoSuchPartXyz
  fetch_refs "jobs/$job/results" .citations
  # A site that cannot hand out the files of a result (the local site of the DeepGE repository keeps them in a store that has no address) cannot try --download: those cases are skipped, and the rest run.
  local file_url files_code=000
  file_url=$(curl -sS "$BASE/api/v1/jobs/$job/results" | jq -r '.files[0].url // empty')
  case $file_url in
    /*) files_code=$(curl -sS -o /dev/null -w '%{http_code}' "$BASE$file_url") ;;
    http*) files_code=$(curl -sS -o /dev/null -w '%{http_code}' "$file_url") ;;
  esac
  rm -rf "$WORK/files"
  if [ "$files_code" = 200 ]; then
    if run "$l" results_download 0 results "$job" --download "$WORK/files"; then
      ends_with_papers "$l" results_end_with_the_papers_as_written out
      if [ -n "$(ls -A "$WORK/files" 2> /dev/null)" ] && [ -z "$(find "$WORK/files" -name '.*.part')" ]; then pass "$l" results_files_written; else fail "$l" results_files_written; fi
    fi
    run "$l" results_download_again 2 results "$job" --download "$WORK/files"
    run "$l" results_download_force 0 results "$job" --download "$WORK/files" --force
  else
    skip "$l" results_download "this site does not hand out the files of a result (it answers $files_code), so --download cannot be tried here"
  fi
  run "$l" results_json 0 results "$job" --json && isjson "$l" results_json_holds_the_papers '.citations.reference_list | length > 0'
  run "$l" cite_job 0 cite --job "$job" && ends_with_papers "$l" cite_job_papers_as_written out
  rm -rf "$WORK/run_files"
  if [ "$files_code" = 200 ]; then
    if run "$l" run 0 run "$SERVER" "$REQUEST" --download "$WORK/run_files"; then ends_with_papers "$l" run_ends_with_the_papers_as_written out; fi
  else
    if run "$l" run 0 run "$SERVER" "$REQUEST"; then ends_with_papers "$l" run_ends_with_the_papers_as_written out; fi
  fi
}

# a file sent as a part of the request, and a request that is too large for JSON (a read: dry runs only)
cases_file() {
  local l=$1 big
  printf '>target\nACGTGACCTCGGGGAAGCTAACGTAGGTTT\n' > "$WORK/targets.fa"
  printf '>target\nACGT\n' > "$WORK/targets.exe"
  run "$l" file_check 0 check "$FILE_SERVER" "$FILE_REQUEST" --file "$FILE_INPUT=$WORK/targets.fa" && said "$l" file_check_says_nothing_was_submitted out 'Nothing was submitted'
  run "$l" file_wrong_ending 3 check "$FILE_SERVER" "$FILE_REQUEST" --file "$FILE_INPUT=$WORK/targets.exe" && said "$l" file_wrong_ending_names_the_input err "$FILE_INPUT"
  run "$l" file_missing 2 check "$FILE_SERVER" "$FILE_REQUEST" --file "$FILE_INPUT=$WORK/no_such_file.fa"
  run "$l" file_without_an_input 2 check "$FILE_SERVER" "$FILE_REQUEST" --file "$WORK/targets.fa"
  run "$l" file_named_twice 2 check "$FILE_SERVER" "$FILE_REQUEST" --file "$FILE_INPUT=$WORK/targets.fa" --file "$FILE_INPUT=$WORK/targets.fa"
  big=$WORK/big.json
  { printf '{"%s": "' "$FILE_TEXT_INPUT"; head -c 2200000 /dev/zero | tr '\0' 'A'; printf '"}'; } > "$big"
  run "$l" request_too_large 3 check "$FILE_SERVER" "$big" && said "$l" request_too_large_says_so err '[Ll]arger'
}

# a site that runs with its own limit: checks are free, the limit is used up, and every language stops at once with exit code 4
cases_limit() {
  local code tries=0 start l n
  for n in 1 2 3 4 5 6; do run "${LANGS[0]}" "limit_check_$n" 0 check "$SERVER" "$REQUEST"; done
  code=$(curl -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d "{\"inputs\": $(cat "$REQUEST")}" "$BASE/api/v1/workflows/$SERVER/jobs")
  if [ "$code" = 202 ]; then pass all checks_cost_nothing "after more checks than the limit allows jobs, a job is still taken"; else fail all checks_cost_nothing "a job was refused with HTTP $code"; fi
  while [ "$code" = 202 ] && [ $tries -lt 20 ]; do
    code=$(curl -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d "{\"inputs\": $(cat "$REQUEST")}" "$BASE/api/v1/workflows/$SERVER/jobs")
    tries=$((tries + 1))
  done
  if [ "$code" = 429 ]; then pass all limit_used_up "the limit refused a job after $tries more"; else
    fail all limit_used_up "HTTP $code"
    return
  fi
  for l in "${LANGS[@]}"; do
    start=$SECONDS
    run "$l" limit_refusal 4 submit "$SERVER" "$REQUEST" && said "$l" limit_wait_is_told err 'Wait [0-9][0-9]* seconds\.'
    if [ $((SECONDS - start)) -le 20 ]; then pass "$l" limit_refusal_at_once; else fail "$l" limit_refusal_at_once "took $((SECONDS - start)) seconds"; fi
    run "$l" limit_refusal_json 4 submit "$SERVER" "$REQUEST" --json && isjson "$l" limit_refusal_json_is_the_answer '.error.code == "rate_limited"'
  done
}

for l in "${LANGS[@]}"; do cases_cli "$l"; done
for l in "${LANGS[@]}"; do cases_read "$l"; done

# a web server that takes a file, and the choices that show its file input
FILE_SERVER='' FILE_INPUT='' FILE_TEXT_INPUT='' FILE_REQUEST=$WORK/file_request.json
find_file_server() {
  local id description
  for id in $(curl -sS "$BASE/api/v1/workflows" | jq -r '.web_servers[] | select(.submittable == true and .answers_at_once != true) | .id'); do
    description=$(curl -sS "$BASE/api/v1/workflows/$id")
    FILE_INPUT=$(printf '%s' "$description" | jq -r 'first(.inputs[] | select(.type == "file" and .shown_when != null) | .name) // empty')
    [ -n "$FILE_INPUT" ] || continue
    FILE_TEXT_INPUT=$(printf '%s' "$description" | jq -r --arg file "$FILE_INPUT" '(.inputs[] | select(.name == $file) | .shown_when | keys[0]) as $mode | first(.inputs[] | select(.type == "long_text" and .shown_when != null and (.shown_when | has($mode))) | .name) // empty')
    printf '%s' "$description" | jq -c --arg file "$FILE_INPUT" '(.inputs[] | select(.name == $file) | .shown_when) // {}' > "$FILE_REQUEST"
    [ -n "$FILE_TEXT_INPUT" ] || continue
    FILE_SERVER=$id
    return 0
  done
  return 1
}
# a web server that shows published data: its searches are reads, so they run against any site
if find_lookup; then
  for l in "${LANGS[@]}"; do cases_table "$l"; done
else
  skip all table "no web server that shows published data was found"
fi

if [ $SUBMIT = 1 ]; then
  if find_request; then
    for l in "${LANGS[@]}"; do cases_check "$l"; done
    if find_file_server; then
      for l in "${LANGS[@]}"; do cases_file "$l"; done
    else
      skip all file "no web server with a file input was found"
    fi
    room=$(curl -sS "$BASE/api/v1/" | jq -r '[.limits.job_submissions[].count] | min // 0')
    if [ "$room" -gt 20 ]; then
      for l in "${LANGS[@]}"; do cases_job "$l"; done
      skip all limit "this site allows too many jobs a minute to reach its limit; start the local site with its own limit to try it"
    else
      skip all jobs "the limit of this site is small; the job cases need a site with room: start the local site with RATE_LIMITS set high"
      cases_limit
    fi
  else
    skip all checks_and_jobs "no web server with a valid example was found"
  fi
else
  skip all checks_and_jobs "the address is not this computer, so nothing is submitted (--really changes that; never use it on the public site)"
fi

echo "SUMMARY: ${#LANGS[@]} languages, $FAILS failed"
[ "$FAILS" = 0 ]
