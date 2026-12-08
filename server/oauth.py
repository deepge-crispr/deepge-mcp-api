"""Sign-in for programs on a site that has sign-in: OAuth 2.1 with the person's own login, so that an agent acts for the person who allowed it.

The site is its own authorization server. A person signs in as for the pages (CILogon, then the whitelist) and allows the agent on a page of the
site; the agent gets a token that is the person's for the interface for programs and nothing else.

The server holds nothing between requests, so any replica serves any step:

* a client id is the signed record of what the client registered (its redirect addresses and its name), so a client registers once and no
  record of it is kept;
* a code (a minute), an access token (an hour) and a refresh token (thirty days) are signed records with an end time, made with a key derived
  from ``SESSION_SECRET_KEY``, which every replica has;
* the only thing remembered is that a code or a refresh token was used: a marker in the store under ``jobs/system/oauth/``, which lives as long
  as the ``jobs/`` retention (longer than a refresh token), makes each of them good once. A store that cannot say refuses.

Whether the person may still use the site is asked again at every request, so a person taken off the whitelist loses the agent's access within the minute that the list is kept for.
A token is for one resource (the MCP endpoint or the REST interface) and is refused at the other.
"""

import base64
import hashlib
import hmac
import json
import re
import secrets
import time
from collections.abc import Mapping
from dataclasses import dataclass
from functools import cache
from itertools import islice
from typing import Any
from urllib.parse import parse_qsl, quote, urlencode, urlsplit, urlunsplit

from starlette.requests import Request

from .. import seo
from ..common import SESSION_SECRET_KEY, _hkdf_sha256, user_is_authorized
from ..s3_manager import S3Manager
from .service import PATHS, Unauthorized

SCOPE = "deepge"
# The addresses of the authorization server; the page where a person allows an agent is a page of the site, made beside its sign-in pages.
AUTHORIZE_PATH = "/oauth/authorize"
TOKEN_PATH = "/oauth/token"
REGISTER_PATH = "/oauth/register"
CODE_SECONDS = 60
ACCESS_SECONDS = 3600
REFRESH_SECONDS = 30 * 24 * 3600
MAX_REDIRECTS = 5
MAX_URI = 300
MAX_NAME = 100
# The longest signed record that is read. A code and the tokens carry the client id, and the client id of the largest registration (five addresses of
# 300 characters and a name of 100) is 2.3 thousand characters, so the code made for it is 4.2 thousand before the person's own name and address; the
# limit only keeps an oversized thing from being parsed, and it must leave room for every record this site makes.
MAX_RECORD = 8192
_VERIFIER = re.compile(r"[A-Za-z0-9\-._~]{43,128}")
# The hosts of an application on the person's own computer.
LOOPBACK = ("localhost", "127.0.0.1", "::1")
# How long the page an application sent a person from is kept while they sign in. A sign-in takes minutes, so a page kept longer is one the person left,
# and it must not steer a sign-in made later. Its query is kept in the session cookie, which a browser drops beyond about 4 KB with the sign-in's own
# state in it, so a longer request is refused instead of lost.
RETURN_SECONDS = 15 * 60
MAX_RETURN_QUERY = 2000


class OAuthError(Exception):
    """An answer of the standard's own words (``error`` and ``error_description``) for a request that cannot be taken."""

    def __init__(self, error: str, description: str, status: int = 400):
        super().__init__(description)
        self.error, self.description, self.status = error, description, status

    def body(self) -> dict[str, str]:
        return {"error": self.error, "error_description": self.description}


class AuthorizationError(OAuthError):
    """An error in a request to allow an agent; ``redirect_uri`` is where it may be sent back to, once that address is known to be the client's."""

    def __init__(self, error: str, description: str, redirect_uri: str | None = None, state: str | None = None):
        super().__init__(error, description)
        self.redirect_uri, self.state = redirect_uri, state


def resources(origin: str) -> dict[str, str]:
    """The two resources a token can be for, by the way in: the REST interface and the MCP endpoint."""
    return {via: origin + path for via, path in PATHS.items()}


def _same_resource(wanted: str, origin: str) -> str | None:
    """The resource of ``origin`` that ``wanted`` names (a trailing slash and the case of the host do not matter), or ``None``."""
    parts = urlsplit(wanted.rstrip("/"))
    for resource in resources(origin).values():
        known = urlsplit(resource)
        if (parts.scheme.lower(), (parts.netloc or "").lower(), parts.path, parts.query, parts.fragment) == (known.scheme, known.netloc.lower(), known.path, "", ""):
            return resource
    return None


