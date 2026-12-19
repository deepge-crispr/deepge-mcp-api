#!/usr/bin/env pwsh
# SPDX-License-Identifier: Apache-2.0
# Run the web servers of a DeepGE site from the command line, through the REST interface of the site.
#
# This file runs on Windows PowerShell 5.1, the one built into Windows 10 and 11, and on PowerShell 7 and later, using only what those two
# ship with: their own commands and the .NET classes that come with them. Run it as
# `powershell -NoProfile -ExecutionPolicy Bypass -File deepge.ps1 --help`, with `pwsh` in place of `powershell` for PowerShell 7. The Python,
# Shell, R and JavaScript versions in the folders beside this one have the same command line, say the same words and end with the same exit codes.
#
# The options are read from $args by hand, because they are written --like-this and a param() block would take them for PowerShell's own.
# What is said about an answer goes out as UTF-8 bytes written straight to standard output and standard error, so that no code page changes a
# byte of it. The JSON of an answer is read by the small reader in this file and never by ConvertFrom-Json, which reads a text that looks like a
# date as a date and differs between the two versions of PowerShell.

$ErrorActionPreference = 'Stop'

$script:DEFAULT_SITE = 'https://deepcrispr.info'
$script:HOLD = 25 # seconds a status request asks the site to hold its answer: the most the site takes (the `wait` parameter of its schema)
$script:PAUSE = 5 # seconds to rest when the site answered a status request at once
$script:DEFAULT_LIMIT = 7200 # seconds that `wait` and `run` follow a job
$script:TIMEOUT = 60 # seconds one request may take; a status request that the site holds for up to HOLD seconds fits in it
$script:DOWNLOAD_TIMEOUT = 600 # seconds one file may take to download
$script:UPLOAD_TIMEOUT = 600 # seconds a request that carries files may take
$script:CLIENT = 'deepge-client'

# The help texts are written with the line ends of the file; the program says them with a line feed only, as the others do.
function Use-Lf {
    param([string]$Text)
    return $Text.Replace("`r`n", "`n")
}

$script:HELP = (Use-Lf @'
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
'@) + "`n"
$script:HELP_SERVERS = Use-Lf @'
List the web servers of the site: the id to use in the other commands, whether a program can run the web server, and what it
does.

With --json, print the answer of the site as it came.
'@
$script:HELP_DESCRIBE = Use-Lf @'
Show what a web server takes and gives, as the site describes them: its inputs and their options, its presets,
ready examples and the text the website shows about it.
The answer is JSON, printed as the site sent it. --json prints the same.
'@
$script:HELP_CHECK = Use-Lf @'
Check a request without submitting it. It says that the request is valid, or lists every input to correct. Nothing is submitted
and nothing is counted.

<inputs.json> holds the inputs of the web server as a JSON object, for example {"<input>": "<value>"}: "describe" lists the inputs and
gives ready examples. It may instead hold a whole request, {"inputs": {...}, "preset": "name"}, where "preset" is optional. Do not put "dry_run"
in the file.

--file INPUT=PATH sends the file PATH as the value of the file input INPUT, as a part of the request, up to the size the site takes.
Give it once for each file input. Without it, the value of a file input in <inputs.json> is what the file holds: its text, never its name
or its path. A request sent as JSON is held to a smaller size, so a large file goes with --file.

With --json, print the answer of the site as it came.
'@
$script:HELP_SUBMIT = Use-Lf @'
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
'@
$script:HELP_STATUS = Use-Lf @'
Show where a job stands, once. With --wait, the site holds its answer for up to SECONDS while the job is not done. The exit
code is 5 when the job failed. A job_id may also be the id of an example of a web server, which "describe" lists under sample_outputs.

--logs also shows what the job printed, in any status: a job that is still running shows the lines so far. --tail N shows only the last N
lines, --offset N starts at line N (counted from 0), and --part ID shows the log of one part of a job in several parts. A log that is not
shown whole says the --offset to ask again with. Any of the three shows the log, with or without --logs; --tail and --offset do not go
together.

With --json, print the answer of the site as it came.
'@
$script:HELP_WAIT = Use-Lf @'
Follow a job until it is done, printing its status each time it changes. The exit code is 5 when the job failed, and 6 when it
did not end within DEEPGE_WAIT_LIMIT seconds (the job keeps running; follow it again).

With --json, print the answer of the site as it came, each time the status changes.
'@
$script:HELP_RESULTS = Use-Lf @'
Show the files of a job, the first lines of its tables and the papers to cite. With --download, write every file to DIR (made if
it is not there) under its own name. A file that is already there is not replaced unless --force is given. The papers to cite come
last: list them exactly as written.

With --json, print the answer of the site as it came; the papers to cite are in it.
'@
$script:HELP_CITE = Use-Lf @'
Show the papers to cite: those of DeepGE itself, of a web server, or of a job (the papers of its web server and those that the
options of the job add). List them exactly as written.

With --json, print the answer of the site as it came.
'@
$script:HELP_RUN = Use-Lf @'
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
'@

$script:VALUE_OPTIONS = @('--wait', '--download', '--job', '--file', '--offset', '--limit', '--find', '--sort-by', '--part', '--tail')
$script:ALL_OPTIONS = @('--json', '--force', '--logs', '--descending') + $script:VALUE_OPTIONS
$script:REPEATED_OPTIONS = @('--file')

# the usage line, the options, the number of arguments and the help of each command
$script:COMMAND_NAMES = @('servers', 'describe', 'check', 'submit', 'status', 'wait', 'results', 'cite', 'run')
$script:COMMANDS = @{
    servers = @{
        Usage = 'deepge servers [--json]'
        Options = @('--json')
        Min = 0
        Max = 0
        Help = $script:HELP_SERVERS
    }
    describe = @{
        Usage = 'deepge describe <web_server> [--json]'
        Options = @('--json')
        Min = 1
        Max = 1
        Help = $script:HELP_DESCRIBE
    }
    check = @{
        Usage = 'deepge check <web_server> <inputs.json> [--file INPUT=PATH] [--json]'
        Options = @('--json', '--file')
        Min = 2
        Max = 2
        Help = $script:HELP_CHECK
    }
    submit = @{
        Usage = 'deepge submit <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--json]'
        Options = @('--json', '--file', '--offset', '--limit', '--find', '--sort-by', '--descending')
        Min = 2
        Max = 2
        Help = $script:HELP_SUBMIT
    }
    status = @{
        Usage = 'deepge status <job_id> [--wait SECONDS] [--logs] [--part ID] [--tail N] [--offset N] [--json]'
        Options = @('--json', '--wait', '--logs', '--part', '--tail', '--offset')
        Min = 1
        Max = 1
        Help = $script:HELP_STATUS
    }
    wait = @{
        Usage = 'deepge wait <job_id> [--json]'
        Options = @('--json')
        Min = 1
        Max = 1
        Help = $script:HELP_WAIT
    }
    results = @{
        Usage = 'deepge results <job_id> [--download DIR] [--force] [--json]'
        Options = @('--json', '--download', '--force')
        Min = 1
        Max = 1
        Help = $script:HELP_RESULTS
    }
    cite = @{
        Usage = 'deepge cite [<web_server> | --job <job_id>] [--json]'
        Options = @('--json', '--job')
        Min = 0
        Max = 1
        Help = $script:HELP_CITE
    }
    run = @{
        Usage = 'deepge run <web_server> <inputs.json> [--file INPUT=PATH] [--offset N] [--limit N] [--find TEXT] [--sort-by COLUMN] [--descending] [--download DIR] [--force] [--json]'
        Options = @('--json', '--download', '--force', '--file', '--offset', '--limit', '--find', '--sort-by', '--descending')
        Min = 2
        Max = 2
        Help = $script:HELP_RUN
    }
}

$script:VALID = 'The request is valid. Nothing was submitted and nothing was counted.'

# Text goes out as UTF-8 bytes, through the raw standard streams. The reader of an answer refuses what is not UTF-8.
$script:Utf8 = New-Object System.Text.UTF8Encoding -ArgumentList $false
$script:StrictUtf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false, $true)
$script:OldOutputEncoding = $null
try { $script:OldOutputEncoding = [Console]::OutputEncoding; [Console]::OutputEncoding = $script:Utf8 } catch { $null = $_ } # where the host has a console, it shows the bytes as UTF-8; the program puts the old setting back when it ends
$script:OutStream = [Console]::OpenStandardOutput()
$script:ErrStream = [Console]::OpenStandardError()
$script:Http = $null

# What the reader of JSON uses: the characters that end the plain run of a string, a number, and white space.
$script:JsonSpecials = [char[]]((34, 92) + (0..31))
$script:JsonNumberRe = New-Object System.Text.RegularExpressions.Regex -ArgumentList '\G-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?'
$script:JsonSpaceRe = New-Object System.Text.RegularExpressions.Regex -ArgumentList '\G[ \t\r\n]+'
$script:JsonFloatChars = [char[]]('.', 'e', 'E')
$script:TabCrLf = [char[]](9, 13, 10)
$script:InvalidNameChars = [System.IO.Path]::GetInvalidFileNameChars()
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture

# ---------------------------------------------------------------------------------------------------------------------------------
# Saying things

# End the program with an exit code, after what was to be said has been said.
function Stop-Program {
    param([int]$Code)
    $stop = New-Object System.Exception -ArgumentList 'deepge-stop'
    $stop.Data['code'] = $Code
    throw $stop
}

# A reader that has gone away (a pipe closed early) is not an error.
function Write-Bytes {
    param([byte[]]$Bytes, [bool]$ToError)
    if ($ToError) { $stream = $script:ErrStream } else { $stream = $script:OutStream }
    try {
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush()
    } catch [System.IO.IOException] {
        Stop-Program 0
    }
}

function Write-Text {
    param([string]$Text, [bool]$ToError = $false)
    Write-Bytes ($script:Utf8.GetBytes($Text)) $ToError
}

function Write-RawAnswer {
    param([byte[]]$Data, [bool]$ToError = $false)
    $line = New-Object byte[] ($Data.Length + 1)
    [System.Array]::Copy($Data, $line, $Data.Length)
    $line[$Data.Length] = 10
    Write-Bytes $line $ToError
}

