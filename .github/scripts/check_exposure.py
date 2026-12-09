#!/usr/bin/env python3
"""Fails if the default configuration exposes more than the P2P ports to the internet.

- Every port published by a top-level compose file must, with its default values, either bind to
  a loopback address or be a P2P port. Example ports in *.sample files must bind to 127.0.0.1 too.
- Anonymous Grafana users must not get more than the Viewer role.
- Grafana must not accept passwords, neither through the login form and POST /login nor through
  HTTP basic auth on its API. Compose files must not configure Grafana with GF_* variables or an
  env_file, since those override grafana.ini.
- Grafana must only join the monitoring network, so it cannot reach charon, the clients or the ejector.
- Grafana must mount files from this repository read-only, so it cannot change its own provisioning.
- Only the Docker socket proxy may mount the Docker socket. Only Alloy may share its network, and it must
  allow nothing but GET and HEAD, refuse the endpoints that read files out of containers, and still allow
  the calls Alloy makes. Inspect and logs stay allowed for every container, so container env is readable.
- Every execution client must list its JSON-RPC modules explicitly, without admin, debug, personal,
  trace, parity or miner, instead of inheriting the client's defaults.
- Outside compose-debug.yml, no service may run privileged or share the host's network or PID namespace.
"""

import configparser
import glob
import os
import re
import sys

import yaml

# Container ports that must be reachable by peers: EL, CL (incl. Prysm's 13000/12000) and charon.
P2P_PORTS = {"30303", "9000", "12000", "13000", "3610"}
LOOPBACK = {"127.0.0.1", "::1", "[::1]"}
SOCKET_PROXY = "docker-socket-proxy"
DEBUG_FILES = {"compose-debug.yml"}


def compose_files():
    """Yields (path, services) for every top-level compose file."""
    for path in sorted(glob.glob("*.yml") + glob.glob("*.yaml")):
        with open(path) as f:
            compose = yaml.safe_load(f) or {}
        yield path, {name: service or {} for name, service in (compose.get("services") or {}).items()}


def expand_defaults(value):
    """Replaces ${VAR:-default} with the default, and ${VAR} with an empty string."""
    return re.sub(r"\$\{\w+(?::-([^}]*))?\}", lambda m: m.group(1) or "", value)


def check_port(where, port):
    """Returns an error if the port is published on all interfaces by default and is not a P2P port."""
    if not isinstance(port, str):
        return f"{where}: use the short port syntax so this check can read it: {port}"
    if re.search(r"\$\{\w+-", port):
        # ${VAR-default} keeps an empty VAR= from .env, which publishes on all interfaces.
        return f"{where}: '{port}' uses ${{VAR-default}}; use ${{VAR:-default}} so an empty value keeps the default"
    parts = expand_defaults(port).split("/")[0].rsplit(":", 2)
    host_ip = parts[0] if len(parts) == 3 else ""
    if host_ip in LOOPBACK or parts[-1] in P2P_PORTS:
        return None
    return f"{where}: '{port}' is published on all interfaces by default; bind it to 127.0.0.1"


def check_ports():
    errors = []
    for path, services in compose_files():
        for name, service in services.items():
            for port in service.get("ports") or []:
                errors.append(check_port(f"{path}: {name}", port))
    return [error for error in errors if error]


def check_sample_ports():
    """Returns errors for commented-out example ports in *.sample files that would publish on all interfaces."""
    errors = []
    for path in sorted(glob.glob("*.sample")):
        with open(path) as f:
            for number, line in enumerate(f, 1):
                match = re.match(r"\s*#?\s*-\s*['\"]?([^\s'\"#]+:\d+(?:/\w+)?)", line)
                if match:
                    errors.append(check_port(f"{path}:{number}", match.group(1)))
    return [error for error in errors if error]


