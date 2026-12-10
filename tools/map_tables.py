"""Compile the allowed map pools into WH3 catchment override records."""

import csv
import json
import re

from tables import encode_db_rows


FIELD_BATTLE_TYPES = ("land_normal", "land_bridge")
POOL_PREFIX = "chokepoint_field_"


def read_tsv(path):
    with path.open(encoding="utf-8", newline="") as source:
        return list(csv.DictReader(source, delimiter="\t"))


def compile_map_tables(source, definitions):
    maps = {}
    locations = set()
    for entry in read_tsv(source / "maps.tsv"):
        key = entry["battle"]
        location = entry["battle_map_location"]
        coordinate = (location, entry["catchment_name"])
        if key in maps or coordinate in locations:
            raise ValueError(f"Duplicate map: {key} ({coordinate})")
        if not re.fullmatch(r"terrain/battles/[a-z0-9_]+/", location):
            raise ValueError(f"Invalid map path: {location}")
        maps[key] = entry
        locations.add(coordinate)

    config = json.loads((source / "pools.json").read_text(encoding="utf-8"))
    rules = config["geography"]
    patterns = [(re.compile(rule["area_pattern"]), rule["pool"]) for rule in rules]
    tile_pools = config["tile_upgrades"]
    pools = {rule["pool"]: rule["maps"] for rule in rules}
    if len(pools) != len(rules):
        raise ValueError("Geography pool names must be unique")
    pools["fallback"] = [config["fallback"]]
    tile_group = {tag: "tile_" + tag.replace(":", "_") for tag in tile_pools}
    pools.update((tile_group[tag], keys) for tag, keys in tile_pools.items())

    groups = []
    group_battles = []
    mappings = []
    for pool, keys in pools.items():
        if not keys or len(set(keys)) != len(keys):
            raise ValueError(f"Map pool is empty or has duplicate maps: {pool}")
        group = POOL_PREFIX + pool
        groups.append({
            "group": group,
            "battle_type_override": "land_bridge",
            "battle_type_requested": "land_normal",
        })
        for key in keys:
            entry = maps[key]
            group_battles.append({
                "group": group,
                "battle_map_location": entry["battle_map_location"],
                "catchment_name": entry["catchment_name"],
                "tile_upgrades": entry["tile_upgrades"],
            })

    seen_areas = set()
    used_pools = set()
    for row in read_tsv(source / "campaign_areas.tsv"):
        area = row["area"]
        campaign_path = row["battle_path"]
        if (campaign_path, area) in seen_areas:
            raise ValueError(f"Duplicate campaign area: {campaign_path}/{area}")
        seen_areas.add((campaign_path, area))
        matched = [pool for pattern, pool in patterns if pattern.fullmatch(area)]
        if len(matched) > 1:
            raise ValueError(f"Ambiguous geographic pools for {area}: {matched}")
        geographic_pool = matched[0] if matched else "fallback"
        tags = row["tile_upgrade_tags"].split("|") if row["tile_upgrade_tags"] else []
        for tag in ("", *tags):
            pool = tile_group.get(tag, geographic_pool)
            used_pools.add(pool)
            for battle_type in FIELD_BATTLE_TYPES:
                mappings.append({
                    "area": area,
                    "attacker": "*",
                    "battle_group": POOL_PREFIX + pool,
                    "battle_type": battle_type,
                    "battle_path": campaign_path,
                    "defender": "*",
                    "required_tile_upgrades": tag,
                })

    used_maps = {key for pool in used_pools for key in pools[pool]}
    if unused := maps.keys() - used_maps:
        raise ValueError(f"Maps have no campaign route: {', '.join(sorted(unused))}")
    records = {
        "battle_catchment_override_groups_tables": groups,
        "battle_catchment_override_group_battles_tables": group_battles,
        "battle_catchment_override_battle_mappings_tables": mappings,
    }
    files = {
        path: encode_db_rows(definition, records[path.split("/")[1]])
        for path, definition in definitions.items()
    }
    lua_locations = ['-- Generated from src/map_pool/maps.tsv.', 'local locations = {']
    for location in sorted({location.rstrip("/") for location, _ in locations}):
        lua_locations.append(f'\t["{location}"] = true,')
    lua_locations.extend((
        '}',
        '',
        'return function(path)',
        '    local location = path:lower():gsub([[\\]], "/"):match("^(terrain/battles/[^/]+)")',
        '    return locations[location] == true',
        'end',
    ))
    files["script/chokepoint_field_battles/map_locations.lua"] = (
        "\r\n".join(lua_locations) + "\r\n"
    ).encode("utf-8")
    print(f"Map pool: {len(maps)} maps, {len(used_pools)} pools, {len(seen_areas)} campaign areas")
    return files
