"""What a web server asks of a request, and what a request says, read from the web server's own config.

Nothing here is written per web server: the inputs, their options and ranges, which of them show for which choices, the presets
and the examples are the ones the page is built from (``config.yaml``), so a web server is open to a program as soon as its config
loads. A request is held to the rules the page applies: ``Input.coerce_value`` decides what an input takes, ``input_states`` decides
what the form shows and what a hidden input is sent as, and ``validate_and_process_inputs_sync`` decides what is missing.
"""

import difflib
import os
import re
from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import Any

from ..actions import run_action
from ..common import TextareaUpload, validate_and_process_inputs_sync
from .. import lookup
from ..form_values import Problem, coerce_requested, example_values
from ..input_states import default_form_data, sub_workflow_enabled, visible_inputs
from ..job_controller import NO_ANALYSIS_ENABLED
from ..utils import run_io_bound
from ..workflow.models import ConditionalExample, ExampleInputsConfig, Input, Workflow, as_text

# The most text one text input takes; a long text (a sequence, a list) is held to the size of the request instead.
MAX_TEXT = 4096
# The most options listed beside an input in a message about a wrong choice.
MAX_LISTED = 12
# The most candidates listed in an answer; a choice is held to all of those found, not only to the ones listed.
MAX_CANDIDATES = 200
# Names a request may not set: the job's own identifier is made by the server.
RESERVED = ("job_id",)
# What is said of an input that shows only for certain choices: in a refusal when it is missing, and beside ``must_provide``.
# ``{when}`` is the choices that show the input, in the words of the form; ``{choices}`` the inputs that decide, each with the values
# a request can send; ``{web_server}`` the id of the web server.
HINT = "This input applies only when {when}. Other values of {choices} ask for other inputs, which the description of '{web_server}' lists, each with the `shown_when` that says which choices show it."
MUST_PROVIDE_NOTE = "`must_provide` is what the form of '{web_server}' asks for as it opens, with no choice of {choices} changed. Other values of those inputs ask for other inputs instead, and each input's `shown_when` says which choices show it."
# A text input given a value that is neither text nor a number; ``{name}`` is the input.
NOT_TEXT = "'{name}' takes text or a number, not true or false, a list or an object: send the value as text."

# How an input is named to a program: the kind of value it takes, not the widget the page draws for it.
_KINDS = {
    "text": "text", "textarea": "long_text", "number": "number", "slider": "number",
    "dropdown": "choice", "radio": "choice", "checkbox": "switch", "toggle": "switch",
    "file": "file", "aggrid": "choice",
}  # fmt: skip


def refusal(workflow: Workflow) -> str | None:
    """Why a web server cannot be run by a program, in a sentence for a person, or ``None`` when it can."""
    if workflow.frontend_only and not lookup.supports(workflow):
        return "This web server shows published data on its web page and runs no jobs, so a program cannot run it."
    for inp in workflow.inputs:
        if inp.required and inp.field_type == "aggrid" and not inp.selection_key:
            return "This web server needs a choice from a table that can only be made on its web page, so a program cannot run it."
    return None


def _table_choices(inp: Input) -> list[str]:
    """The values a table input offers: the ``selection_key`` column of its rows."""
    rows = (inp.aggrid_options or {}).get("rowData")
    if not (inp.selection_key and isinstance(rows, list)):
        return []
    return [str(row[inp.selection_key]) for row in rows if isinstance(row, dict) and inp.selection_key in row]


def _filled_by_page(inp: Input) -> bool:
    """A choice with no options of its own: the page fills it in from what the visitor typed, so any text is a value."""
    return inp.field_type in ("dropdown", "radio") and not inp.options


def _condition_words(workflow: Workflow, visible_if: Mapping[str, Any]) -> str:
    """The choices that show an input, in the words of the form: ``Input Format is FASTA and Input Method is Enter FASTA Text``."""
    by_name = {inp.name: inp for inp in workflow.inputs}
    parts = []
    for name, wanted in visible_if.items():
        controller = by_name.get(name)
        labels = controller.option_labels() if controller else {}
        shown = [labels.get(str(item), str(item)) for item in (wanted if isinstance(wanted, list) else [wanted])]
        parts.append(f"{controller.label if controller else name} is {shown[0] if len(shown) == 1 else 'one of ' + ', '.join(shown)}")
    return " and ".join(parts)


def _values_of(controller: Input | None) -> list[str]:
    """What a request can send for an input that decides which others show: the keys of its options, or true and false for a switch."""
    if controller is None:
        return []
    if controller.field_type in ("checkbox", "toggle"):
        return ["true", "false"]
    return list(controller.option_labels())