# Grafana settings that, with their GF_* environment variable, must keep password logins off.
GRAFANA_REQUIRED = {
    ("auth", "disable_login_form"): "true",
    ("auth.basic", "enabled"): "false",
}


def check_grafana():
    ini = configparser.ConfigParser(interpolation=None)
    ini.read("grafana/grafana.ini")
    errors = []
    anonymous = ini["auth.anonymous"] if ini.has_section("auth.anonymous") else {}
    if anonymous.get("enabled", "false").lower() == "true" and anonymous.get("org_role", "Viewer") != "Viewer":
        errors.append(f"grafana/grafana.ini: anonymous users get the {anonymous['org_role']} role; use Viewer")
    for (section, key), want in GRAFANA_REQUIRED.items():
        if ini.get(section, key, fallback="").lower() != want:
            errors.append(f"grafana/grafana.ini: set [{section}] {key} = {want} so Grafana does not accept passwords")
    return errors


def check_grafana_service():
    """Returns errors for compose files that configure Grafana around grafana.ini, join it to other networks or mount it writable."""
    errors = []
    for path, services in compose_files():
        grafana = services.get("grafana")
        if grafana is None:
            continue
        env = grafana.get("environment") or {}
        keys = env.keys() if isinstance(env, dict) else [item.split("=")[0] for item in env]
        errors += [f"{path}: grafana sets {key}; configure Grafana in grafana/grafana.ini" for key in keys if key.startswith("GF_")]
        if grafana.get("env_file"):
            errors.append(f"{path}: grafana has an env_file, which can override grafana.ini; remove it")
        networks = grafana.get("networks")
        if networks is not None and list(networks) != ["monitoring"]:
            errors.append(f"{path}: grafana joins {list(networks)}; it must only join the monitoring network")
        for volume in grafana.get("volumes") or []:
            if isinstance(volume, dict):
                source, read_only = str(volume.get("source", "")), volume.get("read_only", False)
            else:
                source, read_only = volume, volume.endswith(":ro")
            if source.startswith(".") and not read_only:
                errors.append(f"{path}: grafana mounts '{source}' writable; make it read-only")
    return errors


def check_privileges():
    """Returns errors for Docker socket mounts outside the socket proxy, and for privileged or host-namespace services."""
    errors = []
    for path, services in compose_files():
        for name, service in services.items():
            for volume in service.get("volumes") or []:
                source = str(volume.get("source", "")) if isinstance(volume, dict) else volume.split(":")[0]
                if source.endswith("docker.sock") and name != SOCKET_PROXY:
                    errors.append(f"{path}: {name} mounts the Docker socket; go through {SOCKET_PROXY}")
            if path in DEBUG_FILES:
                continue
            if service.get("privileged"):
                errors.append(f"{path}: {name} runs privileged")
            for key in ("network_mode", "pid", "ipc"):
                if service.get(key) == "host":
                    errors.append(f"{path}: {name} sets {key}: host")
    return errors


# Requests a compromised Alloy must not be able to make through the socket proxy.
FORBIDDEN_PROXY_REQUESTS = [
    ("GET", "/v1.47/containers/abc/archive"),
    ("GET", "/v1.47/containers/abc/export"),
    ("GET", "/v1.47/containers/abc/attach/ws"),
    ("GET", "/v1.47/containers/abc/changes"),
    ("GET", "/v1.47/images/json"),
    ("GET", "/v1.47/info"),
    ("GET", "/v1.47/secrets"),
    ("GET", "/v1.47/containers/abc/../../info"),
    ("GET", "/v1.47/events"),
    ("POST", "/v1.47/containers/create"),
    ("POST", "/v1.47/containers/abc/exec"),
    ("POST", "/v1.47/exec/abc/start"),
    ("POST", "/v1.47/containers/abc/kill"),
    ("DELETE", "/v1.47/containers/abc"),
]

