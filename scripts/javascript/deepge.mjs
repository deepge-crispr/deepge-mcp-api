#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
// Run the web servers of a DeepGE site from the command line, through the REST interface of the site.
//
// This file needs Node.js and nothing else: no packages. Run it as `node deepge.mjs --help`. The Python, shell and R versions in the folders
// beside this one have the same command line, say the same words and end with the same exit codes.
import { lstat, mkdir, readFile, rename, rm, stat } from "node:fs/promises";
import { createWriteStream } from "node:fs";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";

const DEFAULT_SITE = "https://deepcrispr.info";
const HOLD = 25; // seconds a status request asks the site to hold its answer: the most the site takes (the `wait` parameter of its schema)
const PAUSE = 5; // seconds to rest when the site answered a status request at once
const DEFAULT_LIMIT = 7200; // seconds that `wait` and `run` follow a job
const TIMEOUT = 60; // seconds one request may take; a status request that the site holds for up to HOLD seconds fits in it
const CLIENT = "deepge-client";

const HELP = `deepge: run the web servers of a DeepGE site from the command line.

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
  DEEPGE_WAIT_LIMIT  Seconds that "wait" and "run" follow a job before they stop. Default: 7200 (2 hours).

A command that shows results ends with the papers to cite. List them exactly as written.

Exit codes:
  0  done
  2  the command line is wrong
  3  the site refused the request as wrong; nothing was submitted
  4  a limit refused the request; wait as long as the message says, then try again
  5  the job failed
  6  the site could not be reached, or answered something else
  7  signing in is needed
`;

const COMMANDS = {
  servers: {
    usage: "deepge servers [--json]",
    options: ["--json"],
    min: 0,
    max: 0,
    help: `List the web servers of the site: the id to use in the other commands, whether a program can run the web server, and what it
does.

With --json, print the answer of the site as it came.`,
  },
  describe: {
    usage: "deepge describe <web_server> [--json]",
    options: ["--json"],
    min: 1,
    max: 1,
    help: `Show what a web server takes and gives, as the site describes them: its inputs and their options, its presets,
ready examples and the text the website shows about it.
The answer is JSON, printed as the site sent it. --json prints the same.`,
  },
  check: {
    usage: "deepge check <web_server> <inputs.json> [--json]",
    options: ["--json"],
    min: 2,
    max: 2,
    help: `Check a request without submitting it. It says that the request is valid, or lists every input to correct. Nothing is submitted
and nothing is counted.

<inputs.json> holds the inputs of the web server as a JSON object, for example {"<input>": "<value>"}: "describe" lists the inputs and
gives ready examples. It may instead hold a whole request, {"inputs": {...}, "preset": "name"}, where "preset" is optional. Do not put "dry_run"
in the file.

With --json, print the answer of the site as it came.`,
  },
  submit: {
    usage: "deepge submit <web_server> <inputs.json> [--json]",
    options: ["--json"],
    min: 2,
    max: 2,
    help: `Submit a job and print its job_id. A request that is wrong is refused with every input to correct, and costs nothing. Follow
the job with "wait" or "status".

<inputs.json> holds the inputs of the web server as a JSON object, for example {"<input>": "<value>"}: "describe" lists the inputs and
gives ready examples. It may instead hold a whole request, {"inputs": {...}, "preset": "name"}, where "preset" is optional. Do not put "dry_run"
in the file.

With --json, print the answer of the site as it came.`,
  },
  status: {
    usage: "deepge status <job_id> [--wait SECONDS] [--json]",
    options: ["--json", "--wait"],
    min: 1,
    max: 1,
    help: `Show where a job stands, once. With --wait, the site holds its answer for up to SECONDS while the job is not done. The exit
code is 5 when the job failed.

With --json, print the answer of the site as it came.`,
  },
  wait: {
    usage: "deepge wait <job_id> [--json]",
    options: ["--json"],
    min: 1,
    max: 1,
    help: `Follow a job until it is done, printing its status each time it changes. The exit code is 5 when the job failed, and 6 when it
did not end within DEEPGE_WAIT_LIMIT seconds (the job keeps running; follow it again).

With --json, print the answer of the site as it came, each time the status changes.`,
  },
  results: {
    usage: "deepge results <job_id> [--download DIR] [--force] [--json]",
    options: ["--json", "--download", "--force"],
    min: 1,
    max: 1,
    help: `Show the files of a job, the first lines of its tables and the papers to cite. With --download, write every file to DIR (made if
it is not there) under its own name. A file that is already there is not replaced unless --force is given. The papers to cite come
last: list them exactly as written.

With --json, print the answer of the site as it came; the papers to cite are in it.`,
  },
  cite: {
    usage: "deepge cite [<web_server> | --job <job_id>] [--json]",
    options: ["--json", "--job"],
    min: 0,
    max: 1,
    help: `Show the papers to cite: those of DeepGE itself, of a web server, or of a job (the papers of its web server and those that the
options of the job add). List them exactly as written.

With --json, print the answer of the site as it came.`,
  },
  run: {
    usage: "deepge run <web_server> <inputs.json> [--download DIR] [--force] [--json]",
    options: ["--json", "--download", "--force"],
    min: 2,
    max: 2,
    help: `Check the request, submit it, wait for the job and show the results, ending with the papers to cite. It stops at the first step
that fails, with the exit code of that step.

<inputs.json> holds the inputs of the web server as a JSON object, for example {"<input>": "<value>"}: "describe" lists the inputs and
gives ready examples. It may instead hold a whole request, {"inputs": {...}, "preset": "name"}, where "preset" is optional. Do not put "dry_run"
in the file.

With --json, the steps are told on stderr and the results are printed as the site sent them.`,
  },
};

