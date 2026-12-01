#!/usr/bin/env python3
"""Edgegap for a game server: start a deployment, wait until it is ready, stop it; register an app
version; and the client side of a lobby. Python 3.8+, standard library only.

The Edgegap API token comes from EDGEGAP_API_TOKEN (or from the caller). It is sent only to the
Edgegap API, in the Authorization header, and never printed, logged or put in an error message.

From a terminal:
  edgegap.py deploy  [--config edgegap/app-version.json] [--app A] [--version V] [--ip A.B.C.D ...]
                     [--port-name gameport] [--tag T ...] [--timeout 600] [--json]
      Starts a deployment placed by the players' public IPs (yours, found online, when none are given),
      waits until it is ready, and prints its address (host:port) and its request id.
  edgegap.py stop    REQUEST_ID
  edgegap.py status  REQUEST_ID [--json]
  edgegap.py version --config edgegap/app-version.json --tag IMAGE_TAG
      Creates the app and the app version named in the config, or points the existing version at the
      new image tag (the free tier allows two versions: updating in place keeps within it).
      Needs EDGEGAP_REGISTRY_PROJECT, and EDGEGAP_REGISTRY_USERNAME / EDGEGAP_REGISTRY_TOKEN for
      Edgegap's private container registry.

Settings: EDGEGAP_API_TOKEN, EDGEGAP_APP and EDGEGAP_VERSION (instead of the config's), EDGEGAP_API_URL
(another API base, for tests), EDGEGAP_PUBLIC_IP (this machine's address without asking online, for tests).
"""
from __future__ import annotations

import argparse
import ipaddress
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.edgegap.com"
USER_AGENT = "edgegap-kit/1"
# Where a player's own public address is asked for (plain text answers), in order.
IP_SOURCES = ("https://checkip.amazonaws.com/", "https://api.ipify.org/")


class EdgegapError(Exception):
    """A sentence for a person; `status` is the HTTP status when there was one."""

    def __init__(self, text: str, status: int = 0):
        super().__init__(text)
        self.status = status


def api_base() -> str:
    return (os.environ.get("EDGEGAP_API_URL") or API).rstrip("/")


def auth_header(token: str) -> str:
    """Edgegap wants "token <the token>"; the dashboard's copy may or may not carry the word already."""
    t = (token or "").strip()
    if not t:
        raise EdgegapError("No Edgegap API token. Make one in Edgegap's dashboard: User Settings, Tokens.")
    return t if t.lower().startswith("token ") else "token " + t


def _http(method: str, url: str, body=None, headers=None, timeout: float = 20.0):
    """(status, parsed JSON or text). Network failures raise EdgegapError; HTTP errors are returned."""
    data = None if body is None else json.dumps(body).encode("utf-8")
    h = {"User-Agent": USER_AGENT, "Accept": "application/json"}
    if data is not None:
        h["Content-Type"] = "application/json"
    h.update(headers or {})
    req = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw, status = r.read(), r.status
    except urllib.error.HTTPError as e:
        raw, status = e.read(), e.code
    except (urllib.error.URLError, OSError, ValueError) as e:
        reason = getattr(e, "reason", e)
        host = urllib.parse.urlsplit(url).netloc or url
        raise EdgegapError(f"Couldn't reach {host}: {reason}") from None
    text = raw.decode("utf-8", "replace")
    try:
        return status, json.loads(text) if text.strip() else {}
    except ValueError:
        return status, text


def _message(got, fallback: str) -> str:
    if isinstance(got, dict):
        for k in ("message", "error", "detail", "error_detail"):
            v = got.get(k)
            if isinstance(v, str) and v.strip():
                return v.strip()
    if isinstance(got, str) and got.strip() and len(got) < 300 and "<" not in got:
        return got.strip()
    return fallback


def _api(method: str, path: str, token: str, body=None, timeout: float = 20.0):
    status, got = _http(method, api_base() + path, body, {"Authorization": auth_header(token)}, timeout)
    if status == 401:
        raise EdgegapError("Edgegap refused the API token (401). Check it in User Settings, Tokens.", status)
    if status == 403:
        raise EdgegapError("Edgegap says that token may not do this (403).", status)
    if status == 429:
        raise EdgegapError("Edgegap asks to slow down (429). Try again in a moment.", status)
    return status, got


# ----------------------------------------------------------------------------- addresses

def is_public_ip(text: str) -> bool:
    try:
        ip = ipaddress.ip_address(text.strip())
    except ValueError:
        return False
    return ip.is_global