def _choices_words(workflow: Workflow, names: list[str]) -> str:
    """The inputs that decide what shows, each with the values a request can send: ``input_format`` (FASTA, Gene Symbol) and ``species`` (Human, Mouse)."""
    by_name = {inp.name: inp for inp in workflow.inputs}
    parts = []
    for name in names:
        values = _values_of(by_name.get(name))
        parts.append(f"`{name}` ({', '.join(values)})" if values else f"`{name}`")
    return ", ".join(parts[:-1]) + (" and " if len(parts) > 1 else "") + parts[-1] if parts else ""


def hint(workflow: Workflow, form_data: Mapping[str, Any], name: str) -> str | None:
    """What more to tell the sender about an input in trouble that the form shows now only because of the choices made, or ``None``.

    An input the choices hide is explained already, in the problem itself.
    """
    inp = next((candidate for candidate in workflow.inputs if candidate.name == name), None)
    if inp is None or not inp.visible_if or name not in visible_inputs(workflow, dict(form_data)):
        return None
    return HINT.format(when=_condition_words(workflow, inp.visible_if), choices=_choices_words(workflow, list(inp.visible_if)), web_server=workflow.id)


def must_provide_note(workflow: Workflow, names: list[str]) -> str | None:
    """What to add beside ``must_provide`` when some of its inputs show only for certain choices, or ``None`` when none does."""
    by_name = {inp.name: inp for inp in workflow.inputs}
    deciding = list(dict.fromkeys(name for asked in names if (inp := by_name.get(asked)) for name in (inp.visible_if or {})))
    if not deciding:
        return None
    return MUST_PROVIDE_NOTE.format(choices=_choices_words(workflow, deciding), web_server=workflow.id)


def describe_input(workflow: Workflow, inp: Input) -> dict[str, Any] | None:
    """One input as a program reads it, or ``None`` for a button of the page, which holds no value."""
    kind = _KINDS.get(inp.field_type)
    if kind is None or (inp.field_type == "aggrid" and workflow.frontend_only):
        return None   # a button of the page holds no value, and the table of a web server that shows published data is its answer, not an input
    entry: dict[str, Any] = {"name": inp.name, "label": inp.label, "type": kind}
    if inp.required:
        entry["required"] = True
    if kind == "choice":
        if inp.field_type == "aggrid":
            options: list[str] | dict[str, str] = _table_choices(inp)
            default = str(inp.default) if inp.default is not None and str(inp.default) in options else None
        else:
            options = inp.option_labels()
            default = inp.initial_value()
        button = workflow.action_filling(inp.name) if _filled_by_page(inp) else None
        if options:
            entry["options"] = list(options) if isinstance(options, dict) and all(k == v for k, v in options.items()) else options
        elif button:
            entry["candidates_found_in"] = button.source_input
            entry["how_to_choose"] = (
                "Send the request without this input (a dry run is enough): the answer lists the candidates the web server finds "
                "there, and this input then takes one of them."
            )
        elif _filled_by_page(inp):
            entry["any_text"] = True
        if default is not None:
            entry["default"] = default
    elif kind == "switch":
        entry["default"] = inp.initial_value()
    elif kind == "number":
        entry.update({bound: getattr(inp, bound) for bound in ("min", "max", "step") if getattr(inp, bound) is not None})
        if inp.default is not None:
            entry["default"] = inp.default
    elif kind == "file":
        entry["accepts"] = list(inp.allowed_extensions or [])
        entry["example"] = FILE_EXAMPLE.format(ending=(entry["accepts"] or [".txt"])[0])
    elif inp.initial_value():
        entry["default"] = inp.initial_value()
    if inp.placeholder and kind in ("text", "long_text"):
        entry["example"] = inp.placeholder[:300]
    for key, value in (("help", inp.help_text), ("group", inp.group), ("shown_when", inp.visible_if),
                       ("max_lines", inp.max_lines), ("at_least_one_of", inp.any_of_group)):
        if value:
            entry[key] = value
    return entry


def must_provide(workflow: Workflow) -> list[str]:
    """The inputs a request has to give when it chooses nothing else: required, showing in the form as it opens, and with no value
    of their own."""
    showing = visible_inputs(workflow, default_form_data(workflow))
    asked = [inp.name for inp in workflow.inputs
             if inp.required and inp.name in showing and inp.field_type in _KINDS and inp.initial_value() in (None, "")]
    return asked + [name for name in lookup.required_inputs(workflow) if name not in asked]