# Requests Alloy makes, which the socket proxy must keep allowing.
REQUIRED_PROXY_REQUESTS = [
    "/_ping",
    "/v1.47/version",
    "/v1.47/containers/json",
    "/v1.47/containers/abc/json",
    "/v1.47/containers/abc/logs",
    "/v1.47/networks",
]


# How each execution client image takes its JSON-RPC module list.
EL_MODULE_FLAGS = {
    "nethermind/nethermind": r"--JsonRpc\.EnabledModules=\[?([\w,]+)\]?",
    "paradigmxyz/reth": r"--http\.api=([\w,]+)",
}
FORBIDDEN_EL_MODULES = {"admin", "debug", "personal", "trace", "parity", "miner"}


def check_el_modules():
    """Returns errors for execution clients that inherit default JSON-RPC modules or enable dangerous ones."""
    errors = []
    for path, services in compose_files():
        for name, service in services.items():
            image = str(service.get("image", ""))
            for image_name, pattern in EL_MODULE_FLAGS.items():
                if image_name not in image:
                    continue
                command = service.get("command") or ""
                command = " ".join(command) if isinstance(command, list) else str(command)
                m = re.search(pattern, command)
                if not m:
                    errors.append(f"{path}: {name} does not list its JSON-RPC modules; set them explicitly")
                    continue
                enabled = {module.lower() for module in m.group(1).split(",")}
                for module in sorted(enabled & FORBIDDEN_EL_MODULES):
                    errors.append(f"{path}: {name} enables the {module} JSON-RPC module")
    return errors


def check_socket_proxy():
    """Returns errors if anything besides Alloy can reach the socket proxy, or its haproxy allowlist admits other methods or a forbidden request, or refuses a call Alloy needs."""
    errors = []
    for path, services in compose_files():
        # Checked in every file: a service can join the network from a file that does not define the proxy.
        for name, other in services.items():
            if name not in (SOCKET_PROXY, "alloy") and "docker-api" in (other.get("networks") or []):
                errors.append(f"{path}: only alloy and {SOCKET_PROXY} may join the docker-api network, not {name}")
        service = services.get(SOCKET_PROXY)
        if service is None:
            continue
        mounts = [str(v) for v in service.get("volumes") or []]
        cfg = next((m.split(":")[0] for m in mounts if m.endswith(":/usr/local/etc/haproxy/haproxy.cfg:ro")), None)
        if service.get("command") or cfg is None:
            errors.append(f"{path}: {SOCKET_PROXY} must run haproxy with a read-only haproxy.cfg from this repo")
            continue
        text = open(os.path.join(os.path.dirname(path), cfg)).read()
        rules = [line.strip() for line in text.splitlines() if line.strip().startswith("http-request")]
        if rules[:1] != ["http-request deny unless { method GET HEAD }"]:
            errors.append(f"{path}: {cfg} must first deny every method except GET and HEAD")
        paths = [re.fullmatch(r"http-request deny unless \{ path,url_dec -m reg (\S+) \}", rule) for rule in rules[1:]]
        if len(paths) != 1 or not paths[0]:
            errors.append(f"{path}: {cfg} must only add one rule that denies paths outside an allowlist")
            continue
        allowed = re.compile(paths[0].group(1))
        for method, url in FORBIDDEN_PROXY_REQUESTS:
            if method in ("GET", "HEAD") and allowed.search(url):
                errors.append(f"{path}: {cfg} allows {method} {url}")
        for url in REQUIRED_PROXY_REQUESTS:
            if not allowed.search(url):
                errors.append(f"{path}: {cfg} refuses GET {url}, which Alloy needs")
    return errors


def main():
    errors = (
        check_ports()
        + check_sample_ports()
        + check_grafana()
        + check_grafana_service()
        + check_privileges()
        + check_socket_proxy()
        + check_el_modules()
    )
    for error in errors:
        print(f"::error::{error}")
    if not errors:
        print("Only P2P ports are exposed by default and anonymous Grafana access is read-only without password logins.")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