def public_ip(timeout: float = 8.0) -> str:
    """This machine's public address, as the internet sees it (EDGEGAP_PUBLIC_IP instead, for tests)."""
    fixed = os.environ.get("EDGEGAP_PUBLIC_IP", "").strip()
    if fixed:
        return fixed
    last = ""
    for url in IP_SOURCES:
        try:
            status, got = _http("GET", url, timeout=timeout, headers={"Accept": "text/plain"})
        except EdgegapError as e:
            last = str(e)
            continue
        text = got.strip() if isinstance(got, str) else ""
        if status == 200 and is_public_ip(text):
            return text
        last = f"{urllib.parse.urlsplit(url).netloc} answered {status}"
    raise EdgegapError("Couldn't find this machine's public address" + (f" ({last})" if last else "") + ".")


def split_address(text: str, default_port: int | None = None) -> tuple[str, int | None]:
    """host, port from "host", "host:port", "[v6]:port" or a pasted URL ("https://host:port/path")."""
    s = (text or "").strip().strip("<>\"' ")
    if "://" in s:
        s = s.split("://", 1)[1]
    s = s.split("/", 1)[0].split("?", 1)[0].split("#", 1)[0]
    if "@" in s:
        s = s.rsplit("@", 1)[1]
    port = default_port
    if s.startswith("["):
        host, _, rest = s[1:].partition("]")
        if rest.startswith(":") and rest[1:].isdigit():
            port = int(rest[1:])
    elif s.count(":") == 1:
        host, _, p = s.partition(":")
        if p.isdigit():
            port = int(p)
        elif p:
            raise ValueError(f"“{p}” isn't a port number.")
    else:
        host = s
    host = host.strip().rstrip(".").lower()
    if not host:
        raise ValueError("That isn't an address.")
    if port is not None and not 1 <= port <= 65535:
        raise ValueError(f"{port} isn't a port number (1 to 65535).")
    return host, port


def join_address(host: str, port: int | None) -> str:
    h = f"[{host}]" if ":" in host else host
    return h if port is None else f"{h}:{port}"


# ----------------------------------------------------------------------------- deployments

def deploy(token: str, app: str, version: str, ips, tags=(), env=None) -> str:
    """Start a deployment of app/version placed by the players' public IPs. Returns its request id."""
    users = [{"user_type": "ip_address", "user_data": {"ip_address": ip}} for ip in ips if ip]
    if not users:
        raise EdgegapError("A deployment needs at least one player's public address.")
    body = {"application": app, "version": version, "users": users}
    if tags:
        body["tags"] = [str(t)[:40] for t in tags]
    if env:
        body["environment_variables"] = [{"key": k, "value": str(v), "is_hidden": False} for k, v in env.items()]
    status, got = _api("POST", "/v2/deployments", token, body)
    if status in (200, 201, 202) and isinstance(got, dict) and got.get("request_id"):
        return str(got["request_id"])
    if status == 422:
        raise EdgegapError("Edgegap had no server free near you right now (422). Try again in a minute.", status)
    if status == 404:
        raise EdgegapError(f"Edgegap has no app “{app}” with a version “{version}”.", status)
    raise EdgegapError("Edgegap didn't start the server: " + _message(got, f"HTTP {status}") + ".", status)


def status(token: str, request_id: str) -> dict:
    """The deployment as Edgegap describes it (fqdn, public_ip, ports, running, error, current_status...)."""
    rid = urllib.parse.quote(request_id.strip(), safe="")
    code, got = _api("GET", f"/v1/status/{rid}", token)
    if code == 200 and isinstance(got, dict):
        return got
    if code in (404, 410):
        return {"request_id": request_id, "gone": True, "running": False, "error": False, "current_status": "gone"}
    raise EdgegapError("Edgegap didn't say how the server is: " + _message(got, f"HTTP {code}") + ".", code)


def stop(token: str, request_id: str) -> str:
    """Stop a deployment (Edgegap sends the server SIGTERM). Returns Edgegap's message."""
    rid = urllib.parse.quote(request_id.strip(), safe="")
    code, got = _api("DELETE", f"/v1/stop/{rid}", token)
    if code in (200, 202):
        return _message(got, "Stopping.")
    if code in (404, 410):
        return "That server had already stopped."
    raise EdgegapError("Edgegap didn't stop the server: " + _message(got, f"HTTP {code}") + ".", code)


