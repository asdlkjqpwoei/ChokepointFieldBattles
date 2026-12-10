local in_map_pool = require("script/chokepoint_field_battles/map_locations")
local name = "chokepoint_field_battles"
local eligible_types = {land_normal = true, land_bridge = true, settlement_unfortified = true}
local land = 0
local bridge = 2
local unfortified = 9

-- The terrain loader runs before the battle Lua state, including on worker
-- threads. Its new map instance stores authored zones in attack/defend order.
-- Our two-alliance setup with defender and timeout winner both 0 needs those
-- descriptors in the opposite order so the same boundaries reach the preview,
-- deployment, and camera. The campaign army indices stay in their native order.
local deployment_geometry = [[
    pushfq
    cmp dword ptr [r13+0x04], 2
    jne done
    cmp dword ptr [r13+0xf0], 2
    jne done
    cmp qword ptr [r13+0xf8], 0
    jne done

    push rcx
    push rdx
    push r8
    push r9
    mov rcx, [rsi+0xf0]
    test rcx, rcx
    jz restore
    mov edx, [rcx+0x64]
    mov rcx, [rcx+0x68]
    test rcx, rcx
    jz restore
next_layout:
    test edx, edx
    jz restore
    cmp dword ptr [rcx+0x04], 2
    je two_sides
    add rcx, 0x18
    dec edx
    jmp next_layout
two_sides:
    mov rcx, [rcx+0x08]
    test rcx, rcx
    jz restore
    cmp dword ptr [rcx+0x04], 0
    je restore
    cmp dword ptr [rcx+0x14], 0
    je restore
    mov r8, [rcx]
    mov r9, [rcx+0x08]
    mov rdx, [rcx+0x10]
    mov rax, [rcx+0x18]
    mov [rcx], rdx
    mov [rcx+0x08], rax
    mov [rcx+0x10], r8
    mov [rcx+0x18], r9
restore:
    pop r9
    pop r8
    pop rdx
    pop rcx
done:
    popfq
]]

