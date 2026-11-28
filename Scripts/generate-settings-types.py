#!/usr/bin/env python3
"""Writes the `Settings` type in swiftty.d.ts from schema.json, so editors
check what config.js passes to `swiftty.configure` against the same schema
config.jsonc uses. `--check` fails when the declarations are stale."""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = ROOT / "schema.json"
DECLARATIONS = ROOT / "Sources/SwifttyJS/Resources/swiftty.d.ts"
BEGIN = "// BEGIN SETTINGS (generated from schema.json by Scripts/generate-settings-types.py)"
END = "// END SETTINGS"
IDENTIFIER = re.compile(r"^[A-Za-z_$][A-Za-z0-9_$]*$")
PRIMITIVES = {
    "string": "string",
    "number": "number",
    "integer": "number",
    "boolean": "boolean",
    "null": "null",
}


def doc(node, indent):
    text = node.get("description")
    if not text:
        return ""
    lines = text.replace("*/", "*\\/").splitlines()
    pad = " " * indent
    if len(lines) == 1:
        return f"{pad}/** {lines[0]} */\n"
    return pad + "/**\n" + "".join(f"{pad} * {line}\n" for line in lines) + f"{pad} */\n"


def key(name):
    return name if IDENTIFIER.match(name) else json.dumps(name)


def union(parts):
    seen = []
    for part in parts:
        if part not in seen:
            seen.append(part)
    return " | ".join(seen)


def type_of(node, indent):
    if "enum" in node:
        return union(json.dumps(value) for value in node["enum"])
    kinds = node.get("type")
    if isinstance(kinds, list):
        return union(type_of({**node, "type": kind}, indent) for kind in kinds)
    if kinds == "array":
        item = type_of(node.get("items", {}), indent)
        return f"({item})[]" if " " in item else f"{item}[]"
    if kinds == "object":
        return object_type(node, indent)
    if kinds in PRIMITIVES:
        return PRIMITIVES[kinds]
    return "JSONValue"


def object_type(node, indent):
    properties = node.get("properties")
    extra = node.get("additionalProperties")
    if not properties:
        if isinstance(extra, dict):
            return f"{{ [key: string]: {type_of(extra, indent)} }}"
        return "{ [key: string]: JSONValue }"
    required = set(node.get("required", []))
    pad = " " * (indent + 2)
    body = ""
    for name, child in properties.items():
        # `false` forbids a key (system shells take no executable).
        if name == "$schema" or child is False:
            continue
        if child is True:
            child = {}
        optional = "" if name in required else "?"
        body += doc(child, indent + 2)
        body += f"{pad}{key(name)}{optional}: {type_of(child, indent + 2)};\n"
    return "{\n" + body + " " * indent + "}"


def generate():
    schema = json.loads(SCHEMA.read_text())
    return (
        f"{BEGIN}\n"
        "/** Settings for `swiftty.configure`: config.jsonc's keys (schema.json). */\n"
        f"export interface Settings {object_type(schema, 0)}\n"
        f"{END}"
    )


def main():
    text = DECLARATIONS.read_text()
    start, end = text.find(BEGIN), text.find(END)
    if start < 0 or end < start:
        sys.exit(f"{DECLARATIONS}: missing settings markers")
    updated = text[:start] + generate() + text[end + len(END):]
    if "--check" in sys.argv[1:]:
        if updated != text:
            sys.exit(
                f"{DECLARATIONS.relative_to(ROOT)} is stale: "
                "run Scripts/generate-settings-types.py"
            )
        return
    DECLARATIONS.write_text(updated)


if __name__ == "__main__":
    main()