def state_of(st: dict) -> str:
    """ready | deploying | error | gone, from a status answer."""
    if st.get("gone"):
        return "gone"
    cur = str(st.get("current_status") or "").upper()
    if st.get("error") or "ERROR" in cur:
        return "error"
    if any(w in cur for w in ("TERMINAT", "STOPPED", "STOPPING", "DELETED")):
        return "gone"
    if st.get("running") or cur.endswith("READY"):
        return "ready"
    return "deploying"


def endpoint(st: dict, port_name: str | None = None) -> dict:
    """{"host", "port", "protocol", "tls", "address"} of a ready deployment: the named port, else the only one."""
    ports = st.get("ports") or {}
    if not isinstance(ports, dict) or not ports:
        raise EdgegapError("The server is ready but Edgegap lists no port for it.")
    p = None
    if port_name:
        want = port_name.lower()
        p = next((v for k, v in ports.items() if k.lower() == want or str(v.get("name", "")).lower() == want), None)
    if p is None:
        if len(ports) != 1 and port_name:
            raise EdgegapError(f"The server has no port named “{port_name}”.")
        p = next(iter(ports.values()))
    host = (st.get("fqdn") or st.get("public_ip") or "").strip()
    port = int(p.get("external") or 0)
    if not host or not port:
        raise EdgegapError("The server is ready but has no address yet.")
    return {"host": host, "port": port, "protocol": str(p.get("protocol", "")).upper(),
            "tls": bool(p.get("tls_upgrade")), "address": join_address(host, port),
            "ip": st.get("public_ip") or "", "location": location_text(st)}


def location_text(st: dict) -> str:
    loc = st.get("location") or {}
    if not isinstance(loc, dict):
        return ""
    return ", ".join(x for x in (loc.get("city"), loc.get("country")) if x)


def wait_ready(token: str, request_id: str, timeout: float = 600, every: float = 3.0, on_status=None,
               cancelled=None) -> dict:
    """Poll until the deployment is ready (returns its status) or fails (raises). `on_status(state, st)` is
    told each answer; `cancelled()` returning true stops the wait (raises EdgegapError)."""
    t_end = time.monotonic() + timeout
    while True:
        if cancelled and cancelled():
            raise EdgegapError("Cancelled.")
        st = status(token, request_id)
        s = state_of(st)
        if on_status:
            on_status(s, st)
        if s == "ready":
            return st
        if s == "error":
            raise EdgegapError("The server failed to start: " + (st.get("error_detail") or "no reason given") + ".")
        if s == "gone":
            raise EdgegapError("The server stopped before it was ready.")
        if time.monotonic() >= t_end:
            raise EdgegapError(f"The server wasn't ready after {int(timeout)} seconds (request {request_id}).")
        time.sleep(every)


# ----------------------------------------------------------------------------- app versions

def register_version(token: str, cfg: dict, image_tag: str, project: str, reg_user: str = "", reg_token: str = "") -> str:
    """Create the config's app (if missing) and version (if missing), or point the version at image_tag.
    Returns "created" or "updated"."""
    app, version = cfg["app"], cfg["version"]
    settings = dict(cfg.get("version_settings") or {})
    settings.update({"docker_repository": "registry.edgegap.com", "docker_image": f"{project}/{cfg['image']}",
                     "docker_tag": image_tag, "verify_image": True})
    if reg_user and reg_token:
        settings.update({"private_username": reg_user, "private_token": reg_token})
    q_app = urllib.parse.quote(app, safe="")
    code, got = _api("GET", f"/v1/app/{q_app}", token)
    if code == 404:
        code, got = _api("POST", "/v1/app", token, {"name": app, "is_active": True, "image": ""})
        if code not in (200, 201):
            raise EdgegapError(f"Couldn't create the app “{app}”: " + _message(got, f"HTTP {code}") + ".", code)
    elif code != 200:
        raise EdgegapError(f"Couldn't read the app “{app}”: " + _message(got, f"HTTP {code}") + ".", code)
    q_ver = urllib.parse.quote(version, safe="")
    code, got = _api("GET", f"/v1/app/{q_app}/version/{q_ver}", token)
    if code == 200:
        code, got = _api("PATCH", f"/v1/app/{q_app}/version/{q_ver}", token, settings)
        if code not in (200, 201):
            raise EdgegapError(f"Couldn't update version “{version}”: " + _message(got, f"HTTP {code}") + ".", code)
        return "updated"
    if code != 404:
        raise EdgegapError(f"Couldn't read version “{version}”: " + _message(got, f"HTTP {code}") + ".", code)
    body = {"name": version, "is_active": True, **settings}
    code, got = _api("POST", f"/v1/app/{q_app}/version", token, body)
    if code not in (200, 201):
        raise EdgegapError(f"Couldn't create version “{version}”: " + _message(got, f"HTTP {code}") + ".", code)
    return "created"