local function initialise()
	if cm:is_multiplayer() then return end

	local mr = _G.memreader_plus
	if not mr or not mr.patcher or not mr.ud_topointer then
		ModLog("[" .. name .. "] memreader Plus is unavailable")
		return
	end

	local active_pending, active_attacker, active_defender, defending_alliance
	local setup_pending, original_type
	local function is_active(pending)
		return active_pending and mr.eq(pending, active_pending)
			and mr.eq(mr.read_pointer(pending, 0xf0), active_attacker)
			and mr.eq(mr.read_pointer(pending, 0xf8), active_defender)
	end

	local function set_defender(setup)
		if mr.is_null(setup) or mr.read_int32(setup, 0x04) ~= 2 then return end

		local battle_type = mr.read_int32(setup, 0xf0)
		if battle_type ~= land and battle_type ~= bridge and battle_type ~= unfortified then return end
		if not in_map_pool(mr.read_string(setup, 0x18)) then return end

		local old_defender = mr.read_int32(setup, 0xf8)
		if old_defender ~= 0 and old_defender ~= 1 then return end
		if battle_type ~= bridge then mr.write(setup, 0xf0, mr.int32(bridge)) end
		if old_defender ~= defending_alliance or mr.read_int32(setup, 0xfc) ~= defending_alliance then
			-- The timeout decision follows the tactical defending alliance.
			local id = defending_alliance
			mr.write(setup, 0xf8, string.char(id, 0, 0, 0, id, 0, 0, 0))
		end
	end

	local function restore_campaign_type(pending)
		if setup_pending and mr.eq(pending, setup_pending) then
			mr.write(pending, 0xe0, mr.int32(original_type))
			setup_pending, original_type = nil, nil
		end
	end

	-- Warhammer3.exe 9.0.6.0. The setup builder uses the pending type at
	-- several stages, including map selection and deployment generation.
	local sites = {
		{"build_chokepoint_setup", "4C 39 A6 F0 00 00 00 0F 84 DA 13 00 00 4C 39 A6 F8 00 00 00", function(registers)
			local pending = registers.rsi
			if not is_active(pending) or setup_pending then return end
			local battle_type = mr.read_int32(pending, 0xe0)
			if battle_type == land or battle_type == unfortified then
				setup_pending, original_type = pending, battle_type
				mr.write(pending, 0xe0, mr.int32(bridge))
			end
		end},
		{"final_campaign_battle_setup", "48 8B 13 48 8D 8D 90 05 00 00 E8 6B 66 F9 FF 48 8B D0", function(registers)
			restore_campaign_type(registers.rsi)
			if is_active(registers.rsi) then
				set_defender(mr.read_pointer(registers.rbx, 0))
			end
		end},
		{"restore_after_setup", "4C 8D 9C 24 A8 06 00 00 41 0F 28 73 E8 41 0F 28 7B D8", function(registers)
			restore_campaign_type(registers.rsi)
		end},
	}
	for _, site in ipairs(sites) do
		local address, count = mr.find_pattern(site[2])
		if count ~= 1 then
			ModLog("[" .. name .. "] unsupported executable layout at " .. site[1])
			return
		end
		site[2] = address
	end
	local terrain_site, terrain_matches = mr.find_pattern(
		"8B 86 1C 01 00 00 41 89 85 F0 00 00 00 48 8B 86 F0 00 00 00 4C 8B CE"
	)
	if terrain_matches ~= 1 then
		ModLog("[" .. name .. "] unsupported deployment terrain layout")
		return
	end

	local patch, problem = mr.patcher(name)
	if not patch then
		ModLog("[" .. name .. "] " .. tostring(problem))
		return
	end
	for i, site in ipairs(sites) do
		local installed, install_error = patch:site(site[1], site[2], site[3])
		if not installed then
			for j = 1, i - 1 do patch:remove(sites[j][1]) end
			ModLog("[" .. name .. "] " .. tostring(install_error))
			return
		end
	end
	local terrain_patch, terrain_error = patch:cave("authored_deployment_sides", terrain_site, {asm = deployment_geometry})
	if not terrain_patch then
		for _, site in ipairs(sites) do patch:remove(site[1]) end
		ModLog("[" .. name .. "] " .. tostring(terrain_error))
		return
	end

	local function clear()
		active_pending, active_attacker, active_defender, defending_alliance = nil, nil, nil, nil
	end

	local function prepare_battle()
		local battle = cm:model():pending_battle()
		if battle:is_null_interface() or not battle:is_active()
			or not eligible_types[battle:battle_type()] or battle:set_piece_battle_key() ~= "" then
			clear()
			return
		end
		local pending = mr.read_pointer(mr.ud_topointer(battle), 0x10)
		if mr.is_null(pending) then
			clear()
			return
		end
		local pending_type = mr.read_int32(pending, 0xe0)
		if pending_type ~= land and pending_type ~= bridge and pending_type ~= unfortified then
			clear()
			return
		end

		local faction = cm:get_local_faction_name(true)
		local local_alliance
		if cm:pending_battle_cache_faction_is_attacker(faction) then
			local_alliance = 0
		elseif cm:pending_battle_cache_faction_is_defender(faction) then
			local_alliance = 1
		else
			clear()
			return
		end

		local already_prepared = is_active(pending) and defending_alliance == local_alliance
		active_pending, defending_alliance = pending, local_alliance
		active_attacker = mr.read_pointer(pending, 0xf0)
		active_defender = mr.read_pointer(pending, 0xf8)
		set_defender(mr.read_pointer(pending, 0x100))
		-- The refresh can emit ScriptEventPendingBattle again for the same
		-- pending record. Its native rebuild already sees the active alliance.
		if not already_prepared then cm.game_interface:update_pending_battle() end
	end

	core:add_listener(name .. "_pending", "ScriptEventPendingBattle", true, function()
		local ok, error_message = pcall(prepare_battle)
		if not ok then
			clear()
			ModLog("[" .. name .. "] could not prepare battle: " .. tostring(error_message))
		end
	end, true)
	core:add_listener(name .. "_approach", "BattleApproach", true, clear, true)
	core:add_listener(name .. "_completed", "BattleCompleted", true, clear, true)
end

cm:add_first_tick_callback(initialise)
