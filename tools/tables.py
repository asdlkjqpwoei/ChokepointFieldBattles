"""Encode the editable DB and Loc sources used by the local WH3 mods."""

import json
import math
from struct import pack


GUID_MARKER = b"\xfd\xfe\xfc\xff"
VERSION_MARKER = b"\xfc\xfd\xfe\xff"
LOC_MAGIC = b"\xff\xfeLOC\x00"


def string_u8(text):
    raw = text.encode("utf-8")
    return pack("<H", len(raw)) + raw


def string_u16(text):
    raw = text.encode("utf-16-le")
    return pack("<H", len(raw) // 2) + raw


def boolean(value):
    if value == "true":
        return b"\x01"
    if value == "false":
        return b"\x00"
    raise ValueError(f"expected true or false, got {value!r}")


def field(value, field_type):
    if field_type == "StringU8":
        return string_u8(value)
    if field_type == "OptionalStringU8":
        return b"\x01" + string_u8(value) if value else b"\x00"
    if field_type == "Boolean":
        return boolean(value)
    if field_type == "I32":
        return pack("<i", int(value))
    if field_type == "F32":
        number = float(value)
        if not math.isfinite(number):
            raise ValueError(f"expected a finite F32, got {value!r}")
        return pack("<f", number)
    raise ValueError(f"unknown field type {field_type!r}")


def encode_db_rows(definition, rows):
    columns = definition["columns"]
    version = definition["version"]
    header = GUID_MARKER + string_u16(definition["guid"])
    if version:
        header += VERSION_MARKER + pack("<i", version)
    return header + pack("<BI", definition.get("header_flag", 1), len(rows)) + b"".join(
        field(row[column], field_type)
        for row in rows
        for column, field_type in columns.items()
    )


def encode_loc(path):
    document = json.loads(path.read_text(encoding="utf-8"))
    rows = document["rows"]
    encoded_rows = []
    for row in rows:
        if not isinstance(row["tooltip"], bool):
            raise ValueError(f"{row['key']}: tooltip must be a JSON boolean")
        encoded_rows.append(string_u16(row["key"]) + string_u16(row["text"]) + bytes((row["tooltip"],)))
    return LOC_MAGIC + pack("<II", document["version"], len(rows)) + b"".join(encoded_rows)