function Stop-WithMessage {
    param([int]$Code, [string]$Message)
    Write-Text ($Message + "`n") $true
    Stop-Program $Code
}

function Stop-NotTheApi {
    param($Settings, $Status)
    Stop-WithMessage 6 ('The answer of ' + $Settings.Site + ' is not what the DeepGE API gives (HTTP ' + $Status + ').')
}

# ---------------------------------------------------------------------------------------------------------------------------------
# JSON: read by hand, so that a text stays the text the site wrote and a number keeps what it was written as

# Whether the value is an object of an answer, and whether it is an array.
function Test-JsonObject {
    param($Value)
    return ($Value -is [System.Collections.Specialized.OrderedDictionary])
}

function Test-JsonArray {
    param($Value)
    return ($Value -is [System.Collections.Generic.List[object]])
}

# The characters of a JSON string that holds an escape, decoded. The answer is Ok, Value (the text) and End (the index after the closing quote).
function Read-JsonStringWithEscapes {
    param([string]$Text, [int]$Start)
    $length = $Text.Length
    $builder = New-Object System.Text.StringBuilder
    $position = $Start + 1
    while ($true) {
        $at = $Text.IndexOfAny($script:JsonSpecials, $position)
        if ($at -lt 0) { return @{ Ok = $false } }
        if ($at -gt $position) { [void]$builder.Append($Text, $position, $at - $position) }
        $code = [int]$Text[$at]
        if ($code -eq 34) { return @{ Ok = $true; Value = $builder.ToString(); End = $at + 1 } }
        if ($code -ne 92) { return @{ Ok = $false } }
        if ($at + 1 -ge $length) { return @{ Ok = $false } }
        $escape = [int]$Text[$at + 1]
        $position = $at + 2
        if ($escape -eq 117) {
            if ($at + 6 -gt $length) { return @{ Ok = $false } }
            $digits = $Text.Substring($at + 2, 4)
            if (-not [System.Text.RegularExpressions.Regex]::IsMatch($digits, '\A[0-9a-fA-F]{4}\z')) { return @{ Ok = $false } }
            [void]$builder.Append([char][System.Convert]::ToInt32($digits, 16))
            $position = $at + 6
        } elseif ($escape -eq 34) { [void]$builder.Append('"')
        } elseif ($escape -eq 92) { [void]$builder.Append('\')
        } elseif ($escape -eq 47) { [void]$builder.Append('/')
        } elseif ($escape -eq 98) { [void]$builder.Append([char]8)
        } elseif ($escape -eq 102) { [void]$builder.Append([char]12)
        } elseif ($escape -eq 110) { [void]$builder.Append([char]10)
        } elseif ($escape -eq 114) { [void]$builder.Append([char]13)
        } elseif ($escape -eq 116) { [void]$builder.Append([char]9)
        } else { return @{ Ok = $false } }
    }
}

# The JSON in the text, as the answer Ok and Value. An object is an ordered dictionary, an array a list, a string a string, a whole number a
# decimal, any other number a double, and true, false and null are $true, $false and $null. What is not JSON (NaN and Infinity included) is not Ok.
function ConvertFrom-JsonText {
    param([string]$Text)
    $failure = @{ Ok = $false; Value = $null }
    $length = $Text.Length
    $at = 0
    $stack = New-Object System.Collections.Generic.List[object]
    $keys = New-Object System.Collections.Generic.List[object]
    $root = $null
    # what comes next: 0 a value, 1 a comma or the end of the container, 2 a key or the end of an empty object, 3 a key, 4 a colon,
    # 5 a value or the end of an empty array, 6 nothing but white space
    $state = 0
    while ($true) {
        if ($at -lt $length) {
            $code = [int]$Text[$at]
            if (($code -le 32) -and (($code -eq 32) -or ($code -eq 9) -or ($code -eq 10) -or ($code -eq 13))) {
                $at += $script:JsonSpaceRe.Match($Text, $at).Length
                if ($at -ge $length) { $code = -1 } else { $code = [int]$Text[$at] }
            }
        } else {
            $code = -1
        }
        if ($state -eq 6) {
            if ($code -eq -1) { return @{ Ok = $true; Value = $root } }
            return $failure
        }
        if ($code -eq -1) { return $failure }
        $have = $false
        $value = $null
        $open = 0
        if (($state -eq 0) -or ($state -eq 5)) {
            if ($code -eq 34) {
                $end = $Text.IndexOfAny($script:JsonSpecials, $at + 1)
                if ($end -lt 0) { return $failure }
                if ([int]$Text[$end] -eq 34) {
                    $value = $Text.Substring($at + 1, $end - $at - 1)
                    $at = $end + 1
                } else {
                    $read = Read-JsonStringWithEscapes $Text $at
                    if (-not $read.Ok) { return $failure }
                    $value = $read.Value
                    $at = $read.End
                }
                $have = $true
            } elseif ($code -eq 123) {
                $value = New-Object System.Collections.Specialized.OrderedDictionary
                $open = 1
                $have = $true
                $at++
            } elseif ($code -eq 91) {
                $value = New-Object System.Collections.Generic.List[object]
                $open = 2
                $have = $true
                $at++
            } elseif (($code -eq 93) -and ($state -eq 5)) {
                $stack.RemoveAt($stack.Count - 1)
                $keys.RemoveAt($keys.Count - 1)
                $at++
                if ($stack.Count -eq 0) { $state = 6 } else { $state = 1 }
                continue
            } elseif (($code -eq 45) -or (($code -ge 48) -and ($code -le 57))) {
                $match = $script:JsonNumberRe.Match($Text, $at)
                if (-not $match.Success) { return $failure }
                $token = $match.Value
                $at += $match.Length
                if ($token.IndexOfAny($script:JsonFloatChars) -ge 0) {
                    try {
                        $value = [double]::Parse($token, [System.Globalization.NumberStyles]::Float, $script:Invariant)
                    } catch {
                        if ($token.StartsWith('-', [System.StringComparison]::Ordinal)) { $value = [double]::NegativeInfinity } else { $value = [double]::PositiveInfinity }
                    }
                } elseif ($token.Length -le 28) {
                    $value = [decimal]::Parse($token, [System.Globalization.NumberStyles]::AllowLeadingSign, $script:Invariant)
                    if ($value -eq 0) { $value = [decimal]0 }
                } else {
                    $value = [double]::Parse($token, [System.Globalization.NumberStyles]::Float, $script:Invariant)
                }
                $have = $true
            } elseif ($code -eq 116) {
                if ([string]::CompareOrdinal($Text, $at, 'true', 0, 4) -ne 0) { return $failure }
                $value = $true
                $have = $true
                $at += 4
            } elseif ($code -eq 102) {
                if ([string]::CompareOrdinal($Text, $at, 'false', 0, 5) -ne 0) { return $failure }
                $value = $false
                $have = $true
                $at += 5
            } elseif ($code -eq 110) {
                if ([string]::CompareOrdinal($Text, $at, 'null', 0, 4) -ne 0) { return $failure }
                $have = $true
                $at += 4
            } else {
                return $failure
            }
        } elseif ($state -eq 1) {
            $top = $stack[$stack.Count - 1]
            $inArray = $top -is [System.Collections.Generic.List[object]]
            if ($code -eq 44) {
                $at++
                if ($inArray) { $state = 0 } else { $state = 3 }
                continue
            }
            if (($inArray -and ($code -eq 93)) -or ((-not $inArray) -and ($code -eq 125))) {
                $stack.RemoveAt($stack.Count - 1)
                $keys.RemoveAt($keys.Count - 1)
                $at++
                if ($stack.Count -eq 0) { $state = 6 } else { $state = 1 }
                continue
            }
            return $failure
        } elseif (($state -eq 2) -or ($state -eq 3)) {
            if (($code -eq 125) -and ($state -eq 2)) {
                $stack.RemoveAt($stack.Count - 1)
                $keys.RemoveAt($keys.Count - 1)
                $at++
                if ($stack.Count -eq 0) { $state = 6 } else { $state = 1 }
                continue
            }
            if ($code -ne 34) { return $failure }
            $end = $Text.IndexOfAny($script:JsonSpecials, $at + 1)
            if ($end -lt 0) { return $failure }
            if ([int]$Text[$end] -eq 34) {
                $key = $Text.Substring($at + 1, $end - $at - 1)
                $at = $end + 1
            } else {
                $read = Read-JsonStringWithEscapes $Text $at
                if (-not $read.Ok) { return $failure }
                $key = $read.Value
                $at = $read.End
            }
            $keys[$keys.Count - 1] = $key
            $state = 4
            continue
        } else {
            if ($code -ne 58) { return $failure }
            $at++
            $state = 0
            continue
        }
        if ($have) {
            if ($stack.Count -eq 0) {
                $root = $value
                $state = 6
            } else {
                $top = $stack[$stack.Count - 1]
                if ($top -is [System.Collections.Generic.List[object]]) { $top.Add($value) } else { $top[$keys[$keys.Count - 1]] = $value }
                $state = 1
            }
            if ($open -ne 0) {
                $stack.Add($value)
                $keys.Add($null)
                if ($open -eq 1) { $state = 2 } else { $state = 5 }
            }
        }
    }
}

# A text as a JSON string, written as json.dumps(text, ensure_ascii=False) writes it: only what JSON requires is escaped.
function ConvertTo-JsonString {
    param([string]$Text)
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('"')
    foreach ($character in $Text.ToCharArray()) {
        $code = [int]$character
        if ($code -eq 34) { [void]$builder.Append('\"')
        } elseif ($code -eq 92) { [void]$builder.Append('\\')
        } elseif ($code -eq 10) { [void]$builder.Append('\n')
        } elseif ($code -eq 13) { [void]$builder.Append('\r')
        } elseif ($code -eq 9) { [void]$builder.Append('\t')
        } elseif ($code -eq 8) { [void]$builder.Append('\b')
        } elseif ($code -eq 12) { [void]$builder.Append('\f')
        } elseif ($code -lt 32) { [void]$builder.Append('\u').Append($code.ToString('x4'))
        } else { [void]$builder.Append($character) }
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

# A number as Python writes a float: the shortest digits that read back the same, with an exponent below 1e-4 and from 1e16.
function Format-Float {
    param([double]$Number)
    if ([double]::IsPositiveInfinity($Number)) { return 'inf' }
    if ([double]::IsNegativeInfinity($Number)) { return '-inf' }
    if ([double]::IsNaN($Number)) { return 'nan' }
    $sign = ''
    if ($Number -lt 0) {
        $sign = '-'
        $Number = -$Number
    }
    # Fifteen digits read back from every decimal that has no more (a number below 2.2250738585072014e-308 may need fewer); a number that has more
    # takes sixteen or seventeen.
    $first = 14
    if ($Number -lt 2.2250738585072014E-308) { $first = 0 }
    foreach ($precision in $first..16) {
        $text = $Number.ToString('E' + $precision, $script:Invariant)
        if ([double]::Parse($text, [System.Globalization.NumberStyles]::Float, $script:Invariant) -eq $Number) { break }
    }
    $parts = $text.Split('E')
    $digits = $parts[0].Replace('.', '').TrimEnd('0')
    $exponent = [int]$parts[1]
    $point = $exponent + 1
    $count = $digits.Length
    if (($point -gt -4) -and ($point -le 16)) {
        if ($point -le 0) {
            $written = '0.' + ('0' * (-$point)) + $digits
        } elseif ($point -ge $count) {
            $written = $digits + ('0' * ($point - $count)) + '.0'
        } else {
            $written = $digits.Substring(0, $point) + '.' + $digits.Substring($point)
        }
    } else {
        $written = $digits.Substring(0, 1)
        if ($count -gt 1) { $written += '.' + $digits.Substring(1) }
        if ($exponent -lt 0) { $written += 'e-' } else { $written += 'e+' }
        $written += ([math]::Abs($exponent)).ToString('00', $script:Invariant)
    }
    return $sign + $written
}

# A value of an answer as JSON text, compact, in the order the answer had it.
function ConvertTo-JsonText {
    param($Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [decimal]) { return $Value.ToString($script:Invariant) }
    if ($Value -is [double]) { return Format-Float $Value }
    if ($Value -is [string]) { return ConvertTo-JsonString $Value }
    $builder = New-Object System.Text.StringBuilder
    if (Test-JsonArray $Value) {
        [void]$builder.Append('[')
        $first = $true
        foreach ($item in $Value) {
            if (-not $first) { [void]$builder.Append(',') }
            $first = $false
            [void]$builder.Append((ConvertTo-JsonText $item))
        }
        [void]$builder.Append(']')
    } else {
        [void]$builder.Append('{')
        $first = $true
        foreach ($entry in $Value.GetEnumerator()) {
            if (-not $first) { [void]$builder.Append(',') }
            $first = $false
            [void]$builder.Append((ConvertTo-JsonString ([string]$entry.Key))).Append(':').Append((ConvertTo-JsonText $entry.Value))
        }
        [void]$builder.Append('}')
    }
    return $builder.ToString()
}

# The JSON object in the bytes, or $null when they are anything else.
function ConvertFrom-JsonBytes {
    param([byte[]]$Data)
    try {
        $text = $script:StrictUtf8.GetString($Data)
    } catch {
        return $null
    }
    $parsed = ConvertFrom-JsonText $text
    if ($parsed.Ok -and (Test-JsonObject $parsed.Value)) { return $parsed.Value }
    return $null
}

# What an answer says, as a word, a flag or a number: a text that is no text is empty, and a number is the digits of a whole number.
function Get-Text {
    param($Value)
    if ($Value -is [string]) { return $Value }
    return ''
}

function Test-True {
    param($Value)
    return (($Value -is [bool]) -and $Value)
}

function Test-False {
    param($Value)
    return (($Value -is [bool]) -and (-not $Value))
}

# A number of an answer as the digits of a whole number, or $null.
function Get-WholeNumber {
    param($Value)
    if ($Value -is [decimal]) { return $Value.ToString($script:Invariant) }
    if (($Value -is [double]) -and (-not [double]::IsNaN($Value)) -and (-not [double]::IsInfinity($Value))) {
        $whole = [math]::Truncate($Value)
        if ([math]::Abs($whole) -lt 1e15) { return ([long]$whole).ToString($script:Invariant) }
        return $whole.ToString('F0', $script:Invariant)
    }
    return $null
}

# The digits of a whole number given as digits, and a whole number more (or less).
function Get-WholeSum {
    param([string]$Digits, [double]$By)
    return Get-WholeNumber ([double]::Parse($Digits, $script:Invariant) + $By)
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The command line

# The command, its arguments and its options; the help of the program or of the command is shown here, a wrong line ends here.
function Read-CommandLine {
    param([string[]]$Argv)
    if ($Argv.Count -eq 0) { Stop-WithMessage 2 'No command given. Run "deepge --help" to see the commands.' }
    if (($Argv[0] -ceq '--help') -or ($Argv[0] -ceq '-h') -or ($Argv[0] -ceq 'help')) {
        Write-Text $script:HELP
        Stop-Program 0
    }
    $command = $Argv[0]
    if (-not ($script:COMMAND_NAMES -ccontains $command)) { Stop-WithMessage 2 ('Unknown command ''' + $command + '''. Run "deepge --help" to see the commands.') }
    $spec = $script:COMMANDS[$command]
    $rest = New-Object System.Collections.Generic.List[string]
    for ($k = 1; $k -lt $Argv.Count; $k++) { $rest.Add($Argv[$k]) }
    if ($rest.Contains('--help') -or $rest.Contains('-h')) {
        Write-Text ('Usage: ' + $spec.Usage + "`n`n" + $spec.Help + "`n")
        Stop-Program 0
    }
    $arguments = New-Object System.Collections.Generic.List[string]
    $options = New-Object System.Collections.Hashtable
    $i = 0
    while ($i -lt $rest.Count) {
        $token = $rest[$i]
        $i++
        if (($token.Length -gt 1) -and $token.StartsWith('-', [System.StringComparison]::Ordinal)) {
            $name = $token
            $equals = $false
            $value = ''
            if ($token.StartsWith('--', [System.StringComparison]::Ordinal)) {
                $at = $token.IndexOf([char]61)
                if ($at -ge 0) {
                    $name = $token.Substring(0, $at)
                    $equals = $true
                    $value = $token.Substring($at + 1)
                }
            }
            if (-not ($script:ALL_OPTIONS -ccontains $name)) { Stop-WithMessage 2 ('Unknown option ''' + $token + '''. Run "deepge ' + $command + ' --help" to see the options.') }
            if (-not ($spec.Options -ccontains $name)) { Stop-WithMessage 2 ('''deepge ' + $command + ''' does not take ' + $name + '.') }
            if ($script:VALUE_OPTIONS -ccontains $name) {
                if (-not $equals) {
                    if (($i -ge $rest.Count) -or (($rest[$i].Length -gt 1) -and $rest[$i].StartsWith('-', [System.StringComparison]::Ordinal))) { Stop-WithMessage 2 ($name + ' needs a value.') }
                    $value = $rest[$i]
                    $i++
                }
                if ($value -ceq '') { Stop-WithMessage 2 ($name + ' needs a value.') }
                if ($script:REPEATED_OPTIONS -ccontains $name) {
                    if (-not $options.ContainsKey($name)) { $options[$name] = New-Object System.Collections.Generic.List[string] }
                    $options[$name].Add($value)
                } else {
                    $options[$name] = $value
                }
            } else {
                if ($equals) { Stop-WithMessage 2 ($name + ' takes no value.') }
                $options[$name] = $true
            }
        } else {
            $arguments.Add($token)
        }
    }
    if ($options.ContainsKey('--force') -and (-not $options.ContainsKey('--download'))) { Stop-WithMessage 2 '--force goes with --download.' }
    if ($options.ContainsKey('--wait') -and (-not [System.Text.RegularExpressions.Regex]::IsMatch($options['--wait'], '\A[0-9]+(\.[0-9]+)?\z'))) { Stop-WithMessage 2 '--wait takes a number of seconds.' }
    if (($command -ceq 'cite') -and $options.ContainsKey('--job') -and ($arguments.Count -gt 0)) { Stop-WithMessage 2 'Give a web server or --job, not both.' }
    foreach ($name in '--offset', '--limit', '--tail') {
        if ($options.ContainsKey($name) -and (-not [System.Text.RegularExpressions.Regex]::IsMatch($options[$name], '\A[0-9]+\z'))) { Stop-WithMessage 2 ($name + ' takes a whole number.') }
    }
    if ($options.ContainsKey('--tail') -and $options.ContainsKey('--offset')) { Stop-WithMessage 2 'Give --tail or --offset, not both.' }
    if ($options.ContainsKey('--descending') -and (-not $options.ContainsKey('--sort-by'))) { Stop-WithMessage 2 '--descending goes with --sort-by.' }
    $named = New-Object System.Collections.Generic.List[string]
    if ($options.ContainsKey('--file')) {
        foreach ($given in $options['--file']) {
            $at = $given.IndexOf([char]61)
            if ($at -lt 0) { $inputName = $given; $path = '' } else { $inputName = $given.Substring(0, $at); $path = $given.Substring($at + 1) }
            if ((-not [System.Text.RegularExpressions.Regex]::IsMatch($inputName, '\A[A-Za-z0-9_]+\z')) -or ($at -lt 0) -or ($path -ceq '')) {
                Stop-WithMessage 2 '--file takes INPUT=PATH: the name of the input that takes a file, and the file to send for it.'
            }
            if ($named.Contains($inputName)) { Stop-WithMessage 2 ('--file names the input ''' + $inputName + ''' more than once.') }
            $named.Add($inputName)
        }
    }
    if ($arguments.Count -lt $spec.Min) { Stop-WithMessage 2 ('Missing argument. Usage: ' + $spec.Usage) }
    if ($arguments.Count -gt $spec.Max) { Stop-WithMessage 2 ('Too many arguments. Usage: ' + $spec.Usage) }
    return @{ Command = $command; Arguments = $arguments; Options = $options }
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The site and the requests to it

function Get-Environment {
    param([string]$Name)
    $value = [System.Environment]::GetEnvironmentVariable($Name)
    if ($null -eq $value) { return '' }
    return $value
}

# Where the site is and who asks, from the environment; what is wrong with it ends the program.
function New-Settings {
    param($Options)
    $site = (Get-Environment 'DEEPGE_SITE').Trim()
    if ($site -ceq '') { $site = $script:DEFAULT_SITE }
    $site = $site.TrimEnd('/')
    $found = [System.Text.RegularExpressions.Regex]::Match($site, '\A(https?)://([^/?#]+)((?:/[^?#]*)?)\z')
    if ((-not $found.Success) -or $found.Groups[2].Value.Contains('@')) {
        Stop-WithMessage 2 'DEEPGE_SITE must be an address that starts with http:// or https://, such as https://deepcrispr.info, and holds no user name or password.'
    }
    $token = Get-Environment 'DEEPGE_TOKEN'
    if ($token.Contains("`n") -or $token.Contains("`r")) { Stop-WithMessage 2 'DEEPGE_TOKEN must be one line of text.' }
    $hostName = [System.Text.RegularExpressions.Regex]::Match($found.Groups[2].Value, '\A(?:\[[^\]]*\]|[^:]*)').Value.ToLowerInvariant()
    $onThisComputer = ($hostName -ceq 'localhost') -or ($hostName -ceq '[::1]') -or [System.Text.RegularExpressions.Regex]::IsMatch($hostName, '\A127(\.[0-9]{1,3}){3}\z')
    if (($token -cne '') -and ($found.Groups[1].Value -cne 'https') -and (-not $onThisComputer)) {
        Stop-WithMessage 2 'DEEPGE_TOKEN is not sent over an unencrypted connection to another computer. Use an address that starts with https:// as DEEPGE_SITE.'
    }
    $limit = Get-Environment 'DEEPGE_WAIT_LIMIT'
    if (($limit -cne '') -and (-not [System.Text.RegularExpressions.Regex]::IsMatch($limit, '\A[1-9][0-9]*\z'))) {
        Stop-WithMessage 2 'DEEPGE_WAIT_LIMIT takes a whole number of seconds, greater than zero.'
    }
    if ($limit -ceq '') { $limit = [string]$script:DEFAULT_LIMIT }
    return @{
        Json = $Options.ContainsKey('--json')
        Site = $site
        Token = $token
        Limit = [double]::Parse($limit, $script:Invariant)
        LimitText = $limit
    }
}

# The one HTTP client of the run. A redirect is not followed: it would carry the request, and the token with it, to another address. No cookie
# is kept. A request has its own time limit (a cancellation after so many seconds), so the client has none.
function New-HttpClient {
    try {
        Add-Type -AssemblyName System.Net.Http
    } catch {
        Stop-WithMessage 2 'This PowerShell cannot send web requests. The script needs Windows PowerShell 5.1 or PowerShell 7.'
    }
    try {
        # Windows PowerShell 5.1 does not ask for TLS 1.2 unless it is told to; PowerShell 7 does not use this setting.
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        [System.Net.ServicePointManager]::Expect100Continue = $false
    } catch {
        $null = $_
    }
    try {
        # A proxy that asks for the Windows sign-in gets it, as a browser gives it. The site never does.
        [System.Net.WebRequest]::DefaultWebProxy.Credentials = [System.Net.CredentialCache]::DefaultCredentials
    } catch {
        $null = $_
    }
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.AllowAutoRedirect = $false
    $handler.UseCookies = $false
    $client = New-Object System.Net.Http.HttpClient -ArgumentList $handler
    $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
    return $client
}

# One request. The answer is Status and Data (the bytes); a site that cannot be reached ends the program.
function Send-Request {
    param($Settings, [string]$Method, [string]$Url, $Body = $null, [string]$Token = '', [string]$ContentType = 'application/json', [int]$TimeoutSeconds = 60)
    $request = $null
    $content = $null
    $response = $null
    $cancel = $null
    $status = 0
    $data = $null
    try {
        $verb = New-Object System.Net.Http.HttpMethod -ArgumentList $Method
        $request = New-Object System.Net.Http.HttpRequestMessage -ArgumentList @($verb, $Url)
        [void]$request.Headers.TryAddWithoutValidation('Accept', 'application/json')
        [void]$request.Headers.TryAddWithoutValidation('User-Agent', $script:CLIENT)
        if ($Token -cne '') { [void]$request.Headers.TryAddWithoutValidation('Authorization', 'Bearer ' + $Token) }
        $request.Headers.ExpectContinue = $false
        $request.Headers.ConnectionClose = $true
        if ($null -ne $Body) {
            $content = New-Object System.Net.Http.ByteArrayContent -ArgumentList (, $Body)
            $content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse($ContentType)
            $request.Content = $content
        }
        $cancel = New-Object System.Threading.CancellationTokenSource
        $cancel.CancelAfter($TimeoutSeconds * 1000)
        $response = $script:Http.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseContentRead, $cancel.Token).GetAwaiter().GetResult()
        $status = [int]$response.StatusCode
        $data = $response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
    } catch {
        $status = -1
    } finally {
        if ($null -ne $response) { $response.Dispose() }
        if ($null -ne $request) { $request.Dispose() }
        if ($null -ne $content) { $content.Dispose() }
        if ($null -ne $cancel) { $cancel.Dispose() }
    }
    if ($status -lt 0) { Stop-WithMessage 6 ('Could not reach ' + $Settings.Site + '. Check the address and your internet connection.') }
    if ($null -eq $data) { $data = New-Object byte[] 0 }
    return @{ Status = $status; Data = $data }
}

# Say why the site did not take a request, in the words of the site where it has some, and end with the exit code of that kind of refusal.
function Stop-Refused {
    param($Settings, [int]$Status, $Answer, $Data)
    $error_ = New-Object System.Collections.Specialized.OrderedDictionary
    if ((Test-JsonObject $Answer) -and (Test-JsonObject $Answer['error'])) { $error_ = $Answer['error'] }
    $message = Get-Text $error_['message']
    $code = $error_['code']
    if ($Settings.Json -and ($null -ne $Answer)) { Write-RawAnswer $Data $false }
    if (($Status -ge 300) -and ($Status -lt 400)) {
        Stop-WithMessage 6 ('The site answered HTTP ' + $Status + ' and sent the request on to another address. Set DEEPGE_SITE to the address the site is published at.')
    }
    if ($Status -eq 401) {
        $lines = New-Object System.Collections.Generic.List[string]
        if ($message -cne '') { $lines.Add($message) }
        if ($Settings.Token -cne '') {
            $lines.Add('The token in DEEPGE_TOKEN was not accepted by ' + $Settings.Site + '. Set it to a current access token.')
        } else {
            $lines.Add('Set DEEPGE_TOKEN to an access token for ' + $Settings.Site + '.')
        }
        Stop-WithMessage 7 ([string]::Join("`n", $lines))
    }
    $wait = Get-WholeNumber $error_['retry_after_seconds']
    if (($Status -eq 429) -or (($Status -eq 503) -and ($null -ne $wait))) {
        if ($null -ne $wait) { $advice = 'Wait ' + $wait + ' seconds.' } else { $advice = 'Wait before trying again.' }
        if ($message -ceq '') { $message = 'A limit refused the request.' }
        Stop-WithMessage 4 ($message + "`n" + $advice + ' This program does not retry by itself.')
    }
    if ((($Status -eq 400) -or ($Status -eq 413)) -and ($message -cne '')) { Stop-WithMessage 3 $message }
    if (($Status -eq 422) -and ($code -is [string]) -and ($code -ceq 'invalid_inputs')) {
        $lines = New-Object System.Collections.Generic.List[string]
        if ($message -cne '') { $lines.Add($message) }
        $problems = $error_['problems']
        if (Test-JsonArray $problems) {
            foreach ($problem in $problems) {
                if (-not (Test-JsonObject $problem)) { continue }
                $lines.Add('  ' + (Get-Text $problem['input']) + ': ' + (Get-Text $problem['message']))
                $options = $problem['options']
                if ((Test-JsonArray $options) -and ($options.Count -gt 0)) {
                    $shown = New-Object System.Collections.Generic.List[string]
                    foreach ($option in $options) { $shown.Add((Get-Text $option)) }
                    $total = Get-WholeNumber $problem['options_total']
                    $more = 0
                    if ($null -ne $total) { $more = [double]::Parse($total, $script:Invariant) - $shown.Count }
                    $line = '    Options: ' + [string]::Join(', ', $shown)
                    if ($more -gt 0) { $line += ' and ' + (Get-WholeNumber $more) + ' more' }
                    $lines.Add($line)
                }
            }
        }
        Stop-WithMessage 3 ([string]::Join("`n", $lines))
    }
    if (($Status -eq 409) -and ($code -is [string]) -and ($code -ceq 'results_not_ready') -and ((Get-Text $error_['job_status']) -ceq 'failed')) {
        if ($message -ceq '') { $message = 'This job has no results because it failed.' }
        Stop-WithMessage 5 $message
    }
    if ($message -cne '') { Stop-WithMessage 6 ('The site answered HTTP ' + $Status + ': ' + $message) }
    Stop-WithMessage 6 ('The site answered HTTP ' + $Status + '.')
}

# One request to the REST interface. The answer is Answer (the object) and Data (the bytes); a refusal ends the program with its exit code.
function Invoke-Api {
    param($Settings, [string]$Method, [string]$Path, $Body = $null, [int[]]$Expect = @(200), [string]$ContentType = 'application/json', [int]$TimeoutSeconds = 60)
    $reply = Send-Request -Settings $Settings -Method $Method -Url ($Settings.Site + '/api/v1/' + $Path) -Body $Body -Token $Settings.Token -ContentType $ContentType -TimeoutSeconds $TimeoutSeconds
    $answer = ConvertFrom-JsonBytes $reply.Data
    if (($reply.Status -ge 200) -and ($reply.Status -lt 300)) {
        if (($null -eq $answer) -or (-not ($Expect -contains $reply.Status))) { Stop-NotTheApi $Settings $reply.Status }
        return @{ Answer = $answer; Data = $reply.Data }
    }
    Stop-Refused $Settings $reply.Status $answer $reply.Data
}

# Every byte but a letter, a digit and _ . - ~ is written as %XX
function Get-Segment {
    param([string]$Value)
    $builder = New-Object System.Text.StringBuilder
    foreach ($byte in $script:Utf8.GetBytes($Value)) {
        if ((($byte -ge 48) -and ($byte -le 57)) -or (($byte -ge 65) -and ($byte -le 90)) -or (($byte -ge 97) -and ($byte -le 122)) -or ($byte -eq 45) -or ($byte -eq 46) -or ($byte -eq 95) -or ($byte -eq 126)) {
            [void]$builder.Append([char]$byte)
        } else {
            [void]$builder.Append('%').Append($byte.ToString('X2'))
        }
    }
    return $builder.ToString()
}

# The segment of a path that names a web server or a job. A name of one or two dots would be folded into the path by the HTTP library, so it is
# not sent.
function Get-PathSegment {
    param([string]$Value)
    if (($Value -ceq '.') -or ($Value -ceq '..')) { Stop-WithMessage 2 'A web server or a job cannot be named "." or "..".' }
    return Get-Segment $Value
}

function Get-JobPath {
    param([string]$JobId, [string]$Tail = '')
    return 'jobs/' + (Get-PathSegment $JobId) + $Tail
}

# A path as the file system has it: a relative one starts from where PowerShell is, which is not always where the process started.
function Get-FullPath {
    param([string]$Path)
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The request: the text of the file goes into the body as it is, so that a number is sent as it was written

# The text of the file and whether it holds a whole request (with "inputs") rather than the inputs alone. A file that starts with a byte order
# mark is read as what the mark says (UTF-8, or UTF-16 as Windows PowerShell 5.1 writes it with > and Out-File), and the mark is not part of the text.
function Read-Request {
    param([string]$Path)
    try {
        $bytes = [System.IO.File]::ReadAllBytes((Get-FullPath $Path))
    } catch {
        Stop-WithMessage 2 ('The file ' + $Path + ' cannot be read.')
    }
    try {
        if (($bytes.Length -ge 3) -and ($bytes[0] -eq 0xEF) -and ($bytes[1] -eq 0xBB) -and ($bytes[2] -eq 0xBF)) {
            $text = $script:StrictUtf8.GetString($bytes, 3, $bytes.Length - 3)
        } elseif (($bytes.Length -ge 2) -and ($bytes[0] -eq 0xFF) -and ($bytes[1] -eq 0xFE)) {
            $text = (New-Object System.Text.UnicodeEncoding -ArgumentList @($false, $false, $true)).GetString($bytes, 2, $bytes.Length - 2)
        } elseif (($bytes.Length -ge 2) -and ($bytes[0] -eq 0xFE) -and ($bytes[1] -eq 0xFF)) {
            $text = (New-Object System.Text.UnicodeEncoding -ArgumentList @($true, $false, $true)).GetString($bytes, 2, $bytes.Length - 2)
        } else {
            $text = $script:StrictUtf8.GetString($bytes)
        }
    } catch {
        Stop-WithMessage 2 ('The file ' + $Path + ' does not hold valid JSON.')
    }
    $parsed = ConvertFrom-JsonText $text
    if (-not $parsed.Ok) { Stop-WithMessage 2 ('The file ' + $Path + ' does not hold valid JSON.') }
    $value = $parsed.Value
    if (-not (Test-JsonObject $value)) {
        Stop-WithMessage 2 ('The file ' + $Path + ' must hold a JSON object: the inputs of the web server, or a whole request with "inputs" and optionally "preset".')
    }
    if ($value.Contains('dry_run')) {
        Stop-WithMessage 2 ('The file ' + $Path + ' has a "dry_run" entry. Remove it: "check" never submits, and "submit" always does.')
    }
    $whole = Test-JsonObject $value['inputs']
    foreach ($entry in $value.GetEnumerator()) {
        if (([string]$entry.Key -cne 'inputs') -and ([string]$entry.Key -cne 'preset')) { $whole = $false }
    }
    return @{ Text = $text.TrimEnd([char[]](32, 9, 10, 13)); Whole = $whole }
}

# The files to send as parts of the request, as Name (the input), FileName and Bytes, each read whole; one that cannot be read ends the program.
function Read-Files {
    param($Options)
    $files = New-Object System.Collections.Generic.List[object]
    if ($Options.ContainsKey('--file')) {
        foreach ($given in $Options['--file']) {
            $at = $given.IndexOf([char]61)
            $path = $given.Substring($at + 1)
            try {
                $bytes = [System.IO.File]::ReadAllBytes((Get-FullPath $path))
            } catch {
                Stop-WithMessage 2 ('The file ' + $path + ' cannot be read.')
            }
            $files.Add(@{ Name = $given.Substring(0, $at); FileName = [System.IO.Path]::GetFileName($path); Bytes = $bytes })
        }
    }
    return , $files
}

# The fields of a request that choose the rows of a table, as pieces of JSON text.
function Get-RowsAsked {
    param($Options)
    $pieces = New-Object System.Collections.Generic.List[string]
    foreach ($pair in @('--offset', 'offset'), @('--limit', 'limit')) {
        if ($Options.ContainsKey($pair[0])) {
            $pieces.Add('"' + $pair[1] + '":' + [System.Text.RegularExpressions.Regex]::Replace($Options[$pair[0]], '\A0+(?=[0-9])', ''))
        }
    }
    if ($Options.ContainsKey('--find')) { $pieces.Add('"find":' + (ConvertTo-JsonString $Options['--find'])) }
    if ($Options.ContainsKey('--sort-by')) { $pieces.Add('"sort_by":' + (ConvertTo-JsonString $Options['--sort-by'])) }
    if ($Options.ContainsKey('--descending')) { $pieces.Add('"descending":true') }
    return , $pieces
}

# What is sent for a request: the text of its file, the rows asked for and the files to send.
function Get-RequestOf {
    param([string]$Path, $Options)
    $request = Read-Request $Path
    $rows = Get-RowsAsked $Options
    $files = Read-Files $Options
    return @{ Text = $request.Text; Whole = $request.Whole; Rows = $rows; Files = $files }
}

# n random bytes as 2n hexadecimal digits.
function New-RandomHex {
    param([int]$Count)
    $bytes = New-Object byte[] $Count
    $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $generator.GetBytes($bytes) } finally { $generator.Dispose() }
    return [System.BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
}

# The body of a request and its content type: JSON, or a multipart body when there are files to send.
function Get-RequestContent {
    param($Request, [bool]$DryRun)
    $pieces = New-Object System.Collections.Generic.List[string]
    $pieces.AddRange([string[]]$Request.Rows)
    if ($DryRun) { $pieces.Add('"dry_run":true') }
    $text = $Request.Text
    if ($Request.Whole) {
        if ($pieces.Count -gt 0) { $text = $text.Substring(0, $text.Length - 1).TrimEnd([char[]](32, 9, 10, 13)) + ',' + [string]::Join(',', $pieces) + '}' }
    } else {
        $text = '{"inputs":' + $text
        if ($pieces.Count -gt 0) { $text += ',' + [string]::Join(',', $pieces) }
        $text += '}'
    }
    $body = $script:Utf8.GetBytes($text)
    if ($Request.Files.Count -eq 0) { return @{ Body = $body; ContentType = 'application/json' } }
    $boundary = 'deepge-' + (New-RandomHex 12)
    $stream = New-Object System.IO.MemoryStream
    try {
        $head = $script:Utf8.GetBytes('--' + $boundary + "`r`n" + 'Content-Disposition: form-data; name="request"' + "`r`n" + 'Content-Type: application/json' + "`r`n`r`n")
        $stream.Write($head, 0, $head.Length)
        $stream.Write($body, 0, $body.Length)
        $crlf = $script:Utf8.GetBytes("`r`n")
        $stream.Write($crlf, 0, $crlf.Length)
        foreach ($file in $Request.Files) {
            $fileName = [System.Text.RegularExpressions.Regex]::Replace($file.FileName, '[\r\n"]', '_')
            $head = $script:Utf8.GetBytes('--' + $boundary + "`r`n" + 'Content-Disposition: form-data; name="' + $file.Name + '"; filename="' + $fileName + '"' + "`r`n" + 'Content-Type: application/octet-stream' + "`r`n`r`n")
            $stream.Write($head, 0, $head.Length)
            $stream.Write($file.Bytes, 0, $file.Bytes.Length)
            $stream.Write($crlf, 0, $crlf.Length)
        }
        $tail = $script:Utf8.GetBytes('--' + $boundary + "--`r`n")
        $stream.Write($tail, 0, $tail.Length)
        $multipart = $stream.ToArray()
    } finally {
        $stream.Dispose()
    }
    return @{ Body = $multipart; ContentType = 'multipart/form-data; boundary=' + $boundary }
}

# The seconds a request may take: a request that carries files may take longer.
function Get-RequestTimeout {
    param($Request)
    if ($Request.Files.Count -gt 0) { return $script:UPLOAD_TIMEOUT }
    return $script:TIMEOUT
}

# A dry run of the request: its answer when it is valid; a request that is not valid ends the program with 3 and every input to correct.
function Invoke-CheckRequest {
    param($Settings, [string]$Server, $Request)
    $content = Get-RequestContent $Request $true
    $reply = Invoke-Api -Settings $Settings -Method 'POST' -Path ('workflows/' + (Get-PathSegment $Server) + '/jobs') -Body $content.Body -ContentType $content.ContentType -TimeoutSeconds (Get-RequestTimeout $Request)
    if ((-not (Test-True $reply.Answer['valid'])) -or (-not (Test-True $reply.Answer['dry_run']))) { Stop-NotTheApi $Settings 200 }
    return $reply
}

# The answer to a submission: a job that was submitted (with its job_id), or the table of a web server that shows published data.
function Submit-Request {
    param($Settings, [string]$Server, $Request)
    $content = Get-RequestContent $Request $false
    $reply = Invoke-Api -Settings $Settings -Method 'POST' -Path ('workflows/' + (Get-PathSegment $Server) + '/jobs') -Body $content.Body -Expect @(200, 202) -ContentType $content.ContentType -TimeoutSeconds (Get-RequestTimeout $Request)
    $answered = (Test-True $reply.Answer['answered_at_once']) -and (Test-JsonObject $reply.Answer['table'])
    if (((Get-Text $reply.Answer['job_id']) -ceq '') -and (-not $answered)) { Stop-NotTheApi $Settings 202 }
    return $reply
}

# ---------------------------------------------------------------------------------------------------------------------------------
# What is said about the answers

# The line before the sentence for the Methods section of a paper, which the site gives with the papers to cite.
$script:METHODS_LEAD = 'A sentence for the Methods section of a paper, where each number is a reference''s place in the list below:'

# The last words of an answer with results: the sentence for the Methods section of a paper, when the site gives one with the references, and then the papers
# to cite, as the site wrote them, byte for byte, as the last lines.
function Write-PapersToCite {
    param($Settings, $Citations)
    $block = $Citations
    if (-not (Test-JsonObject $block)) { $block = New-Object System.Collections.Specialized.OrderedDictionary }
    $referenceList = $block['reference_list']
    $head = 'The results were produced with DeepGE (' + $Settings.Site + ').'
    if (($referenceList -is [string]) -and ($referenceList -cne '')) {
        $sentence = $block['methods_sentence']
        if (($sentence -is [string]) -and ($sentence -cne '')) { Write-Text ($script:METHODS_LEAD + "`n`n" + $sentence + "`n`n") }
        Write-Text ($head + " Please list these references exactly as written:`n`n")
        Write-Text ($referenceList + "`n")
        return
    }
    $texts = New-Object System.Collections.Generic.List[string]
    $sections = $block['sections']
    if (Test-JsonArray $sections) {
        foreach ($item in $sections) {
            if ((Test-JsonObject $item) -and ($item['text'] -is [string]) -and ($item['text'] -cne '')) { $texts.Add($item['text']) }
        }
    }
    $more = ''
    if ($texts.Count -gt 0) { $more = "`n" + [string]::Join("`n`n", $texts) + "`n" }
    Write-Text ($head + "`n" + $more)
}

function Get-PartsText {
    param($Answer, [bool]$WithNotes)
    $builder = New-Object System.Text.StringBuilder
    $parts = $Answer['parts']
    if (Test-JsonArray $parts) {
        foreach ($part in $parts) {
            if (Test-JsonObject $part) {
                [void]$builder.Append('  ').Append((Get-Text $part['title'])).Append(': ').Append((Get-Text $part['status']))
                $note = Get-Text $part['note']
                if ($WithNotes -and ($note -cne '')) { [void]$builder.Append(' (').Append($note).Append(')') }
                [void]$builder.Append("`n")
            }
        }
    }
    if ($builder.Length -gt 0) { return "Parts:`n" + $builder.ToString() }
    return ''
}

function Get-TitleText {
    param($Answer)
    $name = Get-Text $Answer['web_server']
    $text = 'Job ' + (Get-Text $Answer['job_id'])
    if ($name -cne '') { $text += ' (' + $name + ')' }
    return $text + ': ' + (Get-Text $Answer['status']) + "`n"
}

function Get-LastMessages {
    param($Answer)
    $tail = Get-Text $Answer['log_tail']
    if ($tail -ceq '') { return '' }
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append("Last messages of the job:`n")
    foreach ($line in $tail.Split([char]10)) { [void]$builder.Append('  ').Append($line).Append("`n") }
    return $builder.ToString()
}

# What a job is said to be doing, by its status. These are the program's own words: the site's messages are written for an AI agent.
$script:STATUS_WORDS = @{
    'pending'    = 'The job is waiting its turn and starts by itself.'
    'submitted'  = 'The job is waiting its turn and starts by itself.'
    'creating'   = 'The job is starting while the model loads.'
    'running'    = 'The job is running.'
    'restarting' = 'The job is running.'
    'succeeded'  = 'The job finished and its results are ready.'
    'failed'     = 'The job failed.'
}

function Get-StatusWords {
    param($Answer)
    $status = Get-Text $Answer['status']
    if ($status -ceq '') { return '' }
    if ($script:STATUS_WORDS.ContainsKey($status)) { return $script:STATUS_WORDS[$status] }
    return 'The job is waiting to start.'
}

function Get-StatusText {
    param($Answer)
    $text = Get-TitleText $Answer
    foreach ($part in (Get-StatusWords $Answer), (Get-Text $Answer['note'])) {
        if ($part -cne '') { $text += $part + "`n" }
    }
    if ((Test-True $Answer['results_ready']) -and ((Get-Text $Answer['results_deleted_after']) -cne '')) {
        $text += 'Results are kept until ' + $Answer['results_deleted_after'] + ".`n"
    }
    return $text + (Get-PartsText $Answer $false) + (Get-LastMessages $Answer)
}

function Get-ResultsText {
    param($Answer, $Files)
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append((Get-TitleText $Answer))
    if (Test-False $Answer['complete']) { [void]$builder.Append("Not every part of the job has succeeded: these are the results of the parts that have.`n") }
    if ((Get-Text $Answer['results_deleted_after']) -cne '') { [void]$builder.Append('Results are kept until ').Append($Answer['results_deleted_after']).Append(".`n") }
    $links = $Answer['links']
    if ((Test-JsonObject $links) -and ((Get-Text $links['web']) -cne '')) { [void]$builder.Append('Web page: ').Append($links['web']).Append("`n") }
    if ((Get-Text $Answer['note']) -cne '') { [void]$builder.Append($Answer['note']).Append("`n") }
    [void]$builder.Append((Get-PartsText $Answer $true))
    if ($Files.Count -gt 0) {
        [void]$builder.Append("`nFiles:`n")
        foreach ($item in $Files) {
            $size = Get-WholeNumber $item['size_bytes']
            [void]$builder.Append('  ').Append((Get-Text $item['name'])).Append(' (').Append((Get-Text $item['kind']))
            if ($null -ne $size) { [void]$builder.Append(', ').Append($size).Append(' bytes') }
            [void]$builder.Append(")`n")
        }
        if (Test-True $Answer['more_files_than_listed']) { [void]$builder.Append("The job left more files than are listed here.`n") }
    }
    foreach ($item in $Files) {
        $preview = $item['preview']
        if ((Test-JsonObject $preview) -and ((Get-Text $preview['text']) -cne '')) {
            [void]$builder.Append("`n").Append((Get-Text $item['name'])).Append(", first lines:`n")
            foreach ($line in $preview['text'].Split([char]10)) { [void]$builder.Append('  ').Append($line).Append("`n") }
            if (Test-True $preview['truncated']) { [void]$builder.Append("  The table goes on.`n") }
        }
    }
    return $builder.ToString()
}

# A value of a table as one cell of a line of text. Any other value, a list or an object, is written as JSON.
function Get-TableCell {
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [string]) {
        if ($Value.IndexOfAny($script:TabCrLf) -ge 0) { return [System.Text.RegularExpressions.Regex]::Replace($Value, '[\t\r\n]+', ' ') }
        return $Value
    }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [decimal]) { return $Value.ToString($script:Invariant) }
    if ($Value -is [double]) {
        if ((-not [double]::IsInfinity($Value)) -and ($Value -eq [math]::Truncate($Value)) -and ([math]::Abs($Value) -lt 1e15)) { return ([long]$Value).ToString($script:Invariant) }
        return Format-Float $Value
    }
    return [System.Text.RegularExpressions.Regex]::Replace((ConvertTo-JsonText $Value), '[\t\r\n]+', ' ')
}

# The table of a web server that shows published data: which rows it holds, the sentence the page says of the search, then the rows.
function Get-TableText {
    param($Answer)
    $table = $Answer['table']
    if (-not (Test-JsonObject $table)) { $table = New-Object System.Collections.Specialized.OrderedDictionary }
    $rows = New-Object System.Collections.Generic.List[object]
    if (Test-JsonArray $table['rows']) {
        foreach ($row in $table['rows']) { if (Test-JsonArray $row) { $rows.Add($row) } }
    }
    $offset = Get-WholeNumber $table['offset']
    $nextOffset = Get-WholeNumber $table['next_offset']
    if ($table.Contains('matching_rows')) { $total = Get-WholeNumber $table['matching_rows'] } else { $total = Get-WholeNumber $table['total_rows'] }
    $builder = New-Object System.Text.StringBuilder
    if (($rows.Count -gt 0) -and ($null -ne $offset) -and ($null -ne $nextOffset) -and ($null -ne $total)) {
        [void]$builder.Append('Rows ').Append((Get-WholeSum $offset 1)).Append(' to ').Append($nextOffset).Append(' of ').Append($total).Append(".`n")
    }
    if ((Test-True $table['more']) -and ($null -ne $nextOffset)) {
        [void]$builder.Append('The table goes on: ask again with --offset ').Append($nextOffset).Append(" for the next rows.`n")
    }
    if ((Get-Text $Answer['note']) -cne '') { [void]$builder.Append($Answer['note']).Append("`n") }
    $columns = $table['columns']
    if ((Test-JsonArray $columns) -and ($columns.Count -gt 0)) {
        [void]$builder.Append("`n")
        $first = $true
        foreach ($column in $columns) {
            if (-not $first) { [void]$builder.Append("`t") }
            $first = $false
            [void]$builder.Append((Get-TableCell $column))
        }
        [void]$builder.Append("`n")
    }
    foreach ($row in $rows) {
        $first = $true
        foreach ($cell in $row) {
            if (-not $first) { [void]$builder.Append("`t") }
            $first = $false
            [void]$builder.Append((Get-TableCell $cell))
        }
        [void]$builder.Append("`n")
    }
    return $builder.ToString()
}

# What a job printed, as the status answer holds it: one log for a job, one for each part of a job in several parts.
function Get-LogsText {
    param($Answer)
    $builder = New-Object System.Text.StringBuilder
    $logs = $Answer['logs']
    if (-not (Test-JsonArray $logs)) { return '' }
    foreach ($entry in $logs) {
        if (-not (Test-JsonObject $entry)) { continue }
        $part = Get-Text $entry['part']
        if ($part -cne '') {
            $title = Get-Text $entry['title']
            if ($title -ceq '') { $title = $part }
            $whose = $title + ' (' + (Get-Text $entry['status']) + ')'
        } else {
            $whose = 'the job'
        }
        $offset = Get-WholeNumber $entry['offset']
        $shown = Get-WholeNumber $entry['lines_shown']
        $total = Get-WholeNumber $entry['total_lines']
        if (($null -ne $offset) -and ($null -ne $shown) -and ($null -ne $total) -and ([double]::Parse($shown, $script:Invariant) -gt 0)) {
            $where = ', lines ' + (Get-WholeSum $offset 1) + ' to ' + (Get-WholeSum $offset ([double]::Parse($shown, $script:Invariant))) + ' of ' + $total
        } elseif (($null -eq $total) -or ($total -ceq '0')) {
            $where = ', no lines yet'
        } else {
            $where = ''
        }
        [void]$builder.Append("`nLog of ").Append($whose).Append($where).Append(":`n")
        $lines = (Get-Text $entry['text']).TrimEnd([char]10)
        if ($lines -cne '') { [void]$builder.Append($lines).Append("`n") }
        $nextOffset = Get-WholeNumber $entry['next_offset']
        if ((Test-True $entry['more']) -and ($null -ne $nextOffset)) {
            [void]$builder.Append('The log goes on: ask again with ')
            if ($part -cne '') { [void]$builder.Append('--part ').Append($part).Append(' ') }
            [void]$builder.Append('--offset ').Append($nextOffset).Append(".`n")
        }
    }
    return $builder.ToString()
}

function Get-SavedText {
    param($Saved, [string]$Folder)
    $builder = New-Object System.Text.StringBuilder
    if ($Saved.Count -eq 1) { $plural = '' } else { $plural = 's' }
    [void]$builder.Append('Saved ').Append($Saved.Count).Append(' file').Append($plural).Append(' to ').Append($Folder).Append(":`n")
    foreach ($path in $Saved) { [void]$builder.Append('  ').Append($path).Append("`n") }
    return $builder.ToString()
}

# ---------------------------------------------------------------------------------------------------------------------------------
# Writing the files of a job to a folder

function Test-HasControl {
    param([string]$Text)
    return [System.Text.RegularExpressions.Regex]::IsMatch($Text, '[\x00-\x1f\x7f]')
}

# A text for a message, with a control character shown as ? so that it cannot act on the screen.
function Get-Printable {
    param([string]$Text)
    return [System.Text.RegularExpressions.Regex]::Replace($Text, '[\x00-\x1f\x7f]', '?')
}

# A name that stays in the folder and that the file system takes as it is. On Windows that leaves out the characters it does not allow in a name.
function Test-ValidName {
    param($Name)
    if (-not ($Name -is [string])) { return $false }
    if (($Name -ceq '') -or ($Name -ceq '.') -or ($Name -ceq '..')) { return $false }
    if ($Name.Contains('/') -or $Name.Contains('\')) { return $false }
    if (Test-HasControl $Name) { return $false }
    return ($Name.IndexOfAny($script:InvalidNameChars) -lt 0)
}

# Whether there is anything at the path.
function Test-PathExists {
    param([string]$Path)
    $full = Get-FullPath $Path
    return ([System.IO.File]::Exists($full) -or [System.IO.Directory]::Exists($full))
}

# One file to the path of its part: the status the site answered with ($null when it did not answer) and whether the file arrived whole.
function Receive-File {
    param([string]$Url, [string]$PartPath, $Size)
    $request = $null
    $response = $null
    $cancel = $null
    $source = $null
    $sink = $null
    $status = $null
    $whole = $false
    try {
        $verb = New-Object System.Net.Http.HttpMethod -ArgumentList 'GET'
        $request = New-Object System.Net.Http.HttpRequestMessage -ArgumentList @($verb, $Url)
        [void]$request.Headers.TryAddWithoutValidation('User-Agent', $script:CLIENT)
        $request.Headers.ConnectionClose = $true
        $cancel = New-Object System.Threading.CancellationTokenSource
        $cancel.CancelAfter($script:DOWNLOAD_TIMEOUT * 1000)
        $response = $script:Http.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead, $cancel.Token).GetAwaiter().GetResult()
        $status = [int]$response.StatusCode
        if ($status -eq 200) {
            $source = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $sink = New-Object System.IO.FileStream -ArgumentList @((Get-FullPath $PartPath), [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            $source.CopyToAsync($sink, 81920, $cancel.Token).GetAwaiter().GetResult()
            $sink.Dispose()
            $sink = $null
            $written = (New-Object System.IO.FileInfo -ArgumentList (Get-FullPath $PartPath)).Length
            $whole = ($null -eq $Size) -or ($written -eq $Size)
        }
    } catch {
        $whole = $false
    } finally {
        if ($null -ne $sink) { $sink.Dispose() }
        if ($null -ne $source) { $source.Dispose() }
        if ($null -ne $response) { $response.Dispose() }
        if ($null -ne $request) { $request.Dispose() }
        if ($null -ne $cancel) { $cancel.Dispose() }
    }
    return @{ Status = $status; Whole = $whole }
}

# Write every file of a job to `folder` under its own name; each file is written whole or not at all.
# Everything is checked before anything is written. The answer is Saved (the paths written) and Failure ($null, or the exit code and message
# of the writing that stopped).
function Save-Files {
    param($Settings, $Files, [string]$Folder, [bool]$Force)
    $saved = New-Object System.Collections.Generic.List[string]
    $names = New-Object System.Collections.Generic.List[object]
    foreach ($item in $Files) { $names.Add($item['name']) }
    # A name that differs only in capitals is the same name on Windows.
    if ([System.IO.Path]::DirectorySeparatorChar -eq [char]92) { $comparer = [System.StringComparer]::OrdinalIgnoreCase } else { $comparer = [System.StringComparer]::Ordinal }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList $comparer
    foreach ($name in $names) {
        if (-not (Test-ValidName $name)) {
            return @{ Saved = $saved; Failure = @{ Code = 6; Message = 'The site gave a file name that cannot be written safely: ' + (Get-Printable (Get-Text $name)) + '. Nothing was written.' } }
        }
        if (-not $seen.Add($name)) {
            return @{ Saved = $saved; Failure = @{ Code = 6; Message = 'The site listed the file name ' + $name + ' more than once. Nothing was written.' } }
        }
    }
    $base = $Folder.TrimEnd([char[]]('/', '\'))
    $targets = New-Object System.Collections.Generic.List[string]
    foreach ($name in $names) { $targets.Add($base + '/' + $name) }
    if (-not $Force) {
        $found = New-Object System.Text.StringBuilder
        foreach ($target in $targets) {
            if (Test-PathExists $target) { [void]$found.Append($target).Append(" already exists.`n") }
        }
        if ($found.Length -gt 0) {
            return @{ Saved = $saved; Failure = @{ Code = 2; Message = $found.ToString() + 'Nothing was written. Use --force to replace existing files, or choose another folder.' } }
        }
    }
    try {
        [void][System.IO.Directory]::CreateDirectory((Get-FullPath $Folder))
    } catch {
        return @{ Saved = $saved; Failure = @{ Code = 2; Message = 'The folder ' + $Folder + ' cannot be created.' } }
    }
    for ($index = 0; $index -lt $Files.Count; $index++) {
        $item = $Files[$index]
        $name = $names[$index]
        $target = $targets[$index]
        $url = $item['url']
        if (($url -is [string]) -and $url.StartsWith('/', [System.StringComparison]::Ordinal)) { $url = $Settings.Site + $url }
        if (-not (($url -is [string]) -and [System.Text.RegularExpressions.Regex]::IsMatch($url, '\Ahttps?://') -and (-not (Test-HasControl $url)))) {
            return @{ Saved = $saved; Failure = @{ Code = 6; Message = 'The file ' + $name + ' has no address to download it from.' } }
        }
        $part = $base + '/.' + $name + '.part'
        $size = $null
        $listed = $item['size_bytes']
        if (($listed -is [decimal]) -or (($listed -is [double]) -and (-not [double]::IsInfinity($listed)))) {
            if ($listed -eq [math]::Truncate($listed)) { $size = [double]$listed }
        }
        $status = $null
        $done = $false
        try {
            $received = Receive-File $url $part $size
            $status = $received.Status
            if ($received.Whole) {
                if (Test-PathExists $target) { [System.IO.File]::Delete((Get-FullPath $target)) }
                [System.IO.File]::Move((Get-FullPath $part), (Get-FullPath $target))
                $done = $true
            }
        } catch {
            $done = $false
        }
        if ($done) {
            $saved.Add($target)
            continue
        }
        try { [System.IO.File]::Delete((Get-FullPath $part)) } catch { $null = $_ }
        $note = ''
        if (($null -ne $status) -and ($status -ne 200)) { $note = ' (HTTP ' + $status + ')' }
        return @{ Saved = $saved; Failure = @{ Code = 6; Message = 'The file ' + $name + ' could not be downloaded' + $note + '.' } }
    }
    return @{ Saved = $saved; Failure = $null }
}

# ---------------------------------------------------------------------------------------------------------------------------------
# The commands

function Invoke-Servers {
    param($Settings, $Arguments, $Options)
    $reply = Invoke-Api -Settings $Settings -Method 'GET' -Path 'workflows'
    if ($Settings.Json) {
        Write-RawAnswer $reply.Data $false
        return 0
    }
    $servers = $reply.Answer['web_servers']
    if (-not (Test-JsonArray $servers)) { Stop-NotTheApi $Settings 200 }
    $ids = New-Object System.Collections.Generic.List[string]
    $runnable = New-Object System.Collections.Generic.List[string]
    $taglines = New-Object System.Collections.Generic.List[string]
    $width = 'Web server'.Length
    foreach ($server in $servers) {
        if (-not (Test-JsonObject $server)) { continue }
        $id = Get-Text $server['id']
        $ids.Add($id)
        if (Test-True $server['submittable']) { $runnable.Add('yes') } else { $runnable.Add('no') }
        $taglines.Add((Get-Text $server['tagline']))
        if ($id.Length -gt $width) { $width = $id.Length }
    }
    $width += 2
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('Web server'.PadRight($width)).Append('Can be run'.PadRight(12)).Append("What it does`n")
    for ($index = 0; $index -lt $ids.Count; $index++) {
        [void]$builder.Append($ids[$index].PadRight($width)).Append($runnable[$index].PadRight(12)).Append($taglines[$index]).Append("`n")
    }
    Write-Text $builder.ToString()
    return 0
}

function Invoke-Describe {
    param($Settings, $Arguments, $Options)
    $reply = Invoke-Api -Settings $Settings -Method 'GET' -Path ('workflows/' + (Get-PathSegment $Arguments[0]))
    Write-RawAnswer $reply.Data $false
    return 0
}

function Invoke-Check {
    param($Settings, $Arguments, $Options)
    $reply = Invoke-CheckRequest $Settings $Arguments[0] (Get-RequestOf $Arguments[1] $Options)
    if ($Settings.Json) { Write-RawAnswer $reply.Data $false } else { Write-Text ($script:VALID + "`n") }
    return 0
}

function Write-Submitted {
    param($Settings, $Answer, $Data, [bool]$ToError)
    if ($Settings.Json) {
        Write-RawAnswer $Data $ToError
    } else {
        $links = $Answer['links']
        $page = if (Test-JsonObject $links) { Get-Text $links['web'] } else { '' }
        $text = 'job_id: ' + $Answer['job_id'] + "`n"
        if ($page -cne '') { $text += 'The job was submitted and its page is ' + $page + "`n" }
        Write-Text $text $ToError
    }
}

# The answer of a web server that shows published data: the table, and last of all the papers to cite.
function Write-Table {
    param($Settings, $Answer, $Data)
    if ($Settings.Json) {
        Write-RawAnswer $Data $false
    } else {
        Write-Text ((Get-TableText $Answer) + "`n")
        Write-PapersToCite $Settings $Answer['citations']
    }
}

function Invoke-Submit {
    param($Settings, $Arguments, $Options)
    $reply = Submit-Request $Settings $Arguments[0] (Get-RequestOf $Arguments[1] $Options)
    if (Test-True $reply.Answer['answered_at_once']) {
        Write-Table $Settings $reply.Answer $reply.Data
    } else {
        Write-Submitted $Settings $reply.Answer $reply.Data $false
    }
    return 0
}

# The query of a status request: how long to hold the answer, and which part of the log to give.
function Get-StatusQuery {
    param($Options)
    $pieces = New-Object System.Collections.Generic.List[string]
    if ($Options.ContainsKey('--wait')) { $pieces.Add('wait=' + $Options['--wait']) }
    if ($Options.ContainsKey('--logs')) { $pieces.Add('logs=true') }
    foreach ($pair in @('--part', 'part'), @('--tail', 'tail'), @('--offset', 'offset')) {
        if ($Options.ContainsKey($pair[0])) { $pieces.Add($pair[1] + '=' + (Get-Segment $Options[$pair[0]])) }
    }
    if ($pieces.Count -gt 0) { return '?' + [string]::Join('&', $pieces) }
    return ''
}

function Invoke-Status {
    param($Settings, $Arguments, $Options)
    $reply = Invoke-Api -Settings $Settings -Method 'GET' -Path (Get-JobPath $Arguments[0] (Get-StatusQuery $Options))
    if ($Settings.Json) { Write-RawAnswer $reply.Data $false } else { Write-Text ((Get-StatusText $reply.Answer) + (Get-LogsText $reply.Answer)) }
    if ((Get-Text $reply.Answer['status']) -ceq 'failed') { return 5 }
    return 0
}

# Follow a job until it is done, telling its status each time it changes. A job that failed ends the program with 5, one that goes on too long with 6.
function Wait-ForJob {
    param($Settings, [string]$JobId, [bool]$ToError)
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $last = $null
    while ($true) {
        $remaining = $Settings.Limit - $clock.Elapsed.TotalSeconds
        if ($remaining -le 0) {
            Stop-WithMessage 6 ('The job did not end within ' + $Settings.LimitText + ' seconds. It keeps running on the site. Follow it again with "wait".')
        }
        $asked = $clock.Elapsed.TotalSeconds
        $hold = [int][math]::Min($script:HOLD, [math]::Ceiling($remaining))
        $reply = Invoke-Api -Settings $Settings -Method 'GET' -Path (Get-JobPath $JobId ('?wait=' + $hold))
        $answer = $reply.Answer
        $status = Get-Text $answer['status']
        if (($null -eq $last) -or ($status -cne $last)) {
            if ($Settings.Json) { Write-RawAnswer $reply.Data $ToError } else { $words = Get-StatusWords $answer; Write-Text ($(if ($words -cne '') { $status + ': ' + $words } else { $status }) + "`n") $ToError }
            $last = $status
        }
        if (Test-True $answer['done']) {
            if ($status -ceq 'failed') {
                if (-not $Settings.Json) { Write-Text (Get-LastMessages $answer) $ToError }
                Stop-Program 5
            }
            return
        }
        if ($clock.Elapsed.TotalSeconds - $asked -lt 1) {
            $rest = [math]::Max(0, [math]::Min($script:PAUSE, $Settings.Limit - $clock.Elapsed.TotalSeconds))
            Start-Sleep -Milliseconds ([int](1000 * $rest))
        }
    }
}

function Invoke-Wait {
    param($Settings, $Arguments, $Options)
    Wait-ForJob $Settings $Arguments[0] $false
    return 0
}

# The results of a job: what the site lists, the files written when asked, and last of all the papers to cite.
function Show-Results {
    param($Settings, [string]$JobId, $Options)
    $reply = Invoke-Api -Settings $Settings -Method 'GET' -Path (Get-JobPath $JobId '/results')
    $answer = $reply.Answer
    $files = New-Object System.Collections.Generic.List[object]
    if (Test-JsonArray $answer['files']) {
        foreach ($item in $answer['files']) { if (Test-JsonObject $item) { $files.Add($item) } }
    }
    $saved = New-Object System.Collections.Generic.List[string]
    $failure = $null
    $folder = ''
    if ($Options.ContainsKey('--download')) {
        $folder = $Options['--download']
        $outcome = Save-Files $Settings $files $folder ($Options.ContainsKey('--force'))
        $saved = $outcome.Saved
        $failure = $outcome.Failure
    }
    if ($Settings.Json) {
        Write-RawAnswer $reply.Data $false
        if ($saved.Count -gt 0) { Write-Text (Get-SavedText $saved $folder) $true }
    } else {
        $text = Get-ResultsText $answer $files
        if ($saved.Count -gt 0) { $text += "`n" + (Get-SavedText $saved $folder) }
        Write-Text ($text + "`n")
        Write-PapersToCite $Settings $answer['citations']
    }
    if ($null -ne $failure) { Stop-WithMessage $failure.Code $failure.Message }
}

function Invoke-Results {
    param($Settings, $Arguments, $Options)
    Show-Results $Settings $Arguments[0] $Options
    return 0
}

function Invoke-Cite {
    param($Settings, $Arguments, $Options)
    if ($Options.ContainsKey('--job')) {
        $reply = Invoke-Api -Settings $Settings -Method 'GET' -Path (Get-JobPath $Options['--job'] '/citations')
        $block = $reply.Answer
    } elseif ($Arguments.Count -gt 0) {
        $reply = Invoke-Api -Settings $Settings -Method 'GET' -Path ('workflows/' + (Get-PathSegment $Arguments[0]) + '/citations')
        $block = $reply.Answer
    } else {
        $reply = Invoke-Api -Settings $Settings -Method 'GET' -Path ''
        $block = $reply.Answer['citations']
    }
    if ($Settings.Json) { Write-RawAnswer $reply.Data $false } else { Write-PapersToCite $Settings $block }
    return 0
}

function Invoke-Run {
    param($Settings, $Arguments, $Options)
    $server = $Arguments[0]
    $request = Get-RequestOf $Arguments[1] $Options
    $toError = [bool]$Settings.Json
    [void](Invoke-CheckRequest $Settings $server $request)
    Write-Text ($script:VALID + "`n") $toError
    $reply = Submit-Request $Settings $server $request
    if (Test-True $reply.Answer['answered_at_once']) {
        Write-Table $Settings $reply.Answer $reply.Data
        return 0
    }
    Write-Submitted $Settings $reply.Answer $reply.Data $toError
    Wait-ForJob $Settings $reply.Answer['job_id'] $toError
    Show-Results $Settings $reply.Answer['job_id'] $Options
    return 0
}

# The exit code of the program. What a command leaves in the output stream is not data and is not shown: the last thing it answers is its code.
function Invoke-Main {
    param([string[]]$Argv)
    try {
        $parsed = Read-CommandLine $Argv
        $settings = New-Settings $parsed.Options
        $script:Http = New-HttpClient
        $arguments = $parsed.Arguments
        $options = $parsed.Options
        switch -CaseSensitive ($parsed.Command) {
            'servers' { $answers = @(Invoke-Servers $settings $arguments $options) }
            'describe' { $answers = @(Invoke-Describe $settings $arguments $options) }
            'check' { $answers = @(Invoke-Check $settings $arguments $options) }
            'submit' { $answers = @(Invoke-Submit $settings $arguments $options) }
            'status' { $answers = @(Invoke-Status $settings $arguments $options) }
            'wait' { $answers = @(Invoke-Wait $settings $arguments $options) }
            'results' { $answers = @(Invoke-Results $settings $arguments $options) }
            'cite' { $answers = @(Invoke-Cite $settings $arguments $options) }
            'run' { $answers = @(Invoke-Run $settings $arguments $options) }
        }
        return [int]$answers[$answers.Count - 1]
    } catch {
        $problem = $_.Exception
        if (($problem.Message -ceq 'deepge-stop') -and $problem.Data.Contains('code')) { return [int]$problem.Data['code'] }
        Write-Text ('The program stopped on an error it did not expect: ' + $problem.Message + "`n") $true
        return 6
    } finally {
        if ($null -ne $script:Http) { $script:Http.Dispose() }
        if ($null -ne $script:OldOutputEncoding) { try { [Console]::OutputEncoding = $script:OldOutputEncoding } catch { $null = $_ } }
    }
}

$script:ExitCode = @(Invoke-Main $args)
exit ([int]$script:ExitCode[$script:ExitCode.Count - 1])
