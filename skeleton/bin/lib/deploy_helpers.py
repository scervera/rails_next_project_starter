#!/usr/bin/env python3
"""Helpers for bin/kamal_deploy, bin/ops and bin/env-check.

Project-agnostic. Kept in Python (stdlib only) for the parts bash does badly:
parsing .env files (including 1Password FIFO mounts and unquoted PEM blocks),
quoting values for YAML / dotenv, and checking generated YAML for leaked secrets.

Subcommands:
  parse-env SRC DST            Render KEY=VALUE file to a bash-safe `export` file. Prints key count.
  manifest FILE                Print the manifest as TSV: name<TAB>targets<TAB>required<TAB>default
  manifest-defaults FILE       Print `export NAME=...` for manifest vars that are empty and have a default.
  yaml-env-map INDENT VAR...   Print `NAME: "value"` lines (values from the environment).
  yaml-list INDENT ITEM...     Print `- "item"` lines.
  yaml-scalar VALUE            Print VALUE as a double-quoted YAML scalar.
  dotenv VAR...                Print dotenv lines for Kamal secrets files (values from the environment).
  leak-check FILE VAR...       Exit 1 if any listed variable's value appears in FILE.
  uri-encode VALUE             Percent-encode VALUE for use inside a URI.
  pem-normalize                Print the PEM on stdin with its line breaks restored.
"""

import json
import os
import re
import shlex
import sys
import urllib.parse
from string import Template

KEY_RE = re.compile(r"^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
VALID_TARGETS = {"api:secret", "api:clear", "web:public", "web:clear", "web:secret"}


def _unquote(value: str) -> str:
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        return value[1:-1]
    return value


def parse_env_text(text: str, src: str = "<env>"):
    """Parse KEY=VALUE lines. Handles quoted multi-line values and bare PEM blocks.

    1Password Environments mount .env files as FIFOs; callers must read the whole
    stream (open().read()) rather than `source` it, which is why this exists.
    """
    if text.startswith("﻿"):
        text = text[1:]
    entries = []
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i].rstrip("\r")
        i += 1
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        match = KEY_RE.match(line)
        if not match:
            print(f"ignoring non-assignment line while parsing {src}", file=sys.stderr)
            continue
        key, value = match.group(1), match.group(2)

        # Quoted value that continues on following lines: KEY="-----BEGIN...\n...\n-----END...-----"
        if value[:1] in ("'", '"') and not (len(value) >= 2 and value.endswith(value[0])):
            quote = value[0]
            parts = [value[1:]]
            while i < len(lines):
                nxt = lines[i].rstrip("\r")
                i += 1
                if nxt.endswith(quote):
                    parts.append(nxt[:-1])
                    break
                parts.append(nxt)
            entries.append((key, "\n".join(parts)))
            continue

        # Bare PEM block: KEY=-----BEGIN ... (no quotes) until the -----END line.
        if value.startswith("-----BEGIN") and "-----END" not in value:
            parts = [value]
            while i < len(lines):
                nxt = lines[i].rstrip("\r")
                i += 1
                parts.append(nxt)
                if nxt.strip().startswith("-----END"):
                    break
            entries.append((key, "\n".join(parts)))
            continue

        # Strip trailing inline comments only for unquoted values (" # comment").
        if value[:1] not in ("'", '"'):
            value = re.sub(r"\s+#.*$", "", value).strip()
        entries.append((key, _unquote(value)))
    return entries


def cmd_parse_env(src: str, dst: str) -> int:
    try:
        with open(src, "r", encoding="utf-8") as handle:
            text = handle.read()
    except OSError as exc:
        print(f"failed to read {src}: {exc}", file=sys.stderr)
        return 1
    entries = parse_env_text(text, src)
    if not entries:
        print(
            f"no KEY=VALUE assignments read from {src} "
            "(empty 1Password FIFO? keep 1Password running and close editor tabs on the file)",
            file=sys.stderr,
        )
        return 1
    with open(dst, "w", encoding="utf-8") as handle:
        for key, value in entries:
            handle.write(f"export {key}={shlex.quote(value)}\n")
    print(len(entries))
    return 0


