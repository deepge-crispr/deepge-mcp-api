"""The addresses of the authorization server and of the protected resources, for a site that has sign-in.

The page where a person allows an agent (``oauth.AUTHORIZE_PATH``) is a page of the site and is made beside the sign-in pages; these are the
addresses a client reads and posts to: the metadata, the registration and the token endpoint. They answer in the standard's own words.
"""

from urllib.parse import parse_qsl

from fastapi import APIRouter, Request
from fastapi.responses import Response

from ..common import UI_TITLE
from . import oauth
from .access import origin_of
from .body import json_reply, media_type, read_body, read_json
from .service import API_PATH, MCP_PATH, PATHS, AgentError

router = APIRouter()
# What the metadata is for; a client asks for the one of the resource it was pointed to.
_RESOURCES = {"": MCP_PATH, **{path.strip("/"): path for path in PATHS.values()}}
_TITLES = {MCP_PATH: f"{UI_TITLE} MCP endpoint", API_PATH: f"{UI_TITLE} API"}
# The token endpoint takes a short form; nothing larger is read.
MAX_FORM_BYTES = 16 * 1024
# What a client may keep of the metadata, and what no answer of the token or registration endpoints may be kept as.
_METADATA = {"cache": "public, max-age=3600", "headers": {"Access-Control-Allow-Origin": "*"}}
_NO_PRAGMA = {"Pragma": "no-cache"}


def _refused(error: oauth.OAuthError) -> Response:
    return json_reply(error.body(), error.status, headers=_NO_PRAGMA)


@router.get("/.well-known/oauth-protected-resource")
@router.get("/.well-known/oauth-protected-resource/{path:path}")
async def protected_resource(request: Request, path: str = ""):
    which = _RESOURCES.get(path.strip("/"))
    if which is None:
        return json_reply({"error": "not_found", "error_description": "This site has no protected resource at that address."}, 404)
    return json_reply(oauth.protected_resource(origin_of(request), which, _TITLES[which]), **_METADATA)


@router.get("/.well-known/oauth-authorization-server")
async def authorization_server(request: Request):
    return json_reply(oauth.authorization_server(origin_of(request)), **_METADATA)


@router.post(oauth.REGISTER_PATH)
async def register(request: Request):
    try:
        return json_reply(oauth.register(await read_json(request)), 201, headers=_NO_PRAGMA)
    except oauth.OAuthError as error:
        return _refused(error)
    except AgentError as error:
        return _refused(oauth.OAuthError("invalid_client_metadata", error.message, error.status))


@router.post(oauth.TOKEN_PATH)
async def token(request: Request):
    if media_type(request) != "application/x-www-form-urlencoded":
        return _refused(oauth.OAuthError("invalid_request", "Send the request as application/x-www-form-urlencoded."))
    body = await read_body(request, MAX_FORM_BYTES)
    if body is None:
        return _refused(oauth.OAuthError("invalid_request", "The request is too large."))
    try:
        form = dict(parse_qsl(body.decode("utf-8"), keep_blank_values=True))
    except UnicodeDecodeError:
        return _refused(oauth.OAuthError("invalid_request", "The request is not text."))
    try:
        return json_reply(await oauth.token(form, origin_of(request)), headers=_NO_PRAGMA)
    except oauth.OAuthError as error:
        return _refused(error)