@cache
def _key() -> bytes:
    if not SESSION_SECRET_KEY:
        raise RuntimeError("sign-in for programs needs SESSION_SECRET_KEY")
    return _hkdf_sha256(SESSION_SECRET_KEY.encode("utf-8"), b"deepge-agent-oauth-v1", 32)


def _encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _decode(text: str) -> bytes:
    return base64.b64decode(text + "=" * (-len(text) % 4), altchars=b"-_", validate=True)


# The signed records are JSON Web Signatures with one algorithm, HMAC-SHA256, and one header, which is compared whole: a record names no algorithm
# for the reader to choose, and no other one is read.
_HEADER = _encode(b'{"alg":"HS256","typ":"JWT"}')


def _mac(signing_input: str) -> bytes:
    return hmac.new(_key(), signing_input.encode("ascii"), hashlib.sha256).digest()


def sign(use: str, claims: Mapping[str, Any]) -> str:
    """A signed record of the given use: the claims, and the signature that only this site's replicas can make."""
    payload = _encode(json.dumps({"use": use, **claims}, separators=(",", ":"), sort_keys=True).encode("utf-8"))
    return f"{_HEADER}.{payload}.{_encode(_mac(f'{_HEADER}.{payload}'))}"


def read(token: Any, use: str, now: float | None = None) -> dict[str, Any]:
    """The claims of a signed record of the given use, or ``ValueError`` when it is not one of ours, is of another use, or has ended.

    Every record but a client id has an end time (``exp``), and one without it is refused.
    """
    if not isinstance(token, str) or len(token) > MAX_RECORD:
        raise ValueError("not a record")
    header, _, rest = token.partition(".")
    payload, _, signature = rest.partition(".")
    if header != _HEADER or not payload or not signature or "." in signature:
        raise ValueError("not a record of ours")
    if not hmac.compare_digest(_mac(f"{header}.{payload}"), _decode(signature)):
        raise ValueError("not signed by this site")
    claims = json.loads(_decode(payload))
    if not isinstance(claims, dict) or claims.get("use") != use:
        raise ValueError("a record of another use")
    end = claims.get("exp")
    if use != "client" and (isinstance(end, bool) or not isinstance(end, int | float)):
        raise ValueError("a record without an end")
    if end is not None and end <= (now if now is not None else time.time()):
        raise ValueError("the record has ended")
    return claims


def valid_redirect(uri: Any) -> bool:
    """An address a client may be sent back to: a loopback address (an application on the person's own computer) or an ``https`` address."""
    if not isinstance(uri, str) or not 1 <= len(uri) <= MAX_URI or any(ord(char) <= 32 or ord(char) == 127 for char in uri):
        return False
    try:
        parts = urlsplit(uri)
        host = parts.hostname
    except ValueError:
        return False
    if parts.fragment or parts.username or parts.password or not host:
        return False
    return parts.scheme == "https" or (parts.scheme == "http" and host in LOOPBACK)


def redirect_registered(uri: Any, registered: list[str]) -> bool:
    """Whether ``uri`` is an address the client registered.

    A loopback address may differ from a registered one in its port alone (RFC 8252, section 7.3): an application on the person's computer
    takes whichever port is free when it starts, and a client may register its address without one.
    """
    if uri in registered:
        return True
    if not valid_redirect(uri):
        return False
    wanted = urlsplit(uri)
    if wanted.scheme != "http" or wanted.hostname not in LOOPBACK:
        return False
    try:
        wanted.port
    except ValueError:
        return False
    return any(
        (known := urlsplit(item)).scheme == "http" and known.hostname == wanted.hostname and known.path == wanted.path and known.query == wanted.query
        for item in registered
    )


def _clean_name(value: Any) -> str:
    text = " ".join(value.split()) if isinstance(value, str) else ""
    return "".join(islice((char for char in text if char.isprintable()), MAX_NAME)) or "An application"