def examples(workflow: Workflow) -> list[dict[str, Any]]:
    """The examples the page loads, one for each choice they are written for, as requests a program can send.

    Each is the inputs the example fills for that state of the form, held to the inputs that show in it. An example that loads a file
    from the server's own disk has no request of its own to give: the text input beside it carries the same example.
    """
    config = workflow.example_inputs
    if not config:
        return []
    conditions: list[dict[str, Any]]
    if isinstance(config, ExampleInputsConfig):
        conditions = [example.condition for example in config.conditional or []] or [{}]
    else:
        conditions = [example.condition for example in config if isinstance(example, ConditionalExample)] or [{}]
    by_name = {inp.name: inp for inp in workflow.inputs}
    found = []
    for condition in conditions:
        state: dict[str, Any] = {**default_form_data(workflow), **condition}
        values = example_values(config, state)
        showing = visible_inputs(workflow, {**state, **values})
        shown = {name: value for name, value in values.items() if name in showing and name in by_name}
        if shown and not any(by_name[name].field_type == "file" for name in shown):
            found.append({"when": dict(condition), "inputs": shown})
    return found


def describe(workflow: Workflow) -> dict[str, Any]:
    """What a program needs to fill the form of a web server: its inputs, presets and examples."""
    why_not = refusal(workflow)
    return {
        "submittable": why_not is None,
        **({"not_submittable_because": why_not} if why_not else {}),
        **({"answers_at_once": True} if lookup.supports(workflow) else {}),
        "must_provide": (needed := must_provide(workflow)),
        **({"must_provide_note": note} if (note := must_provide_note(workflow, needed)) else {}),
        "inputs": [entry for entry in (describe_input(workflow, inp) for inp in workflow.inputs) if entry],
        "presets": workflow.presets or {},
        "examples": examples(workflow) if why_not is None else [],
    }


@dataclass
class Uploaded:
    """A file sent as a part of a request: the file as the page's upload makes it, and whether it holds nothing but blanks."""

    file: Any
    blank: bool


@dataclass
class Resolved:
    """A request read against a web server: what the form holds, the files it carries, and what could not be taken."""

    form_data: dict[str, Any] = field(default_factory=dict)
    uploaded_files: dict[str, TextareaUpload] = field(default_factory=dict)
    problems: list[Problem] = field(default_factory=list)


def _listed(options: list[str]) -> str:
    return ", ".join(options[:MAX_LISTED]) + (f" and {len(options) - MAX_LISTED} more" if len(options) > MAX_LISTED else "")


# The longest a file's name may be for a value of one line to be read as a name and not as the text of a file.
FILE_NAME_CHARS = 260
# How the value of a file input is given, as the description of the input shows it.
FILE_EXAMPLE = "{{\"filename\": \"<name>{ending}\", \"content\": \"<the text the file holds>\"}}"
FILE_NAME_GIVEN = ("'{name}' takes what the file holds, not its name: '{value}' is a name. Read the file and give its text, as text "
                   "or as {{\"filename\": ..., \"content\": ...}}.")


def _is_file_name(inp: Input, text: Any) -> bool:
    """Whether the text given for a file is only the name of one: a single line that ends in one of the endings the input takes.

    A file of these inputs is never one line that ends so, and a name given where the text belongs would be run as if it were the file.
    """
    allowed = tuple(ext.lower() for ext in inp.allowed_extensions or [])
    if not allowed or not isinstance(text, str):
        return False
    line = text.strip()
    return bool(line) and len(line) <= FILE_NAME_CHARS and "\n" not in line and "\r" not in line and line.lower().endswith(allowed)


