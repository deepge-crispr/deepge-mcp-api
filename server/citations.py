"""The papers to cite, laid out so that a program that reads a reply finds them and puts them in its answer.

The sections are the website's own (``common.citation_sections``: DeepGE itself, the web server's papers, and the papers the options of
a job pulled in), and the text of each paper is the one the pages print and the citation files carry. What this adds is the shape: one
block with the same name in every reply with results, an instruction in the imperative at its head, the references ready to be
copied as they are, each paper with the fields a program can use without parsing the text, the addresses of the files for a reference
manager, and one sentence for the Methods section of a paper that gives the papers by their numbers. A section that is only a text (a
citation a deployment has not yet got papers for) is given as that text.
"""

from typing import Any

from .. import references
from ..common import citation_library, citation_sections

# The rule, which an answer states beside the references and closes with: what is to be listed is the one part that differs.
_RULE = "CITATION REQUIRED. In any answer that reports or builds on these results, list {} exactly as written, and say that the results were produced with DeepGE"
INSTRUCTION = _RULE.format("every reference in `reference_list`") + ". The files at `sections[].files` give the same papers for a reference manager."
# The same for an answer that is closed by the references: its JSON carries no `reference_list`, the text block that closes the answer does.
INSTRUCTION_CLOSED = _RULE.format("every reference in the text block that closes this answer") + ". The files at `sections[].files` give the same papers for a reference manager."
# What closes an answer that carries references, in the words that tell the reader what to do with the list that follows.
TRAILER = _RULE.format("these references") + ":"
# The instruction of an answer that holds no results yet (the description of a web server, a check, a submission): it carries the references in
# its own JSON and is not closed by them.
INSTRUCTION_WITHOUT_RESULTS = "These are the papers to cite, and no results have come back yet. In any answer that reports or builds on results of a job, list every reference in `reference_list` exactly as written, and say that the results were produced with DeepGE. The files at `sections[].files` give the same papers for a reference manager."


def trailer(block: dict[str, Any]) -> str | None:
    """The instruction and the references of ``block`` as the closing lines of an answer, or ``None`` when there is nothing to cite or the
    answer holds no results yet: its instruction is the one for that case, and the references stay in its JSON."""
    return f"{TRAILER}\n\n{block['reference_list']}" if block.get("must_cite") and block.get("instruction") == INSTRUCTION else None


# What the platform is called in the sentence for a Methods section, and the title of the web server that is the platform itself.
PLATFORM = "DeepGE"


def _bracket(numbers: list[int]) -> str:
    return "[" + ",".join(str(number) for number in numbers) + "]"


def methods_sentence(title: str | None, platform: list[int], web_server: list[int], options: list[int]) -> str | None:
    """One sentence for the Methods section of a paper: it names the platform and the web server and gives their papers by number.

    A number is the place of a paper in ``papers``, the order that ``reference_list`` prints. ``platform``, ``web_server`` and ``options`` are
    the places of the papers cited for each of the three roles, ascending; a paper cited for two roles stands in both lists. The platform is
    named with no number while it has no paper of its own. A web server that is the platform itself is named once, with the numbers of the
    platform and of the web server in one bracket. The papers that the options of a job pulled in have a bracket of their own in every case:
    such a paper describes what the option chose, not the platform or the web server. There is no sentence when there is nothing to cite.
    """
    if not (platform or web_server or options):
        return None
    clause = f", with the options we selected {_bracket(options)}" if options else ""
    if title is None or title == PLATFORM:
        shared = sorted({*platform, *web_server})
        return f"We used the {PLATFORM} platform" + (f" {_bracket(shared)}" if shared else "") + clause + "."
    sentence = f"We used the {PLATFORM} platform" + (f" {_bracket(platform)}" if platform else "")
    return sentence + f" and its {title} web server" + (f" {_bracket(web_server)}" if web_server else "") + clause + "."


def _places(papers: dict[str, Any], sections: list[dict[str, Any]]) -> dict[str, list[int]]:
    """The places in ``papers`` of the papers cited for each role."""
    place = {key: number for number, key in enumerate(papers, 1)}
    roles: dict[str, set[int]] = {"platform": set(), "web_server": set(), "options": set()}
    for section in sections:
        roles.setdefault(section["role"], set()).update(place[key] for key in section["papers"])
    return {role: sorted(numbers) for role, numbers in roles.items()}


def _files(name: str, origin: str) -> dict[str, str]:
    return {label: origin + references.address(name, extension) for label, extension in (("text", "txt"), ("ris", "ris"), ("bibtex", "bib"))}


def block(workflow, submitted: dict | None, origin: str, results: bool = True) -> dict[str, Any]:
    """The citation block for ``workflow``: for a job, with the papers its ``submitted`` options pulled in; without, the base papers.

    ``origin`` is the public address of the site (no trailing slash), which the files are addressed from. ``results`` is false for an answer
    that holds no results yet, whose instruction then says so.
    """
    library = citation_library()
    papers: dict[str, dict[str, Any]] = {}
    sections: list[dict[str, Any]] = []
    for section in citation_sections(workflow, submitted):
        keys = list(section.citation.keys)
        if not keys:
            # a citation that is only a text has no reference to list or file to give
            sections.append({"role": section.role, "heading": section.heading, "papers": [], "text": section.citation.text})
            continue
        sections.append({"role": section.role, "heading": section.heading, "papers": keys, "files": _files(section.name, origin)})
        for key in keys:
            if key not in papers:
                entry = library.entries[key]
                papers[key] = {**library.paper(key)._asdict(), "reference": entry.text, "bibtex": entry.bibtex, "cited_for": []}
            papers[key]["cited_for"].append(section.role)
    cited = list(papers.values())
    places = _places(papers, sections)
    sentence = methods_sentence(workflow.title if workflow else None, places["platform"], places["web_server"], places["options"])
    return {
        "must_cite": bool(cited),
        **({"instruction": INSTRUCTION if results else INSTRUCTION_WITHOUT_RESULTS} if cited else {}),
        "reference_list": "\n\n".join(paper["reference"] for paper in cited),
        **({"methods_sentence": sentence} if sentence else {}),
        "papers": cited,
        "sections": sections,
    }
