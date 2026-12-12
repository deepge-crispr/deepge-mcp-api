"""The JSON a program's request carries and the JSON its answer is.

A body is read only as far as a size limit allows; an answer carries the headers every answer of the interface has.
"""

import json
from collections.abc import AsyncIterator
from contextlib import AsyncExitStack, asynccontextmanager
from typing import Any

from fastapi.responses import JSONResponse, Response
from nicegui.elements.upload_files import create_file_upload
from starlette.datastructures import UploadFile
from starlette.exceptions import HTTPException
from starlette.requests import Request

from ..upload_guard import MAX_JSON_BYTES, MAX_UPLOAD_BYTES, Refused, in_megabytes, refusal_text
from .schema import Uploaded
from .service import AgentError

MAX_BODY_BYTES = MAX_JSON_BYTES


def upload_refusal(status: int, kind: str, headers: dict[str, str]) -> Response:
    """How the interface turns an upload away that the site's guard refuses, in the envelope of every error of the interface."""
    code = {"too_large": "request_too_large", "too_slow": "request_timeout"}.get(kind, "unavailable")
    wait = headers.get("Retry-After", "")
    return json_reply({"error": {"code": code, "message": refusal_text(kind), **({"retry_after_seconds": int(wait)} if wait.isdigit() else {})}}, status, headers=headers)


def _refused(refused: Refused) -> AgentError:
    """What the interface answers when the guard turned the body away while it was read."""
    return AgentError("request_too_large" if refused.status == 413 else "request_timeout", refusal_text(refused.kind), refused.status)


def media_type(request: Request) -> str:
    """The media type the request declares, in lower case and without its parameters."""
    return request.headers.get("content-type", "").split(";", 1)[0].strip().lower()


async def read_body(request: Request, limit: int) -> bytearray | None:
    """The body of ``request``, read only as far as ``limit`` bytes; ``None`` when it is larger."""
    declared = request.headers.get("content-length", "")
    if declared.isdigit() and int(declared) > limit:
        return None
    body = bytearray()
    try:
        async for chunk in request.stream():
            body += chunk
            if len(body) > limit:
                return None
    except Refused as refused:
        raise _refused(refused) from None
    return body


async def read_json(request: Request) -> Any:
    """The JSON the request carries; ``AgentError`` when it is not sent as JSON, is larger than ``MAX_BODY_BYTES`` or cannot be read."""
    if media_type(request) != "application/json":
        raise AgentError("unsupported_media_type", "Send the request as JSON, with the header 'Content-Type: application/json'.", 415)
    body = await read_body(request, MAX_BODY_BYTES)
    if body is None:
        raise AgentError("request_too_large", (f"The request is larger than the {in_megabytes(MAX_BODY_BYTES)} a JSON request may "
                                               "hold. Send fewer sequences in each request, or, through the API, send the file as a "
                                               f"part of a multipart/form-data request, which takes up to {in_megabytes(MAX_UPLOAD_BYTES)}."), 413)
    try:
        return json.loads(body)
    except ValueError:
        raise AgentError("invalid_request", "The body is not valid JSON.", 400) from None


# A request that carries files has the JSON of the request in one part and each file in a part of its own, named as the input.
MAX_FILE_PARTS = 8
MAX_TEXT_PARTS = 1
# How much of a file is looked at to tell that it holds nothing but blanks.
BLANK_CHECK_BYTES = 64 * 1024


async def _sent_as_blank(file: Any) -> bool:
    async for chunk in file.iterate(chunk_size=BLANK_CHECK_BYTES):
        return not chunk.strip()
    return True


def _release(file: Any) -> None:
    """Delete now the file that a large upload keeps its bytes in, so that it does not wait for the upload object to be collected."""
    kept = getattr(file, "_path", None)  # a small upload keeps its bytes in memory and has no file
    if kept is not None:
        kept.unlink(missing_ok=True)


@asynccontextmanager
async def multipart(request: Request) -> AsyncIterator[tuple[Any, dict[str, Uploaded]]]:
    """The JSON of a ``multipart/form-data`` request and its files, read as the page reads an upload.

    The part called ``request`` holds the JSON the request would otherwise be; every other part is a file and is named as the input that takes
    it. A file larger than what the form parser keeps in memory is written to disk, and what is held is freed when the block ends, however it
    ends. The size of the whole request is held to ``MAX_UPLOAD_BYTES`` before it gets here.
    """
    async with AsyncExitStack() as stack:
        try:
            form = await stack.enter_async_context(request.form(max_files=MAX_FILE_PARTS, max_fields=MAX_TEXT_PARTS, max_part_size=MAX_BODY_BYTES))
        except HTTPException as error:
            raise AgentError("invalid_request", f"The request cannot be read as multipart/form-data: {error.detail}", 400) from None
        except Refused as refused:
            raise _refused(refused) from None
        payload: Any = {}
        uploads: dict[str, Uploaded] = {}
        for name, value in form.multi_items():
            if isinstance(value, UploadFile):
                if name in uploads:
                    raise AgentError("invalid_request", f"The file '{name}' is sent twice: send one part for each input that takes a file.", 400)
                file = await create_file_upload(value)
                stack.callback(_release, file)
                uploads[name] = Uploaded(file, await _sent_as_blank(file))
            elif name == "request":
                try:
                    payload = json.loads(value)
                except ValueError:
                    raise AgentError("invalid_request", "The part called 'request' is not valid JSON.", 400) from None
            else:
                raise AgentError("invalid_request", f"The part '{name}' is text: give the inputs in the part called 'request', and send each file as a file.", 400)
        yield payload, uploads


def json_reply(payload: dict[str, Any] | None, status: int = 200, cache: str = "no-store", headers: dict[str, str] | None = None) -> Response:
    """The answer to a program: JSON that a client may keep for as long as ``cache`` says and a browser may not take for anything else.

    ``None`` is an answer without a body, such as the ``202`` that answers a notification.
    """
    shared = {"Cache-Control": cache, "X-Content-Type-Options": "nosniff", **(headers or {})}
    return Response(status_code=status, headers=shared) if payload is None else JSONResponse(payload, status_code=status, headers=shared)
