"""Build an uncompressed WH3 PFH5 Mod pack from this project's sources."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
from tempfile import NamedTemporaryFile
from xml.etree import ElementTree

from map_tables import compile_map_tables
from tables import encode_loc


ROOT = Path(__file__).resolve().parents[1]
HEADER = struct.Struct("<4s6I")
ENTRY = struct.Struct("<IB")
XML_PREAMBLE = re.compile(rb"\A(\s*(?:<!--.*?-->\s*)+)(<\?xml\b[^?]*\?>)", re.S)


def validate_asset(name, data):
    if name.endswith(".lua"):
        data.decode("utf-8")
    elif name.endswith(".xml"):
        # Some upstream TWUI layouts put comments before the XML declaration.
        # Move those comments for validation and keep the original pack bytes.
        checked = XML_PREAMBLE.sub(rb"\2\n\1", data, count=1)
        ElementTree.fromstring(checked)
    elif name.endswith(".rpfm_reserved"):
        json.loads(data)
    elif name.endswith(".png") and not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("invalid PNG signature")



def find_lua51(explicit):
    bundled = ROOT / "tools" / "lua51" / "luac51.exe"
    if explicit:
        candidates = [explicit]
    else:
        candidates = [shutil.which(name) for name in ("luac5.1", "luac51", "luac")]
        if sys.platform == "win32" and bundled.is_file():
            candidates.insert(0, str(bundled))

    for candidate in filter(None, candidates):
        result = subprocess.run(
            [candidate, "-v"], capture_output=True, text=True, encoding="utf-8", errors="replace",
        )
        version = (result.stdout or result.stderr).strip()
        if result.returncode == 0 and re.match(r"Lua 5[.]1(?:[.]|\s|$)", version):
            return candidate, version.splitlines()[0]
    if explicit:
        raise ValueError(f"{explicit} must be a Lua 5.1 syntax compiler")
    return None, None


def collect_files(config, luac):
    source = ROOT / "src"
    tables = config.get("db_tables", {})
    files = compile_map_tables(source / "map_pool", tables)
    folded = set(files)
    lua_count = 0

    for path in sorted(source.rglob("*")):
        if not path.is_file():
            continue
        name = relative = path.relative_to(source).as_posix()
        if relative.startswith("map_pool/"):
            continue
        try:
            if relative.startswith("text/") and relative.endswith(".loc.json"):
                name = relative.removesuffix(".json")
                data = encode_loc(path)
            else:
                data = path.read_bytes()
                validate_asset(name, data)
            if name.endswith(".lua"):
                lua_count += 1
                if luac:
                    result = subprocess.run(
                        [luac, "-p", str(path)], capture_output=True, text=True,
                        encoding="utf-8", errors="replace",
                    )
                    if result.returncode:
                        raise ValueError(result.stderr.strip() or "Lua syntax check failed")
            if name.casefold() in folded:
                raise ValueError(f"duplicate pack path {name}")
        except (ValueError, ElementTree.ParseError, struct.error) as exc:
            raise ValueError(f"src/{relative}: {exc}") from exc
        folded.add(name.casefold())
        files[name] = data

    return files, lua_count


def write_index_name(value):
    if not value or "\0" in value:
        raise ValueError(f"invalid pack index name {value!r}")
    return value.encode("utf-8") + b"\0"


def create_pack(config, files):
    dependencies = config["dependencies"]
    dep_index = b"".join(write_index_name(name) for name in dependencies)
    names = sorted(files, key=str.casefold)

    index = b"".join(
        ENTRY.pack(len(files[name]), 0) + write_index_name(name.replace("/", "\\"))
        for name in names
    )
    header = HEADER.pack(
        b"PFH5", 3, len(dependencies), len(dep_index), len(names), len(index),
        config["container_timestamp"],
    )
    return header + dep_index + index + b"".join(files[name] for name in names)


def write_output(path, contents):
    if path.is_file() and path.read_bytes() == contents:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, prefix=".pack-", delete=False) as temporary:
        temporary_path = Path(temporary.name)
    try:
        temporary_path.write_bytes(contents)
        temporary_path.replace(path)
    finally:
        temporary_path.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "build"))
    parser.add_argument("--output-dir", type=Path, default=ROOT / "build" / "dist")
    parser.add_argument("--luac", help="Lua syntax checker, preferably Lua 5.1")
    parser.add_argument("--against", type=Path, help="also require a byte-for-byte match with this pack")
    args = parser.parse_args()

    try:
        config = json.loads((ROOT / "pack.json").read_text(encoding="utf-8"))
        filename = config["file"]
        if not filename.endswith(".pack") or any(char in filename for char in "/\\:"):
            raise ValueError("pack.json file must be a .pack filename")

        has_lua = any((ROOT / "src").rglob("*.lua"))
        luac, lua_version = find_lua51(args.luac) if has_lua else (None, None)
        files, lua_count = collect_files(config, luac)
        contents = create_pack(config, files)
        digest = hashlib.sha256(contents).hexdigest()

        preview_filename = Path(filename).with_suffix(".png")
        preview_destinations = {
            "preview.png": preview_filename,
            "workshop.png": Path("workshop") / preview_filename,
        }
        previews = {}
        for source_name, destination in preview_destinations.items():
            preview_path = ROOT / "preview" / source_name
            if preview_path.is_file():
                preview = preview_path.read_bytes()
                validate_asset(source_name, preview)
                previews[destination] = preview

        if args.against:
            reference = args.against.read_bytes()
            if contents != reference:
                raise ValueError(
                    f"pack differs from {args.against}\n"
                    f"source SHA-256: {digest}\nreference SHA-256: {hashlib.sha256(reference).hexdigest()}"
                )
            print(f"Byte-for-byte match: {args.against}")

        if lua_count and luac:
            print(f"Lua syntax: {lua_count} files, {lua_version}")
        elif lua_count:
            print(f"Lua syntax: Lua 5.1 compiler unavailable, checked UTF-8 for {lua_count} files")

        if args.action == "build":
            output = args.output_dir / filename
            write_output(output, contents)
            for destination, preview in previews.items():
                write_output(args.output_dir / destination, preview)
            print(f"Built {output} ({len(files)} entries)")
        else:
            print(f"Checked {filename} ({len(files)} entries)")
        print(f"SHA-256 {digest}")
    except (OSError, ValueError, KeyError, struct.error) as exc:
        print(f"Pack maintenance failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

