local name = "chokepoint_field_battles"
local in_map_pool = require("script/chokepoint_field_battles/map_locations")

local function is_pool_battle()
	local mr = _G.memreader_plus
	if not mr then return false end

	-- battle:battle_type() reads the active battle setup through this accessor.
	-- Resolve the same setup to check the selected terrain asset.
	local accessor, count = mr.find_pattern(
		"48 8B 0D AB 66 5B 01 48 8B F8 48 8B 91 68 04 00 00 48 8B 8A 40 04 00 00 48 8B 91 A8 00 00 00 8B 9A F0 00 00 00"
	)
	if count ~= 1 then return false end
	local global = mr.add(mr.add(accessor, 7), mr.read_int32(accessor, 3, true))
	local game = mr.read_pointer(global, 0)
	local battle = mr.read_pointer(game, 0x468)
	local model = mr.read_pointer(battle, 0x440)
	local setup = mr.read_pointer(model, 0xa8)
	return in_map_pool(mr.read_string(setup, 0x18))
end

local function deployment_centroid(armies)
	local x, z, count = 0, 0, 0
	for i = 1, armies:count() do
		local army = armies:item(i)
		if not army:is_reinforcement_army() then
			local units = army:units()
			for j = 1, units:count() do
				local unit = units:item(j)
				if unit:is_deployed() then
					local position = unit:position()
					x, z = x + position:get_x(), z + position:get_z()
					count = count + 1
				end
			end
		end
	end
	if count > 0 then return {x = x / count, z = z / count} end
end

local function authored_lines(reinforcements, attacking)
	local lines = {}
	local count = attacking and reinforcements:attacker_reinforcement_lines_count()
		or reinforcements:defender_reinforcement_lines_count()
	for i = 1, count do
		local line = attacking and reinforcements:attacker_reinforcement_line(i)
			or reinforcements:defender_reinforcement_line(i)
		local key = line:script_id()
		if key and key ~= "" then lines[key] = true end
	end
	return lines
end

local function choose_spawn_zone(reinforcements, side, opposite, used_zones)
	local own, other = side.centre, opposite.centre
	local best_zone, best_rank, best_distance
	for i = 1, reinforcements:spawn_zone_count() do
		local zone = reinforcements:spawn_zone(i)
		if zone:can_be_used_by_alliance(side.alliance) then
			local key = zone:has_reinforcement_line() and zone:reinforcement_line():script_id()
			local authored = key and side.lines[key] and not opposite.lines[key]
			local dedicated = not zone:can_be_used_by_alliance(opposite.alliance)
			local same_side, distance = authored or dedicated, 0
			if own and other then
				local point = zone:position()
				local x, z = point:get_x(), point:get_z()
				distance = (x - own.x)^2 + (z - own.z)^2
				local opposite_distance = (x - other.x)^2 + (z - other.z)^2
				same_side = distance < opposite_distance
			end
			if same_side then
				local rank = (authored or dedicated) and 2 or 1
				-- Give simultaneous arrivals room before reusing an entrance.
				if not used_zones[zone:unique_id()] then rank = rank + 2 end
				if not best_rank or rank > best_rank or rank == best_rank and distance < best_distance then
					best_zone, best_rank, best_distance = zone, rank, distance
				end
			end
		end
	end
	return best_zone
end

local function set_initial_reinforcements()
	if not bm:is_from_campaign() or bm:is_multiplayer() or bm:is_quest_battle() then return end
	if bm:battle_type() ~= "land_bridge" or not is_pool_battle() then return end

	local reinforcements = bm:reinforcements()
	local count = reinforcements:reinforcement_army_count()
	if count == 0 then return end

	local alliances = bm:alliances()
	if alliances:count() ~= 2 then return end
	local sides = {}
	for i = 1, 2 do
		local alliance = alliances:item(i)
		local armies = alliance:armies()
		sides[i] = {
			alliance = alliance,
			centre = deployment_centroid(armies),
			lines = authored_lines(reinforcements, alliance:is_attacker())
		}
	end

	local used_zones = {}
	for i = 1, count do
		local reinforcement = reinforcements:reinforcement_army(i)
		local units = reinforcement:army():units()
		local side = units:count() > 0 and units:item(1):alliance_index()
		local zone = sides[side] and choose_spawn_zone(reinforcements, sides[side], sides[3 - side], used_zones)
		if zone then
			used_zones[zone:unique_id()] = true
			reinforcement:assign_spawn_zone(zone)
		else
			ModLog("[" .. name .. "] no eligible initial spawn zone for reinforcement " .. tostring(i))
		end
	end
end

bm:register_phase_change_callback("Deployment", function()
	local ok, problem = pcall(set_initial_reinforcements)
	if not ok then ModLog("[" .. name .. "] could not assign reinforcements: " .. tostring(problem)) end
end)