def _take_file(inp: Input, raw: Any, resolved: Resolved) -> None:
    """A file input takes the text of the file, as text or with a name: ``{"filename": "target.fa", "content": ">seq1\\n..."}``, or a file sent as a part of the request."""
    if isinstance(raw, Uploaded):
        content, name, empty = None, raw.file.name, raw.blank or raw.file.size() == 0
    else:
        content, name = (raw.get("content"), raw.get("filename")) if isinstance(raw, Mapping) else (raw, None)
        empty = not isinstance(content, str) or not content.strip()
    if empty:
        resolved.problems.append(Problem(inp.name, (f"'{inp.name}' takes what the file holds, not where it is: give the text of the "
                                                    "file, or {\"filename\": ..., \"content\": ...}. A request sent to the API can carry "
                                                    "the file itself as a part.")))
        return
    if not isinstance(raw, Uploaded) and _is_file_name(inp, content):
        resolved.problems.append(Problem(inp.name, FILE_NAME_GIVEN.format(name=inp.name, value=content.strip()[:100])))
        return
    wanted = inp.primary_upload_filename() or "input.txt"
    # no directory, only plain characters: the name is kept for its ending, which the input holds to its list
    filename = re.sub(r"[^A-Za-z0-9._-]", "_", os.path.basename(name.replace("\\", "/")))[:100].strip("._") if isinstance(name, str) else ""
    filename = filename or wanted
    allowed = [ext.lower() for ext in inp.allowed_extensions or []]
    if allowed and os.path.splitext(filename)[1].lower() not in allowed:
        resolved.problems.append(Problem(inp.name, f"'{inp.name}' takes a file that ends in {', '.join(allowed)}."))
        return
    if isinstance(raw, Uploaded):
        raw.file.name = filename
        resolved.uploaded_files[inp.name] = raw.file
    else:
        resolved.uploaded_files[inp.name] = TextareaUpload(name=filename, type="text/plain", content=content)
    resolved.form_data[inp.name] = filename


def _take_table_choice(inp: Input, raw: Any, resolved: Resolved) -> None:
    choices = _table_choices(inp)
    if isinstance(raw, bool) or not isinstance(raw, str | int | float) or str(raw) not in choices:
        resolved.problems.append(Problem(inp.name, f"{raw!r} is not one of the choices of '{inp.name}'. Choices: {_listed(choices)}."))
        return
    resolved.form_data[inp.name] = str(raw)


def _explained(inp: Input, problem: Problem) -> Problem:
    """What ``coerce_value`` said, with what the input does take."""
    message = problem.message
    if inp.field_type in ("dropdown", "radio"):
        message += f" Options: {_listed(list(inp.option_labels()))}."
    elif inp.field_type in ("number", "slider") and (inp.min is not None or inp.max is not None):
        message += f" It takes a number from {'any' if inp.min is None else inp.min} to {'any' if inp.max is None else inp.max}."
    return Problem(problem.input, message)


def _read(workflow: Workflow, asked: Mapping[str, Any], preset: str | None) -> Resolved:
    """The form as the preset and the request leave it, with a problem for each value an input does not take."""
    asked = {name: raw for name, raw in asked.items() if raw is not None}   # nothing sent for an input leaves it as it is
    resolved = Resolved()
    by_name = {inp.name: inp for inp in workflow.inputs}
    presets = workflow.presets or {}
    resolved.form_data = {inp.name: inp.initial_value() for inp in workflow.inputs
                          if inp.field_type not in ("file", "aggrid", "action_button")}
    for inp in workflow.inputs:
        if inp.field_type == "aggrid" and inp.default is not None and str(inp.default) in _table_choices(inp):
            resolved.form_data[inp.name] = str(inp.default)

    settable: dict[str, Any] = {}
    for name, raw in asked.items():
        inp = by_name.get(name)
        if inp is None or name in RESERVED:
            near = difflib.get_close_matches(name, [n for n in by_name if n not in RESERVED], n=1, cutoff=0.6)
            resolved.problems.append(Problem(name, f"This web server has no input called '{name}'." + (f" Did you mean '{near[0]}'?" if near else "")))
        elif inp.field_type == "action_button":
            resolved.problems.append(Problem(name, f"'{name}' is a button on the web page and takes no value here."))
        elif isinstance(raw, Uploaded) and inp.field_type != "file":
            resolved.problems.append(Problem(name, f"'{name}' does not take a file: give its value in the part called 'request'."))
        elif inp.field_type == "file":
            _take_file(inp, raw, resolved)
        elif inp.field_type == "aggrid" and workflow.frontend_only:
            resolved.problems.append(Problem(name, f"'{name}' is the table of results on the web page: the answer to a request holds the table, so nothing is sent for it."))
        elif inp.field_type == "aggrid":
            _take_table_choice(inp, raw, resolved)
        elif _filled_by_page(inp) or inp.field_type == "text":
            text = as_text(raw)
            if text is None:
                resolved.problems.append(Problem(name, NOT_TEXT.format(name=name)))
            elif len(text) > MAX_TEXT:
                resolved.problems.append(Problem(name, f"'{name}' takes text of up to {MAX_TEXT} characters; a longer text goes in a long text input."))
            else:
                resolved.form_data[name] = text
        else:
            settable[name] = raw
    if preset is not None and preset not in presets:
        resolved.problems.append(Problem("preset", f"This web server has no preset called '{preset}'. Presets: {_listed(list(presets)) or 'none'}."))

    values, problems = coerce_requested(workflow, settable, preset)
    resolved.form_data.update(values)
    resolved.problems.extend(_explained(by_name[problem.input], problem) for problem in problems)
    if resolved.problems:
        return resolved

    showing = visible_inputs(workflow, resolved.form_data)
    for name in asked:
        condition = by_name[name].visible_if
        if name not in showing and condition:
            resolved.problems.append(Problem(name, f"'{name}' is not used with the choices made. It applies when {_condition_words(workflow, condition)}."))
    return resolved