# ----------------------------------------------------------------------------- the lobby's client

class Lobby:
    """A lobby (lobby/lobby.py in edgegap-kit, or anything speaking its API): the passphrase stands in for
    an Edgegap account. Every method raises EdgegapError with a sentence for the player."""

    def __init__(self, url: str, passphrase: str, timeout: float = 20.0):
        u = (url or "").strip()
        if not u:
            raise EdgegapError("Type the lobby's address.")
        if "://" not in u:
            u = "https://" + u
        parts = urllib.parse.urlsplit(u)
        if parts.scheme not in ("http", "https") or not parts.netloc:
            raise EdgegapError(f"“{url.strip()}” isn't a lobby address.")
        self.base = f"{parts.scheme}://{parts.netloc}{parts.path.rstrip('/')}"
        self.passphrase = (passphrase or "").strip()
        if not self.passphrase:
            raise EdgegapError("Type the lobby's passphrase.")
        self.timeout = timeout

    def _call(self, method: str, path: str, body=None):
        status, got = _http(method, self.base + path, body, {"Authorization": "Bearer " + self.passphrase}, self.timeout)
        if status == 401:
            raise EdgegapError("The lobby didn't accept that passphrase.", status)
        if status == 429:
            raise EdgegapError("The lobby says wait a minute: too many wrong passphrases from here.", status)
        if status >= 500 and not isinstance(got, dict):
            raise EdgegapError(f"The lobby had a problem (HTTP {status}).", status)
        return status, got

    def start(self, game: str, ip: str = "", code: str = "", fresh: bool = False) -> dict:
        body = {k: v for k, v in (("ip", ip), ("code", code), ("fresh", fresh)) if v}
        status, got = self._call("POST", f"/v1/sessions/{urllib.parse.quote(game, safe='')}", body)
        if status in (200, 201, 202) and isinstance(got, dict):
            return got
        raise EdgegapError(_message(got, f"The lobby couldn't start a server (HTTP {status})."), status)

    def session(self, game: str):
        """The running session, or None."""
        status, got = self._call("GET", f"/v1/sessions/{urllib.parse.quote(game, safe='')}")
        if status == 200 and isinstance(got, dict):
            return got
        if status == 404 and isinstance(got, dict) and got.get("error") == "no session":
            return None
        raise EdgegapError(_message(got, f"The lobby didn't answer (HTTP {status})."), status)

    def set_code(self, game: str, code: str) -> None:
        status, got = self._call("PUT", f"/v1/sessions/{urllib.parse.quote(game, safe='')}/code", {"code": code})
        if status not in (200, 204):
            raise EdgegapError(_message(got, f"The lobby didn't take the code (HTTP {status})."), status)

    def stop(self, game: str) -> None:
        status, got = self._call("DELETE", f"/v1/sessions/{urllib.parse.quote(game, safe='')}")
        if status not in (200, 202, 204, 404):
            raise EdgegapError(_message(got, f"The lobby didn't stop the server (HTTP {status})."), status)

    def wait(self, game: str, timeout: float = 600, every: float = 2.0, on_status=None, cancelled=None) -> dict:
        """Poll the session until it is ready (returns it) or fails (raises)."""
        t_end = time.monotonic() + timeout
        while True:
            if cancelled and cancelled():
                raise EdgegapError("Cancelled.")
            s = self.session(game)
            if s is None:
                raise EdgegapError("The lobby's server for this game stopped.")
            if on_status:
                on_status(s.get("status", ""), s)
            if s.get("status") == "ready" and s.get("address"):
                return s
            if s.get("status") == "error":
                raise EdgegapError(s.get("message") or "The server failed to start.")
            if time.monotonic() >= t_end:
                raise EdgegapError(f"The lobby's server wasn't ready after {int(timeout)} seconds.")
            time.sleep(every)


# ----------------------------------------------------------------------------- the command line

def _load_config(path: str | None) -> dict:
    if not path:
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        raise EdgegapError(f"Couldn't read {path}: {e}") from None


def _token() -> str:
    t = os.environ.get("EDGEGAP_API_TOKEN", "").strip()
    if not t:
        raise EdgegapError("Set EDGEGAP_API_TOKEN to your Edgegap API token (User Settings, Tokens).")
    return t