def register(metadata: Any) -> dict[str, Any]:
    """Register a client (RFC 7591): its client id is the signed record of its redirect addresses and name. A public client only: no secret is given."""
    if not isinstance(metadata, dict):
        raise OAuthError("invalid_client_metadata", "The registration must be a JSON object.")
    uris = metadata.get("redirect_uris")
    if not isinstance(uris, list) or not 1 <= len(uris) <= MAX_REDIRECTS or not all(valid_redirect(uri) for uri in uris):
        raise OAuthError("invalid_redirect_uri", f"redirect_uris takes one to {MAX_REDIRECTS} addresses, each a loopback address (http://localhost, http://127.0.0.1) or an https address, without a fragment.")
    for field, needed in (("grant_types", "authorization_code"), ("response_types", "code")):
        given = metadata.get(field)
        if given is not None and (not isinstance(given, list) or needed not in given):
            raise OAuthError("invalid_client_metadata", f"{field} must include '{needed}'.")
    name, uris, issued = _clean_name(metadata.get("client_name")), list(dict.fromkeys(uris)), _issued(None)
    return {
        "client_id": sign("client", {"redirect_uris": uris, "client_name": name, "iat": issued}),
        "client_id_issued_at": issued,
        "client_name": name,
        "redirect_uris": uris,
        "grant_types": ["authorization_code", "refresh_token"],
        "response_types": ["code"],
        "token_endpoint_auth_method": "none",
        "scope": SCOPE,
    }


def client_of(client_id: Any) -> dict[str, Any]:
    try:
        return read(client_id, "client")
    except ValueError:
        raise OAuthError("invalid_client", "The client id is not one this site made.", 401) from None


def _pkce(verifier: str) -> str:
    return _encode(hashlib.sha256(verifier.encode("ascii")).digest())


def _issued(now: float | None) -> int:
    """The second a record is made at: ``now`` where a caller holds the clock, else the time."""
    return int(now if now is not None else time.time())


@dataclass(frozen=True)
class Pending:
    """A request to allow an agent, checked: who asks, where the answer goes, and what is asked for."""

    client_id: str
    client_name: str
    redirect_uri: str
    code_challenge: str
    state: str | None
    scope: str
    resource: str
    # Whether the request named its redirect address, which the exchange of the code must then name again (RFC 6749, section 4.1.3).
    redirect_given: bool = True


def check_authorization(params: Mapping[str, str], origin: str) -> Pending:
    """The request to allow an agent, held to the standard: a client of this site, one of its addresses, PKCE with S256 and a resource of this site.

    ``AuthorizationError`` says where the error may be sent back to once the address is the client's; an error before that is shown to the person.
    """
    try:
        client = client_of(params.get("client_id"))
    except OAuthError as error:
        raise AuthorizationError(error.error, error.description) from None
    uri = params.get("redirect_uri")
    given = uri is not None
    registered = client.get("redirect_uris", [])
    if uri is None and len(registered) == 1:
        uri = registered[0]
    if uri is None or not redirect_registered(uri, registered):
        raise AuthorizationError("invalid_request", "The redirect address is not one the client registered.")
    state = params.get("state")
    if state is not None and len(state) > 512:
        raise AuthorizationError("invalid_request", "The state is too long.", uri)

    def refuse(error: str, description: str) -> AuthorizationError:
        return AuthorizationError(error, description, uri, state)

    if params.get("response_type") != "code":
        raise refuse("unsupported_response_type", "Only response_type=code is taken.")
    challenge = params.get("code_challenge", "")
    if params.get("code_challenge_method") != "S256" or not _VERIFIER.fullmatch(challenge):
        raise refuse("invalid_request", "PKCE with code_challenge_method=S256 is required.")
    scope = params.get("scope") or SCOPE
    if set(scope.split()) - {SCOPE}:
        raise refuse("invalid_scope", f"The only scope is '{SCOPE}'.")
    asked = params.get("resource")
    resource = _same_resource(asked, origin) if asked else resources(origin)["mcp"]
    if resource is None:
        raise refuse("invalid_target", "The resource is not one of this site's: " + ", ".join(resources(origin).values()) + ".")
    return Pending(params["client_id"], client["client_name"], uri, challenge, state, SCOPE, resource, given)


def issue_code(pending: Pending, user: Mapping[str, Any], origin: str, now: float | None = None) -> str:
    """The code that goes back to the client once the person has allowed it: good for a minute, once."""
    issued = _issued(now)
    return sign("code", {
        "iss": origin, "jti": secrets.token_urlsafe(16), "client_id": pending.client_id, **({"redirect_uri": pending.redirect_uri} if pending.redirect_given else {}),
        "code_challenge": pending.code_challenge, "resource": pending.resource, "scope": pending.scope,
        "email": user.get("email"), "name": user.get("name"), "iat": issued, "exp": issued + CODE_SECONDS,
    })