def read_manifest(path: str):
    """Manifest line format (whitespace separated):

        NAME   TARGET[,TARGET...]   [required]   [= default value with ${VARS}]

    Lines starting with '#' are comments. `# env-check: ignore NAME...` lines
    are read by bin/env-check only.
    """
    rows = []
    seen = set()
    with open(path, "r", encoding="utf-8") as handle:
        for lineno, raw in enumerate(handle, start=1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split(None, 2)
            if len(parts) < 2:
                raise SystemExit(f"{path}:{lineno}: expected 'NAME TARGET [required] [= default]'")
            name, targets = parts[0], parts[1]
            rest = parts[2].strip() if len(parts) > 2 else ""
            if not re.match(r"^[A-Z_][A-Z0-9_]*$", name):
                raise SystemExit(f"{path}:{lineno}: invalid variable name {name!r}")
            if name in seen:
                raise SystemExit(f"{path}:{lineno}: {name} is declared twice")
            seen.add(name)
            target_list = targets.split(",")
            for target in target_list:
                if target not in VALID_TARGETS:
                    raise SystemExit(
                        f"{path}:{lineno}: unknown target {target!r} (valid: {', '.join(sorted(VALID_TARGETS))})"
                    )
            required = False
            if rest.startswith("required"):
                required = True
                rest = rest[len("required"):].strip()
            default = None
            if rest.startswith("="):
                default = rest[1:].strip()
            elif rest:
                raise SystemExit(f"{path}:{lineno}: unexpected text {rest!r} (defaults start with '= ')")
            if name == "DATABASE_URL" and any(t != "api:secret" for t in target_list):
                raise SystemExit(
                    f"{path}:{lineno}: DATABASE_URL embeds POSTGRES_PASSWORD and must only be api:secret"
                )
            rows.append({"name": name, "targets": target_list, "required": required, "default": default})
    return rows


def cmd_manifest(path: str) -> int:
    for row in read_manifest(path):
        default = "" if row["default"] is None else row["default"]
        print("\t".join([row["name"], ",".join(row["targets"]), "1" if row["required"] else "0", default]))
    return 0


def cmd_manifest_defaults(path: str) -> int:
    env = dict(os.environ)
    for row in read_manifest(path):
        name = row["name"]
        if env.get(name, "") != "" or row["default"] is None:
            continue
        value = Template(row["default"]).safe_substitute(env)
        env[name] = value
        print(f"export {name}={shlex.quote(value)}")
    return 0


def yaml_scalar(value: str) -> str:
    # JSON strings are valid YAML double-quoted scalars. Kamal renders deploy YAML
    # through ERB, so neutralise ERB tags that might appear inside a value.
    return json.dumps(value).replace("<%", "<%%")


def cmd_yaml_env_map(indent: str, names) -> int:
    pad = " " * int(indent)
    for name in names:
        print(f"{pad}{name}: {yaml_scalar(os.environ.get(name, ''))}")
    return 0


def cmd_yaml_list(indent: str, items) -> int:
    pad = " " * int(indent)
    for item in items:
        print(f"{pad}- {yaml_scalar(item)}")
    return 0


def dotenv_line(name: str, value: str) -> str:
    """Quote for Kamal secrets files (parsed by the dotenv gem).

    dotenv interpolates $VAR in unquoted and double-quoted values, which silently
    corrupts passwords containing '$'. Single quotes are literal, so prefer them.
    """
    if value == "":
        return f"{name}="
    if "\n" not in value and "'" not in value:
        return f"{name}='{value}'"
    escaped = value.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$")
    return f'{name}="{escaped}"'


PEM_BLOCK_RE = re.compile(r"-----BEGIN ([A-Z0-9 ]+)-----(.*?)-----END \1-----", re.S)


def normalize_pem(value: str) -> str:
    """Restore a PEM whose line breaks were lost in a single-line field.

    Pasting a certificate into a one-line input (a 1Password Environment, a CI variable)
    turns its newlines into spaces or a literal "\\n", and kamal-proxy then finds no PEM data.
    Each block is rebuilt as header, base64 in 64-character lines, footer. A value with no
    PEM block is returned unchanged, for the caller's own check to refuse. So is anything this
    can't rebuild faithfully: a block with header lines (legacy encrypted keys: Proc-Type,
    DEK-Info) or a BEGIN without its END (a chain cut short), rather than dropping part of it.
    """
    text = value.replace("\\r\\n", "\n").replace("\\n", "\n").replace("\r", "")
    blocks = PEM_BLOCK_RE.findall(text)
    if not blocks or text.count("-----BEGIN ") != len(blocks) or any(":" in body for _, body in blocks):
        return value
    out = []
    for label, body in blocks:
        b64 = re.sub(r"\s+", "", body)
        out.append(f"-----BEGIN {label}-----")
        out.extend(b64[i:i + 64] for i in range(0, len(b64), 64))
        out.append(f"-----END {label}-----")
    return "\n".join(out)



def cmd_dotenv(names) -> int:
    for name in names:
        print(dotenv_line(name, os.environ.get(name, "")))
    return 0


def cmd_leak_check(path: str, args) -> int:
    """leak-check FILE SECRET_VAR... [-- CLEAR_VAR...]

    Fails if a secret's value appears in FILE, unless that same value is also the
    value of a declared clear/public variable (then it is not secret by definition).
    """
    with open(path, "r", encoding="utf-8") as handle:
        text = handle.read()
    if "--" in args:
        split = args.index("--")
        names, clear_names = args[:split], args[split + 1:]
    else:
        names, clear_names = args, []
    clear_values = {os.environ.get(n, "") for n in clear_names}
    leaked = []
    for name in names:
        value = os.environ.get(name, "")
        # Ignore short / boolean-ish values that would match by coincidence.
        if len(value) < 8 or value.lower() in ("true", "false", "production", "staging"):
            continue
        if value in clear_values:
            continue
        if value in text:
            leaked.append(name)
    if leaked:
        print(f"secret value(s) found in {path}: {', '.join(leaked)}", file=sys.stderr)
        return 1
    return 0


def main(argv) -> int:
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, args = argv[1], argv[2:]
    if cmd == "parse-env" and len(args) == 2:
        return cmd_parse_env(*args)
    if cmd == "manifest" and len(args) == 1:
        return cmd_manifest(args[0])
    if cmd == "manifest-defaults" and len(args) == 1:
        return cmd_manifest_defaults(args[0])
    if cmd == "yaml-env-map" and args:
        return cmd_yaml_env_map(args[0], args[1:])
    if cmd == "yaml-list" and args:
        return cmd_yaml_list(args[0], args[1:])
    if cmd == "yaml-scalar" and len(args) == 1:
        print(yaml_scalar(args[0]))
        return 0
    if cmd == "dotenv":
        return cmd_dotenv(args)
    if cmd == "leak-check" and args:
        return cmd_leak_check(args[0], args[1:])  # FILE SECRET... [-- CLEAR...]
    if cmd == "pem-normalize" and not args:
        print(normalize_pem(sys.stdin.read()))
        return 0
    if cmd == "uri-encode" and len(args) == 1:
        print(urllib.parse.quote(args[0], safe=""))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
