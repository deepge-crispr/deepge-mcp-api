"""Who is calling a program's way in, from where, and the address the site is published at."""

from starlette.requests import Request

from .. import seo
from ..common import AUTH_ENABLED, user_is_authorized
from ..rate_limiter import client_address
from ..usage_tracker import UsageTracker
from . import oauth
from .service import PATHS, Caller, Unauthorized


def origin_of(request: Request) -> str:
    """The address the site is published at: ``SITE_URL`` when the deployment names it, else the one this request arrived on."""
    return seo.SITE_URL or str(request.base_url).rstrip("/")


async def _counted(request: Request, via: str, user: dict | None = None) -> Caller:
    """The caller of ``request``, who is the person ``user`` where there is one; the request is counted as one to its way in."""
    who = Caller(ip=client_address(request), origin=origin_of(request), via=via, email=(user or {}).get("email"), name=(user or {}).get("name"))
    await UsageTracker.record_agent_request(via)
    return who


async def caller_of(request: Request, via: str) -> Caller:
    """The caller of ``request`` for the way in ``via`` (``api`` or ``mcp``), counted.

    A site without sign-in has no one behind a request. A site with it needs the access token of a person, made for this way in, and acts for them.
    """
    return await _counted(request, via, await oauth.authenticate(request, origin_of(request), PATHS[via]) if AUTH_ENABLED else None)


async def reader_of(request: Request) -> Caller:
    """``caller_of`` the REST interface for a request that only reads its schema: a token as above, or the person's own session on the site.

    A session counts only here: it is no credential for a request that acts, since a page of another site could make the browser send it.
    """
    if AUTH_ENABLED and not request.headers.get("authorization"):
        user = (request.scope.get("session") or {}).get("user")
        if user and await user_is_authorized(user):
            return await _counted(request, "api", user)
        raise Unauthorized(
            "Sign in is needed: this site gives access to programs through OAuth, and to its description to signed-in people.",
            oauth.challenge(origin_of(request), PATHS["api"]),
        )
    return await caller_of(request, "api")