def keep_return(query: str, now: float | None = None) -> dict[str, Any] | None:
    """What the session holds while a person who is not signed in signs in, so that the page where an application is allowed is brought back to
    with its request: the page and when it was kept, or ``None`` when the request is longer than the session can carry."""
    return {"path": f"{AUTHORIZE_PATH}?{query}", "at": _issued(now)} if len(query) <= MAX_RETURN_QUERY else None


def kept_return(kept: object, now: float | None = None) -> str | None:
    """The page ``keep_return`` kept, when it is still fresh and is the page where an application is allowed with its request; else ``None``."""
    if not isinstance(kept, dict):
        return None
    path, at = kept.get("path"), kept.get("at")
    fresh = isinstance(at, int) and -60 <= _issued(now) - at <= RETURN_SECONDS
    allowed = isinstance(path, str) and path.startswith(f"{AUTHORIZE_PATH}?") and not any(char in path for char in "\\\r\n")
    return path if fresh and allowed else None


def redirect_with(uri: str, origin: str, **params: str | None) -> str:
    """``uri`` with the answer in its query: the code or the error, the client's state, and the issuer (RFC 9207), whatever the query held."""
    parts = urlsplit(uri)
    query = [*parse_qsl(parts.query, keep_blank_values=True), *((key, value) for key, value in params.items() if value is not None), ("iss", origin)]
    return urlunsplit((parts.scheme, parts.netloc, parts.path, urlencode(query, quote_via=quote), ""))


async def _spend(kind: str, jti: str) -> bool:
    """Make a code or a refresh token good once: the first to write its marker wins, and a store that cannot say refuses."""
    async with S3Manager() as s3:
        return await s3.write_json_file(f"jobs/system/oauth/{kind}/{jti}", {"at": int(time.time())}, if_none_match=True, return_status=True) == "ok"


def _tokens(user: Mapping[str, Any], client_id: str, resource: str, scope: str, origin: str, now: float | None = None) -> dict[str, Any]:
    issued = _issued(now)
    identity = {"iss": origin, "aud": resource, "sub": user.get("email"), "email": user.get("email"), "name": user.get("name"),
                "client_id": client_id, "scope": scope, "iat": issued}
    return {
        "access_token": sign("access", {**identity, "jti": secrets.token_urlsafe(12), "exp": issued + ACCESS_SECONDS}),
        "token_type": "Bearer",
        "expires_in": ACCESS_SECONDS,
        "refresh_token": sign("refresh", {**identity, "jti": secrets.token_urlsafe(16), "exp": issued + REFRESH_SECONDS}),
        "scope": scope,
    }


async def _still_welcome(email: Any) -> bool:
    return await user_is_authorized({"email": email})


async def token(form: Mapping[str, str], origin: str, now: float | None = None) -> dict[str, Any]:
    """The token endpoint: a code for tokens (with the PKCE verifier), or a refresh token for new ones."""
    grant = form.get("grant_type")
    if grant == "authorization_code":
        return await _from_code(form, origin, now)
    if grant == "refresh_token":
        return await _from_refresh(form, origin, now)
    raise OAuthError("unsupported_grant_type", "The grants taken are authorization_code and refresh_token.")


async def _from_code(form: Mapping[str, str], origin: str, now: float | None) -> dict[str, Any]:
    try:
        code = read(form.get("code"), "code", now)
    except ValueError:
        raise OAuthError("invalid_grant", "The code is not valid or has ended. Start again from the application.") from None
    if code.get("iss") != origin or form.get("client_id") != code.get("client_id"):
        raise OAuthError("invalid_grant", "The code was not made for this client.")
    if "redirect_uri" in code and form.get("redirect_uri") != code["redirect_uri"]:
        raise OAuthError("invalid_grant", "The redirect address is not the one the code was made for.")
    verifier = form.get("code_verifier", "")
    if not _VERIFIER.fullmatch(verifier) or not hmac.compare_digest(_pkce(verifier), str(code.get("code_challenge"))):
        raise OAuthError("invalid_grant", "The PKCE verifier does not match.")
    resource = code["resource"]
    if form.get("resource") and _same_resource(form["resource"], origin) != resource:
        raise OAuthError("invalid_target", "The resource is not the one the code was made for.")
    if not await _spend("code", code["jti"]):
        raise OAuthError("invalid_grant", "The code was already used, or could not be checked. Start again from the application.")
    if not await _still_welcome(code.get("email")):
        raise OAuthError("invalid_grant", "This account is no longer admitted to the site.")
    return _tokens(code, code["client_id"], resource, code["scope"], origin, now)