class Unavailable(Exception):
    """The candidates of a choice could not be worked out, which is no fault of the request."""


class Notes:
    """Stands where the page puts its notifications and keeps what a button's function tells the visitor, to give to the sender."""

    def __init__(self) -> None:
        self.said: list[str] = []

    def notify(self, message: Any, *_: Any, **__: Any) -> None:
        self.said.append(" ".join(str(message).split()))


async def _find_choice(workflow: Workflow, inp: Input, button: Input, form_data: dict[str, Any]) -> Problem | None:
    """Hold a choice the form offers only after a button to the candidates the button finds in what was typed before it."""
    chosen = form_data.get(inp.name)
    source = button.source_input
    if not chosen and not inp.required:
        return None
    if source and not form_data.get(source):
        return Problem(inp.name, f"'{inp.name}' is chosen from the candidates the web server finds in '{source}', which is empty. Fill in '{source}' first.")
    notes = Notes()
    try:
        found = await run_action(workflow.id, button, form_data, notes)
    except Exception as error:
        raise Unavailable(inp.name) from error
    candidates = [item for item in found or [] if isinstance(item, str)]
    if not candidates:
        return Problem(inp.name, " ".join(notes.said) or f"The web server finds no candidate in '{source}'.")
    if chosen in candidates:
        return None
    cut = len(candidates) > MAX_CANDIDATES
    return Problem(
        inp.name,
        f"'{inp.name}' takes one of the {len(candidates)} candidates the web server finds in '{source}'" + (f" (the first {MAX_CANDIDATES} are listed)" if cut else "")
        + (f"; {chosen!r} is not one of them." if chosen else "."),
        tuple(candidates[:MAX_CANDIDATES]),
        len(candidates),
    )


def _validate(workflow: Workflow, resolved: Resolved) -> None:
    """Add a problem for each required input the form still holds nothing for, by the page's own check, and one when the form turns off
    every analysis of a web server that runs its analyses in parts, which the submission refuses."""
    results, _ = validate_and_process_inputs_sync(workflow.inputs, dict(resolved.form_data), (*resolved.uploaded_files,))
    resolved.problems.extend(Problem(result["input_name"], result["error_message"]) for result in results if not result["is_valid"])
    resolved.problems.extend(Problem(name, f"'{name}' is needed: the search has nothing to look for without it.")
                             for name in lookup.required_inputs(workflow) if not str(resolved.form_data.get(name) or "").strip())
    parts = workflow.sub_workflows or []
    if parts and not any(sub_workflow_enabled(sub, resolved.form_data) for sub in parts):
        switches = list(dict.fromkeys(name for sub in parts for name in sub.enabled_if or {}))
        quoted = [f"`{name}`" for name in switches]
        named = " or ".join([", ".join(quoted[:-1]), quoted[-1]] if len(quoted) > 1 else quoted)
        resolved.problems.append(Problem(switches[0], f"{NO_ANALYSIS_ENABLED} Turn one on: {named}."))


async def resolve(workflow: Workflow, asked: Mapping[str, Any], preset: str | None = None) -> Resolved:
    """Read a request against a web server's form, the way the page reads what a visitor does.

    The form starts as it opens, then the preset sets its values and the request's own override them, each held to what its input
    takes. The request is refused where the page could not have said it: an input the form does not have, an input the choices made
    do not show, a choice that is none of the candidates a button finds, a missing required input. Every problem is named with its
    input, so a program can correct all of them at once. ``Unavailable`` is raised when a button's function fails.
    """
    resolved = await run_io_bound(_read, workflow, asked, preset)
    if resolved.problems:
        return resolved
    showing = visible_inputs(workflow, resolved.form_data)
    for inp in workflow.inputs:
        button = workflow.action_filling(inp.name)
        if button and inp.name in showing and _filled_by_page(inp):
            problem = await _find_choice(workflow, inp, button, resolved.form_data)
            if problem:
                resolved.problems.append(problem)
    if not resolved.problems:
        await run_io_bound(_validate, workflow, resolved)
    return resolved
