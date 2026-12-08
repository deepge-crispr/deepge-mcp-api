"""The examples a web server's help page lists under Sample Outputs, as a program can read them.

A worked example is a stored result under ``examples/<id>/``, kept permanently, and the help page of its web server links it as
``#### [**Title**](/examples/<id>)``. Nothing else names an example, so what a program is told about the examples of a web server is
read from the text a visitor reads, and an id means an example exactly where a visitor can open it.
"""

import re
from typing import Any

from ..s3_manager import ExampleS3Manager
from ..state import get_workflows
from ..workflow.models import Workflow

_ID = r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
_LINK = re.compile(rf"^\s*#### \[\*\*(.+?)\*\*\]\(/examples/({_ID})\)\s*$")
_HEADING = re.compile(r"^\s*## Sample Outputs\s*$")
_NEXT_HEADING = re.compile(r"^\s*## \S")

# What a help page lists is fixed once its config is loaded, so it is read once; the web server is kept beside it to know the entry is
# still for the web server that is loaded.
_LISTED: dict[str, tuple[Workflow, list[tuple[str, str]]]] = {}


def sample_outputs(workflow: Workflow) -> list[tuple[str, str]]:
    """The title and the id of every example the help page of ``workflow`` lists, in the order it lists them."""
    held = _LISTED.get(workflow.id)
    if held is None or held[0] is not workflow:
        found: list[tuple[str, str]] = []
        inside = False
        for line in (workflow.help_page or "").splitlines():
            if _HEADING.match(line):
                inside = True
            elif inside and _NEXT_HEADING.match(line):
                break
            elif inside and (link := _LINK.match(line)):
                found.append((link.group(1), link.group(2)))
        held = _LISTED[workflow.id] = (workflow, found)
    return held[1]


def named(example_id: str) -> tuple[Workflow, str] | None:
    """The web server and the title of the example with this id, or ``None`` when no help page lists one by that id."""
    for workflow in get_workflows().values():
        for title, listed in sample_outputs(workflow):
            if listed == example_id:
                return workflow, title
    return None


async def record(example_id: str) -> dict[str, Any] | None:
    """The record of a stored example, as the example page reads it, or ``None`` when nothing is stored under the id."""
    async with ExampleS3Manager() as s3:
        found = await s3.read_json_file(f"{s3.get_job_prefix(example_id)}metadata.json")
    return found if isinstance(found, dict) else None