async def _from_refresh(form: Mapping[str, str], origin: str, now: float | None) -> dict[str, Any]:
    try:
        refresh = read(form.get("refresh_token"), "refresh", now)
    except ValueError:
        raise OAuthError("invalid_grant", "The refresh token is not valid or has ended. Sign in again from the application.") from None
    if refresh.get("iss") != origin or (form.get("client_id") and form["client_id"] != refresh.get("client_id")):
        raise OAuthError("invalid_grant", "The refresh token was not made for this client.")
    if not await _spend("refresh", refresh["jti"]):
        raise OAuthError("invalid_grant", "The refresh token was already used, or could not be checked. Sign in again from the application.")
    if not await _still_welcome(refresh.get("email")):
        raise OAuthError("invalid_grant", "This account is no longer admitted to the site.")
    return _tokens(refresh, refresh["client_id"], refresh["aud"], refresh["scope"], origin, now)


def challenge(origin: str, path: str, error: str | None = None, description: str | None = None) -> str:
    """The ``WWW-Authenticate`` value that points a client to the metadata of the resource at ``path``, and says why it was refused."""
    parts = [f'resource_metadata="{origin}/.well-known/oauth-protected-resource{path}"', f'scope="{SCOPE}"']
    if error:
        parts = [f'error="{error}"', *([f'error_description="{description}"'] if description else []), *parts]
    return "Bearer " + ", ".join(parts)


async def authenticate(request: Request, origin: str, path: str) -> dict[str, Any]:
    """The person a request acts for: the holder of the access token it carries for the resource at ``path``.

    ``Unauthorized`` carries the challenge when there is no token, or it is not ours, is for another resource, has ended, or belongs to a
    person the site no longer admits. A token in the address is never read.
    """
    header = request.headers.get("authorization", "")
    scheme, _, value = header.partition(" ")
    if scheme.lower() != "bearer" or not value.strip():
        raise Unauthorized("Sign in is needed: this site gives access to programs through OAuth. Start from the address in the challenge.", challenge(origin, path))
    try:
        claims = read(value.strip(), "access")
    except ValueError:
        raise Unauthorized("The access token is not valid or has ended. Sign in again.", challenge(origin, path, "invalid_token", "The access token is not valid or has ended"), "invalid_token") from None
    if claims.get("iss") != origin or claims.get("aud") != origin + path:
        raise Unauthorized("The access token is for another resource.", challenge(origin, path, "invalid_token", "The access token is for another resource"), "invalid_token")
    if not await _still_welcome(claims.get("email")):
        raise Unauthorized("This account is no longer admitted to the site.", challenge(origin, path, "invalid_token", "This account is no longer admitted"), "invalid_token")
    return {"email": claims["email"], "name": claims.get("name")}


def protected_resource(origin: str, path: str, title: str) -> dict[str, Any]:
    """The metadata of a protected resource (RFC 9728): which authorization server to ask, and how a token is presented."""
    return {
        "resource": origin + path,
        "authorization_servers": [origin],
        "scopes_supported": [SCOPE],
        "bearer_methods_supported": ["header"],
        "resource_name": title,
        "resource_documentation": origin + seo.AGENT_PAGE,
    }


def authorization_server(origin: str) -> dict[str, Any]:
    """The metadata of the authorization server (RFC 8414): its endpoints, and what it takes."""
    return {
        "issuer": origin,
        "authorization_endpoint": origin + AUTHORIZE_PATH,
        "token_endpoint": origin + TOKEN_PATH,
        "registration_endpoint": origin + REGISTER_PATH,
        "scopes_supported": [SCOPE],
        "response_types_supported": ["code"],
        "response_modes_supported": ["query"],
        "grant_types_supported": ["authorization_code", "refresh_token"],
        "code_challenge_methods_supported": ["S256"],
        "token_endpoint_auth_methods_supported": ["none"],
        "authorization_response_iss_parameter_supported": True,
        "service_documentation": origin + seo.AGENT_PAGE,
    }
