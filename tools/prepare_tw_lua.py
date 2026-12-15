"""Prepare the current CMake pack for an explicit TW Lua debug launch."""

import argparse
import json
import os
from pathlib import Path
import sys

from build_pack import write_output


PROJECT = Path(__file__).resolve().parents[1]


def find_dependency(game, item):
    name = item["file"]
    workshop = item["workshop_id"]
    locations = [game / "data" / name]

    override = os.environ.get("WH3_WORKSHOP_DIR")
    if override:
        locations.append(Path(override).expanduser() / workshop / name)
    if game.parent.name.casefold() == "common" and game.parent.parent.name.casefold() == "steamapps":
        locations.append(game.parent.parent / "workshop" / "content" / "1142710" / workshop / name)

    for path in locations:
        if path.is_file():
            return path.resolve()
    raise ValueError(
        f"Debugging requires {name} (Steam Workshop {workshop}). "
        "Install it in the game's data folder or set WH3_WORKSHOP_DIR to the Workshop 1142710 directory."
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, required=True)
    parser.add_argument("--mod-list", required=True)
    args = parser.parse_args()

    try:
        game_setting = os.environ.get("WH3_GAME_DIR")
        if not game_setting:
            raise ValueError("Set WH3_GAME_DIR to the directory containing Warhammer3.exe before starting VS Code.")
        game = Path(game_setting).expanduser().resolve()
        if not (game / "Warhammer3.exe").is_file():
            raise ValueError(f"Warhammer3.exe is missing in {game}")

        list_name = args.mod_list
        if Path(list_name).name != list_name or not list_name.endswith(".tw-lua-mods.txt"):
            raise ValueError("The debug mod list must use a project-specific .tw-lua-mods.txt filename")

        manifest = json.loads((PROJECT / "pack.json").read_text(encoding="utf-8"))
        pack = (args.dist / manifest["file"]).resolve()
        if not pack.is_file():
            raise ValueError(f"Build the project pack before debugging: {pack}")

        paths = [find_dependency(game, item) for item in manifest.get("debug_dependencies", [])]
        paths.append(pack)
        folders = dict.fromkeys(path.parent.as_posix() for path in paths)
        names = [path.name for path in paths]
        for value in (*folders, *names):
            if any(char in value for char in '"\r\n'):
                raise ValueError(f"Cannot use this path in a Warhammer mod list: {value!r}")

        lines = [f'add_working_directory "{folder}";\r\n' for folder in folders]
        lines.extend(f'mod "{name}";\r\n' for name in names)

        output = game / list_name
        write_output(output, "".join(lines).encode("utf-8"))
        print(f"Prepared {output} ({len(paths)} packs)")
    except (OSError, ValueError, KeyError) as exc:
        print(f"TW Lua debug preparation failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