def _cmd_deploy(a) -> int:
    cfg = _load_config(a.config)
    app = a.app or os.environ.get("EDGEGAP_APP") or cfg.get("app")
    version = a.version or os.environ.get("EDGEGAP_VERSION") or cfg.get("version")
    if not app or not version:
        raise EdgegapError("Name the app and version: --app and --version, or --config.")
    port_name = a.port_name or cfg.get("port_name")
    token = _token()
    ips = []
    for ip in a.ip or []:
        if not is_public_ip(ip):
            raise EdgegapError(f"{ip} isn't a public IP address.")
        ips.append(ip)
    if not ips:
        ips = [public_ip()]
        print(f"Your public address: {ips[0]}", file=sys.stderr)
    rid = deploy(token, app, version, ips, tags=a.tag or ())
    print(f"Request id: {rid}", file=sys.stderr)
    seen = [""]

    def told(state, st):
        cur = st.get("current_status") or state
        if cur != seen[0]:
            seen[0] = cur
            print(f"  {cur}", file=sys.stderr)

    try:
        st = wait_ready(token, rid, timeout=a.timeout, on_status=told)
        ep = endpoint(st, port_name)
    except (EdgegapError, KeyboardInterrupt) as e:
        # the deployment may still be starting: say how to stop it, so it isn't left running (and billed)
        print(f"edgegap: {e or 'interrupted'}\nIt may still be running: stop it with  edgegap-stop {rid}",
              file=sys.stderr)
        return 1
    if a.json:
        print(json.dumps({"request_id": rid, **ep}))
    else:
        where = f" in {ep['location']}" if ep["location"] else ""
        print(f"Ready{where}.", file=sys.stderr)
        print(f"{ep['address']}")
        print(f"request id: {rid}")
    return 0


def _cmd_stop(a) -> int:
    print(stop(_token(), a.request_id))
    return 0


def _cmd_status(a) -> int:
    st = status(_token(), a.request_id)
    if a.json:
        print(json.dumps(st, indent=2))
        return 0
    s = state_of(st)
    print(f"{s} ({st.get('current_status', '')})")
    if s == "ready":
        try:
            print(endpoint(st)["address"])
        except EdgegapError:
            pass
    return 0


def _cmd_version(a) -> int:
    cfg = _load_config(a.config)
    for k in ("app", "version", "image"):
        if not cfg.get(k):
            raise EdgegapError(f"{a.config} has no “{k}”.")
    if os.environ.get("EDGEGAP_APP"):
        cfg["app"] = os.environ["EDGEGAP_APP"]
    if os.environ.get("EDGEGAP_VERSION"):
        cfg["version"] = os.environ["EDGEGAP_VERSION"]
    project = os.environ.get("EDGEGAP_REGISTRY_PROJECT", "").strip()
    if not project:
        raise EdgegapError("Set EDGEGAP_REGISTRY_PROJECT to your Edgegap container registry project.")
    what = register_version(_token(), cfg, a.tag, project, os.environ.get("EDGEGAP_REGISTRY_USERNAME", ""),
                            os.environ.get("EDGEGAP_REGISTRY_TOKEN", ""))
    print(f"{what}: {cfg['app']} version {cfg['version']} -> registry.edgegap.com/{project}/{cfg['image']}:{a.tag}")
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Start, watch and stop Edgegap deployments of a game server.")
    sub = ap.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("deploy", help="start a deployment and wait until it is ready")
    d.add_argument("--config", help="the game's edgegap/app-version.json (app, version, port name)")
    d.add_argument("--app")
    d.add_argument("--version")
    d.add_argument("--ip", action="append", help="a player's public IP (repeat for each); yours when none")
    d.add_argument("--port-name", help="which port's address to print (default: the config's, or the only one)")
    d.add_argument("--tag", action="append", help="a deployment tag (repeatable)")
    d.add_argument("--timeout", type=float, default=600)
    d.add_argument("--json", action="store_true")
    d.set_defaults(fn=_cmd_deploy)
    s = sub.add_parser("stop", help="stop a deployment")
    s.add_argument("request_id")
    s.set_defaults(fn=_cmd_stop)
    t = sub.add_parser("status", help="how a deployment is")
    t.add_argument("request_id")
    t.add_argument("--json", action="store_true")
    t.set_defaults(fn=_cmd_status)
    v = sub.add_parser("version", help="create or update the app version for a new image tag")
    v.add_argument("--config", required=True)
    v.add_argument("--tag", required=True)
    v.set_defaults(fn=_cmd_version)
    a = ap.parse_args(argv)
    try:
        return a.fn(a)
    except EdgegapError as e:
        print(f"edgegap: {e}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