const VALUE_OPTIONS = ["--wait", "--download", "--job"];
const ALL_OPTIONS = ["--json", "--force", "--wait", "--download", "--job"];

const VALID = "The request is valid. Nothing was submitted and nothing was counted.";

/** End the program with an exit code, after what was to be said has been said. */
class Stop extends Error {
  constructor(code) {
    super(String(code));
    this.code = code;
  }
}

const say = (text, stream = process.stdout) => {
  stream.write(text);
};
const sayRaw = (data, stream = process.stdout) => {
  stream.write(Buffer.concat([data, Buffer.from("\n")]));
};
const die = (code, message) => {
  say(message + "\n", process.stderr);
  throw new Stop(code);
};
const notTheApi = (settings, status) => die(6, `The answer of ${settings.site} is not what the DeepGE API gives (HTTP ${status}).`);
const sleep = (seconds) => new Promise((resolve) => setTimeout(resolve, seconds * 1000));
const clock = () => performance.now() / 1000;
const has = (object, key) => Object.prototype.hasOwnProperty.call(object, key);

// ---------------------------------------------------------------------------------------------------------------------------------
// The command line

/** The command, its arguments and its options; the help of the program or of the command is shown here, a wrong line ends here. */
function parseCommandLine(argv) {
  if (argv.length === 0) die(2, 'No command given. Run "deepge --help" to see the commands.');
  if (["--help", "-h", "help"].includes(argv[0])) {
    say(HELP);
    throw new Stop(0);
  }
  const command = argv[0];
  if (!has(COMMANDS, command)) die(2, `Unknown command '${command}'. Run "deepge --help" to see the commands.`);
  const spec = COMMANDS[command];
  const rest = argv.slice(1);
  if (rest.includes("--help") || rest.includes("-h")) {
    say(`Usage: ${spec.usage}\n\n${spec.help}\n`);
    throw new Stop(0);
  }
  const args = [];
  const options = {};
  let i = 0;
  while (i < rest.length) {
    const token = rest[i];
    i += 1;
    if (token.length > 1 && token.startsWith("-")) {
      let name = token;
      let equals = false;
      let value = "";
      if (token.startsWith("--") && token.includes("=")) {
        const at = token.indexOf("=");
        name = token.slice(0, at);
        equals = true;
        value = token.slice(at + 1);
      }
      if (!ALL_OPTIONS.includes(name)) die(2, `Unknown option '${token}'. Run "deepge ${command} --help" to see the options.`);
      if (!spec.options.includes(name)) die(2, `'deepge ${command}' does not take ${name}.`);
      if (VALUE_OPTIONS.includes(name)) {
        if (!equals) {
          if (i >= rest.length || (rest[i].length > 1 && rest[i].startsWith("-"))) die(2, `${name} needs a value.`);
          value = rest[i];
          i += 1;
        }
        if (value === "") die(2, `${name} needs a value.`);
        options[name] = value;
      } else {
        if (equals) die(2, `${name} takes no value.`);
        options[name] = true;
      }
    } else {
      args.push(token);
    }
  }
  if (has(options, "--force") && !has(options, "--download")) die(2, "--force goes with --download.");
  if (has(options, "--wait") && !/^[0-9]+(\.[0-9]+)?$/.test(options["--wait"])) die(2, "--wait takes a number of seconds.");
  if (command === "cite" && has(options, "--job") && args.length > 0) die(2, "Give a web server or --job, not both.");
  if (args.length < spec.min) die(2, `Missing argument. Usage: ${spec.usage}`);
  if (args.length > spec.max) die(2, `Too many arguments. Usage: ${spec.usage}`);
  return [command, args, options];
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The site and the requests to it

/** Where the site is and who asks, from the environment; what is wrong with it ends the program. */
class Settings {
  constructor(options) {
    this.json = has(options, "--json");
    const site = ((process.env.DEEPGE_SITE || "").trim() || DEFAULT_SITE).replace(/\/+$/, "");
    const found = /^(https?):\/\/([^/?#]+)((?:\/[^?#]*)?)$/.exec(site);
    if (!found || found[2].includes("@")) {
      die(2, "DEEPGE_SITE must be an address that starts with http:// or https://, such as https://deepcrispr.info, and holds no user name or password.");
    }
    this.site = site;
    const token = process.env.DEEPGE_TOKEN || "";
    if (token.includes("\n") || token.includes("\r")) die(2, "DEEPGE_TOKEN must be one line of text.");
    const host = /^(\[[^\]]*\]|[^:]*)/.exec(found[2])[0].toLowerCase();
    const onThisComputer = host === "localhost" || host === "[::1]" || /^127(\.[0-9]{1,3}){3}$/.test(host);
    if (token && found[1] !== "https" && !onThisComputer) {
      die(2, "DEEPGE_TOKEN is not sent over an unencrypted connection to another computer. Use an address that starts with https:// as DEEPGE_SITE.");
    }
    this.token = token;
    const limit = process.env.DEEPGE_WAIT_LIMIT || "";
    if (limit && !/^[1-9][0-9]*$/.test(limit)) die(2, "DEEPGE_WAIT_LIMIT takes a whole number of seconds, greater than zero.");
    this.limit = limit ? Number(limit) : DEFAULT_LIMIT;
  }
}

/** One request. The answer is [status, bytes]; a site that cannot be reached ends the program. A redirect is not followed: it would carry the request, and the token with it, to another address. */
async function fetchBytes(settings, method, url, body, token) {
  const headers = { Accept: "application/json", "User-Agent": CLIENT };
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== null) headers["Content-Type"] = "application/json";
  try {
    const response = await fetch(url, {
      method,
      headers,
      body: body === null ? undefined : body,
      redirect: "manual",
      signal: AbortSignal.timeout(TIMEOUT * 1000),
    });
    return [response.status, Buffer.from(await response.arrayBuffer())];
  } catch {
    return die(6, `Could not reach ${settings.site}. Check the address and your internet connection.`);
  }
}

/** The JSON object in the bytes, or null when they are anything else. */
function asObject(data) {
  try {
    const value = JSON.parse(new TextDecoder("utf-8").decode(data));
    return value !== null && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

const textOf = (value) => (typeof value === "string" ? value : "");
const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
/** A number of an answer as the digits of a whole number, or null. */
const wholeNumber = (value) => (typeof value === "number" && Number.isFinite(value) ? String(Math.trunc(value)) : null);

/** Say why the site did not take a request, in the words of the site where it has some, and end with the exit code of that kind of refusal. */
function refuse(settings, status, answer, data) {
  const error = answer && isObject(answer.error) ? answer.error : {};
  const message = textOf(error.message);
  const code = error.code;
  if (settings.json && answer !== null) sayRaw(data);
  if (status >= 300 && status < 400) {
    die(6, `The site answered HTTP ${status} and sent the request on to another address. Set DEEPGE_SITE to the address the site is published at.`);
  }
  if (status === 401) {
    const lines = message ? [message] : [];
    lines.push(
      settings.token
        ? `The token in DEEPGE_TOKEN was not accepted by ${settings.site}. Set it to a current access token.`
        : `Set DEEPGE_TOKEN to an access token for ${settings.site}.`,
    );
    die(7, lines.join("\n"));
  }
  if (status === 429) {
    const wait = wholeNumber(error.retry_after_seconds);
    const advice = wait ? `Wait ${wait} seconds.` : "Wait before trying again.";
    die(4, `${message || "A limit refused the request."}\n${advice} This program does not retry by itself.`);
  }
  if (status === 422 && code === "invalid_inputs") {
    const lines = message ? [message] : [];
    for (const problem of Array.isArray(error.problems) ? error.problems : []) {
      if (!isObject(problem)) continue;
      lines.push(`  ${textOf(problem.input)}: ${textOf(problem.message)}`);
      if (Array.isArray(problem.options) && problem.options.length > 0) {
        const shown = problem.options.map(textOf);
        const total = wholeNumber(problem.options_total);
        const more = total ? Number(total) - shown.length : 0;
        lines.push(`    Options: ${shown.join(", ")}${more > 0 ? ` and ${more} more` : ""}`);
      }
    }
    die(3, lines.join("\n"));
  }
  if (status === 409 && code === "results_not_ready" && error.job_status === "failed") {
    die(5, message || "This job has no results because it failed.");
  }
  die(6, message ? `The site answered HTTP ${status}: ${message}` : `The site answered HTTP ${status}.`);
}

/** One request to the REST interface. The answer is [object, bytes]; a refusal ends the program with its exit code. */
async function call(settings, method, path, body = null, expect = 200) {
  const [status, data] = await fetchBytes(settings, method, `${settings.site}/api/v1/${path}`, body, settings.token);
  const answer = asObject(data);
  if (status >= 200 && status < 300) {
    if (answer === null || status !== expect) notTheApi(settings, status);
    return [answer, data];
  }
  return refuse(settings, status, answer, data);
}

// what encodeURIComponent leaves as it is, beyond what Python, R and jq leave
const segment = (value) => encodeURIComponent(value).replace(/[!'()*]/g, (c) => "%" + c.charCodeAt(0).toString(16).toUpperCase());
const jobPath = (jobId, tail = "") => `jobs/${segment(jobId)}${tail}`;

// ---------------------------------------------------------------------------------------------------------------------------------
// The request: the text of the file goes into the body as it is, so that a number is sent as it was written

/** The text of the file and whether it holds a whole request (with "inputs") rather than the inputs alone. */
async function readRequest(path) {
  let text;
  try {
    const bytes = await readFile(path);
    try {
      text = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    } catch {
      die(2, `The file ${path} does not hold valid JSON.`);
    }
  } catch (error) {
    if (error instanceof Stop) throw error;
    die(2, `The file ${path} cannot be read.`);
  }
  let value;
  try {
    value = JSON.parse(text);
  } catch {
    die(2, `The file ${path} does not hold valid JSON.`);
  }
  if (!isObject(value)) {
    die(2, `The file ${path} must hold a JSON object: the inputs of the web server, or a whole request with "inputs" and optionally "preset".`);
  }
  if (has(value, "dry_run")) die(2, `The file ${path} has a "dry_run" entry. Remove it: "check" never submits, and "submit" always does.`);
  return [text.trimEnd(), isObject(value.inputs) && Object.keys(value).every((key) => key === "inputs" || key === "preset")];
}

function requestBody([text, whole], dryRun) {
  if (whole) return Buffer.from(dryRun ? `${text.slice(0, -1).trimEnd()},"dry_run":true}` : text, "utf-8");
  return Buffer.from(`{"inputs":${text}${dryRun ? ',"dry_run":true}' : "}"}`, "utf-8");
}

/** A dry run of the request: its answer when it is valid; a request that is not valid ends the program with 3 and every input to correct. */
async function checkRequest(settings, server, request) {
  const [answer, data] = await call(settings, "POST", `workflows/${segment(server)}/jobs`, requestBody(request, true));
  if (answer.valid !== true || answer.dry_run !== true) notTheApi(settings, 200);
  return [answer, data];
}

async function submitRequest(settings, server, request) {
  const [answer, data] = await call(settings, "POST", `workflows/${segment(server)}/jobs`, requestBody(request, false), 202);
  if (!textOf(answer.job_id)) notTheApi(settings, 202);
  return [answer, data];
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What is said about the answers

/** The last words of an answer with results: the papers to cite, as the site wrote them, byte for byte. */
function papersToCite(settings, citations) {
  const block = isObject(citations) ? citations : {};
  const referenceList = block.reference_list;
  const head = `The results were produced with DeepGE (${settings.site}).`;
  if (typeof referenceList === "string" && referenceList !== "") {
    say(`${head} Please list these references exactly as written:\n\n`);
    say(`${referenceList}\n`);
    return;
  }
  const sections = Array.isArray(block.sections) ? block.sections : [];
  const texts = sections.filter((item) => isObject(item) && typeof item.text === "string" && item.text !== "").map((item) => item.text);
  say(`${head}\n${texts.length > 0 ? `\n${texts.join("\n\n")}\n` : ""}`);
}

function partsOf(answer, withNotes) {
  const lines = [];
  for (const part of Array.isArray(answer.parts) ? answer.parts : []) {
    if (isObject(part)) {
      const line = `  ${textOf(part.title)}: ${textOf(part.status)}`;
      lines.push(line + (withNotes && textOf(part.note) ? ` (${part.note})` : ""));
    }
  }
  return lines.length > 0 ? `Parts:\n${lines.map((line) => `${line}\n`).join("")}` : "";
}

function titleOf(answer) {
  const name = textOf(answer.web_server);
  return `Job ${textOf(answer.job_id)}${name ? ` (${name})` : ""}: ${textOf(answer.status)}\n`;
}

function lastMessages(answer) {
  const tail = textOf(answer.log_tail);
  return tail ? `Last messages of the job:\n${tail.split("\n").map((line) => `  ${line}\n`).join("")}` : "";
}

function statusText(answer) {
  let text = titleOf(answer);
  for (const field of ["message", "note"]) text += textOf(answer[field]) ? `${answer[field]}\n` : "";
  if (answer.results_ready === true && textOf(answer.results_deleted_after)) text += `Results are kept until ${answer.results_deleted_after}.\n`;
  return text + partsOf(answer, false) + lastMessages(answer);
}

function resultsText(answer, files) {
  let text = titleOf(answer);
  if (answer.complete === false) text += "Not every part of the job has succeeded: these are the results of the parts that have.\n";
  if (textOf(answer.results_deleted_after)) text += `Results are kept until ${answer.results_deleted_after}.\n`;
  if (isObject(answer.links) && textOf(answer.links.web)) text += `Web page: ${answer.links.web}\n`;
  if (textOf(answer.note)) text += `${answer.note}\n`;
  text += partsOf(answer, true);
  if (files.length > 0) {
    text += "\nFiles:\n";
    for (const item of files) {
      const size = wholeNumber(item.size_bytes);
      text += `  ${textOf(item.name)} (${textOf(item.kind)}${size !== null ? `, ${size} bytes` : ""})\n`;
    }
    if (answer.more_files_than_listed === true) text += "The job left more files than are listed here.\n";
  }
  for (const item of files) {
    const preview = item.preview;
    if (isObject(preview) && textOf(preview.text) !== "") {
      text += `\n${textOf(item.name)}, first lines:\n`;
      text += preview.text.split("\n").map((line) => `  ${line}\n`).join("");
      if (preview.truncated === true) text += "  The table goes on.\n";
    }
  }
  return text;
}

const savedText = (saved, folder) => `Saved ${saved.length} file${saved.length === 1 ? "" : "s"} to ${folder}:\n${saved.map((path) => `  ${path}\n`).join("")}`;

// ---------------------------------------------------------------------------------------------------------------------------------
// Writing the files of a job to a folder

const hasControl = (text) => /[\u0000-\u001f\u007f]/.test(text);
/** A text for a message, with a control character shown as ? so that it cannot act on the screen. */
const printable = (text) => text.replace(/[\u0000-\u001f\u007f]/g, "?");
const validName = (name) => typeof name === "string" && !["", ".", ".."].includes(name) && !/[/\\]/.test(name) && !hasControl(name);

async function exists(path) {
  try {
    await lstat(path);
    return true;
  } catch {
    return false;
  }
}

/**
 * Write every file of a job to `folder` under its own name; each file is written whole or not at all.
 * Everything is checked before anything is written. The answer is [the paths written, null or [exit code, message] when the writing stopped].
 */
async function download(settings, files, folder, force) {
  const names = files.map((item) => item.name);
  for (let index = 0; index < names.length; index += 1) {
    if (!validName(names[index])) return [[], [6, `The site gave a file name that cannot be written safely: ${printable(textOf(names[index]))}. Nothing was written.`]];
    if (names.slice(0, index).includes(names[index])) return [[], [6, `The site listed the file name ${names[index]} more than once. Nothing was written.`]];
  }
  const base = folder.replace(/\/+$/, "");
  const targets = names.map((name) => `${base}/${name}`);
  const found = [];
  if (!force) for (const path of targets) if (await exists(path)) found.push(path);
  if (found.length > 0) {
    return [[], [2, `${found.map((path) => `${path} already exists.\n`).join("")}Nothing was written. Use --force to replace existing files, or choose another folder.`]];
  }
  try {
    await mkdir(folder, { recursive: true });
  } catch {
    return [[], [2, `The folder ${folder} cannot be created.`]];
  }
  const saved = [];
  for (let index = 0; index < files.length; index += 1) {
    const item = files[index];
    const name = names[index];
    const target = targets[index];
    let url = item.url;
    if (typeof url === "string" && url.startsWith("/")) url = settings.site + url;
    if (!(typeof url === "string" && /^https?:\/\//.test(url) && !hasControl(url))) return [saved, [6, `The file ${name} has no address to download it from.`]];
    const part = `${base}/.${name}.part`;
    let status = null;
    let done = false;
    try {
      const response = await fetch(url, { headers: { "User-Agent": CLIENT }, redirect: "manual", signal: AbortSignal.timeout(TIMEOUT * 1000) });
      status = response.status;
      if (status === 200 && response.body) {
        await pipeline(Readable.fromWeb(response.body), createWriteStream(part));
        const size = item.size_bytes;
        if (!Number.isInteger(size) || (await stat(part)).size === size) {
          await rename(part, target);
          done = true;
        }
      } else {
        await response.arrayBuffer();
      }
    } catch {
      done = false;
    }
    if (done) {
      saved.push(target);
      continue;
    }
    await rm(part, { force: true });
    return [saved, [6, `The file ${name} could not be downloaded${status && status !== 200 ? ` (HTTP ${status})` : ""}.`]];
  }
  return [saved, null];
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The commands

async function commandServers(settings) {
  const [answer, data] = await call(settings, "GET", "workflows");
  if (settings.json) {
    sayRaw(data);
    return 0;
  }
  if (!Array.isArray(answer.web_servers)) notTheApi(settings, 200);
  const rows = answer.web_servers
    .filter(isObject)
    .map((s) => [textOf(s.id), s.submittable === true ? "yes" : "no", textOf(s.tagline)]);
  const width = Math.max("Web server".length, ...rows.map((row) => row[0].length)) + 2;
  say(`${"Web server".padEnd(width)}${"Can be run".padEnd(12)}What it does\n`);
  for (const [name, runnable, tagline] of rows) say(`${name.padEnd(width)}${runnable.padEnd(12)}${tagline}\n`);
  return 0;
}

async function commandDescribe(settings, args) {
  const [, data] = await call(settings, "GET", `workflows/${segment(args[0])}`);
  sayRaw(data);
  return 0;
}

async function commandCheck(settings, args) {
  const [, data] = await checkRequest(settings, args[0], await readRequest(args[1]));
  if (settings.json) sayRaw(data);
  else say(`${VALID}\n`);
  return 0;
}

function tellSubmitted(settings, answer, data, stream) {
  if (settings.json) {
    sayRaw(data, stream);
  } else {
    const message = textOf(answer.message);
    say(`job_id: ${answer.job_id}\n${message ? `${message}\n` : ""}`, stream);
  }
}

async function commandSubmit(settings, args) {
  const [answer, data] = await submitRequest(settings, args[0], await readRequest(args[1]));
  tellSubmitted(settings, answer, data, process.stdout);
  return 0;
}

async function commandStatus(settings, args, options) {
  const [answer, data] = await call(settings, "GET", jobPath(args[0], has(options, "--wait") ? `?wait=${options["--wait"]}` : ""));
  if (settings.json) sayRaw(data);
  else say(statusText(answer));
  return answer.status === "failed" ? 5 : 0;
}

/** Follow a job until it is done, telling its status each time it changes. A job that failed ends the program with 5, one that goes on too long with 6. */
async function follow(settings, jobId, stream) {
  const started = clock();
  let last = null;
  for (;;) {
    const remaining = settings.limit - (clock() - started);
    if (remaining <= 0) die(6, `The job did not end within ${settings.limit} seconds. It keeps running on the site. Follow it again with "wait".`);
    const asked = clock();
    const [answer, data] = await call(settings, "GET", jobPath(jobId, `?wait=${Math.min(HOLD, Math.ceil(remaining))}`));
    const status = textOf(answer.status);
    if (status !== last) {
      if (settings.json) sayRaw(data, stream);
      else say(`${status}: ${textOf(answer.message)}\n`, stream);
      last = status;
    }
    if (answer.done === true) {
      if (status === "failed") {
        if (!settings.json) say(lastMessages(answer), stream);
        throw new Stop(5);
      }
      return;
    }
    if (clock() - asked < 1) await sleep(Math.max(0, Math.min(PAUSE, settings.limit - (clock() - started))));
  }
}

async function commandWait(settings, args) {
  await follow(settings, args[0], process.stdout);
  return 0;
}

/** The results of a job: what the site lists, the files written when asked, and last of all the papers to cite. */
async function showResults(settings, jobId, options) {
  const [answer, data] = await call(settings, "GET", jobPath(jobId, "/results"));
  const files = Array.isArray(answer.files) ? answer.files.filter(isObject) : [];
  const folder = options["--download"];
  const [saved, failure] = folder ? await download(settings, files, folder, has(options, "--force")) : [[], null];
  if (settings.json) {
    sayRaw(data);
    say(saved.length > 0 ? savedText(saved, folder) : "", process.stderr);
  } else {
    say(`${resultsText(answer, files)}${saved.length > 0 ? `\n${savedText(saved, folder)}` : ""}\n`);
    papersToCite(settings, answer.citations);
  }
  if (failure) die(failure[0], failure[1]);
}

async function commandResults(settings, args, options) {
  await showResults(settings, args[0], options);
  return 0;
}

async function commandCite(settings, args, options) {
  let answer;
  let data;
  let block;
  if (has(options, "--job")) {
    [answer, data] = await call(settings, "GET", jobPath(options["--job"], "/citations"));
    block = answer;
  } else if (args.length > 0) {
    [answer, data] = await call(settings, "GET", `workflows/${segment(args[0])}/citations`);
    block = answer;
  } else {
    [answer, data] = await call(settings, "GET", "");
    block = answer.citations;
  }
  if (settings.json) sayRaw(data);
  else papersToCite(settings, block);
  return 0;
}

async function commandRun(settings, args, options) {
  const server = args[0];
  const request = await readRequest(args[1]);
  const stream = settings.json ? process.stderr : process.stdout;
  await checkRequest(settings, server, request);
  say(`${VALID}\n`, stream);
  const [answer, data] = await submitRequest(settings, server, request);
  tellSubmitted(settings, answer, data, stream);
  await follow(settings, answer.job_id, stream);
  await showResults(settings, answer.job_id, options);
  return 0;
}

const HANDLERS = {
  servers: commandServers,
  describe: commandDescribe,
  check: commandCheck,
  submit: commandSubmit,
  status: commandStatus,
  wait: commandWait,
  results: commandResults,
  cite: commandCite,
  run: commandRun,
};

async function main(argv) {
  try {
    const [command, args, options] = parseCommandLine(argv);
    return await HANDLERS[command](new Settings(options), args, options);
  } catch (error) {
    if (error instanceof Stop) return error.code;
    throw error;
  }
}

// a reader that stops early (| head) is not an error
process.stdout.on("error", (error) => {
  if (error.code === "EPIPE") process.exit(0);
  throw error;
});
const code = await main(process.argv.slice(2));
await Promise.all([process.stdout, process.stderr].map((stream) => new Promise((resolve) => stream.write("", resolve))));
process.exit(code);
