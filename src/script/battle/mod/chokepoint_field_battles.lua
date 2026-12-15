local Name = "chokepoint_field_battles"
local InMapPool = require("script/chokepoint_field_battles/map_locations")

local function IsPoolBattle()
	local Mr = _G.memreader_plus
	if not Mr then
		return false
	end

	-- battle:battle_type() reads the active battle setup through this accessor.
	-- Resolve the same setup to check the selected terrain asset.
	local Accessor, Count = Mr.find_pattern(
		"48 8B 0D AB 66 5B 01 48 8B F8 48 8B 91 68 04 00 00 48 8B 8A 40 04 00 00 48 8B 91 A8 00 00 00 8B 9A F0 00 00 00"
	)
	if Count ~= 1 then
		return false
	end
	local Global = Mr.add(Mr.add(Accessor, 7), Mr.read_int32(Accessor, 3, true))
	local Game = Mr.read_pointer(Global, 0)
	local Battle = Mr.read_pointer(Game, 0x468)
	local Model = Mr.read_pointer(Battle, 0x440)
	local Setup = Mr.read_pointer(Model, 0xa8)
	return InMapPool(Mr.read_string(Setup, 0x18))
end

local function DeploymentCentroid(Armies)
	local x, z, Count = 0, 0, 0
	for i = 1, Armies:count() do
		local Army = Armies:item(i)
		if not Army:is_reinforcement_army() then
			local Units = Army:units()
			for j = 1, Units:count() do
				local Unit = Units:item(j)
				if Unit:is_deployed() then
					local Position = Unit:position()
					x, z = x + Position:get_x(), z + Position:get_z()
					Count = Count + 1
				end
			end
		end
	end
	if Count > 0 then
		return {x = x / Count, z = z / Count}
	end
end

local function AuthoredLines(Reinforcements, Attacking)
	local Lines = {}
	local Count = Attacking and Reinforcements:attacker_reinforcement_lines_count()
		or Reinforcements:defender_reinforcement_lines_count()
	for i = 1, Count do
		local Line = Attacking and Reinforcements:attacker_reinforcement_line(i)
			or Reinforcements:defender_reinforcement_line(i)
		local Key = Line:script_id()
		if Key and Key ~= "" then
			Lines[Key] = true
		end
	end
	return Lines
end

local function ChooseSpawnZone(Reinforcements, Side, Opposite, UsedZones)
	local Own, Other = Side.centre, Opposite.centre
	local BestZone, BestRank, BestDistance
	for i = 1, Reinforcements:spawn_zone_count() do
		local Zone = Reinforcements:spawn_zone(i)
		if Zone:can_be_used_by_alliance(Side.alliance) then
			local Key = Zone:has_reinforcement_line() and Zone:reinforcement_line():script_id()
			local Authored = Key and Side.lines[Key] and not Opposite.lines[Key]
			local Dedicated = not Zone:can_be_used_by_alliance(Opposite.alliance)
			local SameSide, Distance = Authored or Dedicated, 0
			if Own and Other then
				local Point = Zone:position()
				local x, z = Point:get_x(), Point:get_z()
				Distance = (x - Own.x)^2 + (z - Own.z)^2
				local OppositeDistance = (x - Other.x)^2 + (z - Other.z)^2
				SameSide = Distance < OppositeDistance
			end
			if SameSide then
				local Rank = (Authored or Dedicated) and 2 or 1
				-- Give simultaneous arrivals room before reusing an entrance.
				if not UsedZones[Zone:unique_id()] then
					Rank = Rank + 2
				end
				if not BestRank or Rank > BestRank or Rank == BestRank and Distance < BestDistance then
					BestZone, BestRank, BestDistance = Zone, Rank, Distance
				end
			end
		end
	end
	return BestZone
end

local function SetInitialReinforcements()
	if not bm:is_from_campaign() or bm:is_multiplayer() or bm:is_quest_battle() then
		return
	end
	if bm:battle_type() ~= "land_bridge" or not IsPoolBattle() then
		return
	end

	local Reinforcements = bm:reinforcements()
	local Count = Reinforcements:reinforcement_army_count()
	if Count == 0 then
		return
	end

	local Alliances = bm:alliances()
	if Alliances:count() ~= 2 then
		return
	end
	local Sides = {}
	for i = 1, 2 do
		local Alliance = Alliances:item(i)
		local Armies = Alliance:armies()
		Sides[i] = {
			alliance = Alliance,
			centre = DeploymentCentroid(Armies),
			lines = AuthoredLines(Reinforcements, Alliance:is_attacker())
		}
	end

	local UsedZones = {}
	for i = 1, Count do
		local Reinforcement = Reinforcements:reinforcement_army(i)
		local Units = Reinforcement:army():units()
		local Side = Units:count() > 0 and Units:item(1):alliance_index()
		local Zone = Sides[Side] and ChooseSpawnZone(Reinforcements, Sides[Side], Sides[3 - Side], UsedZones)
		if Zone then
			UsedZones[Zone:unique_id()] = true
			Reinforcement:assign_spawn_zone(Zone)
		else
			ModLog("[" .. Name .. "] no eligible initial spawn zone for reinforcement " .. tostring(i))
		end
	end
end

bm:register_phase_change_callback("Deployment", function()
	local Ok, Problem = pcall(SetInitialReinforcements)
	if not Ok then
		ModLog("[" .. Name .. "] could not assign reinforcements: " .. tostring(Problem))
	end
end)
