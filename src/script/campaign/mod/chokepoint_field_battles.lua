local InMapPool = require("script/chokepoint_field_battles/map_locations")
local Name = "chokepoint_field_battles"
local EligibleTypes = {land_normal = true, land_bridge = true, settlement_unfortified = true}
local Land = 0
local Bridge = 2
local Unfortified = 9

-- The terrain loader runs before the battle Lua state, including on worker
-- threads. Its new map instance stores authored zones in attack/defend order.
-- Our two-alliance setup with defender and timeout winner both 0 needs those
-- descriptors in the opposite order so the same boundaries reach the preview,
-- deployment, and camera. The campaign army indices stay in their native order.
local DeploymentGeometry = [[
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

local function Initialise()
	if cm:is_multiplayer() then
		return
	end

	local Mr = _G.memreader_plus
	if not Mr or not Mr.patcher or not Mr.ud_topointer then
		ModLog("[" .. Name .. "] memreader Plus is unavailable")
		return
	end

	local ActivePending, ActiveAttacker, ActiveDefender, DefendingAlliance
	local SetupPending, OriginalType
	local function IsActive(Pending)
		return ActivePending and Mr.eq(Pending, ActivePending)
			and Mr.eq(Mr.read_pointer(Pending, 0xf0), ActiveAttacker)
			and Mr.eq(Mr.read_pointer(Pending, 0xf8), ActiveDefender)
	end

	local function SetDefender(Setup)
		if Mr.is_null(Setup) or Mr.read_int32(Setup, 0x04) ~= 2 then
			return
		end

		local BattleType = Mr.read_int32(Setup, 0xf0)
		if BattleType ~= Land and BattleType ~= Bridge and BattleType ~= Unfortified then
			return
		end
		if not InMapPool(Mr.read_string(Setup, 0x18)) then
			return
		end

		local OldDefender = Mr.read_int32(Setup, 0xf8)
		if OldDefender ~= 0 and OldDefender ~= 1 then
			return
		end
		if BattleType ~= Bridge then
			Mr.write(Setup, 0xf0, Mr.int32(Bridge))
		end
		if OldDefender ~= DefendingAlliance or Mr.read_int32(Setup, 0xfc) ~= DefendingAlliance then
			-- The timeout decision follows the tactical defending alliance.
			local Id = DefendingAlliance
			Mr.write(Setup, 0xf8, string.char(Id, 0, 0, 0, Id, 0, 0, 0))
		end
	end

	local function RestoreCampaignType(Pending)
		if SetupPending and Mr.eq(Pending, SetupPending) then
			Mr.write(Pending, 0xe0, Mr.int32(OriginalType))
			SetupPending, OriginalType = nil, nil
		end
	end

	-- Warhammer3.exe 9.0.6.0. The setup builder uses the pending type at
	-- several stages, including map selection and deployment generation.
	local Sites = {
		{"build_chokepoint_setup", "4C 39 A6 F0 00 00 00 0F 84 DA 13 00 00 4C 39 A6 F8 00 00 00", function(Registers)
			local Pending = Registers.rsi
			if not IsActive(Pending) or SetupPending then
				return
			end
			local BattleType = Mr.read_int32(Pending, 0xe0)
			if BattleType == Land or BattleType == Unfortified then
				SetupPending, OriginalType = Pending, BattleType
				Mr.write(Pending, 0xe0, Mr.int32(Bridge))
			end
		end},
		{"final_campaign_battle_setup", "48 8B 13 48 8D 8D 90 05 00 00 E8 6B 66 F9 FF 48 8B D0", function(Registers)
			RestoreCampaignType(Registers.rsi)
			if IsActive(Registers.rsi) then
				SetDefender(Mr.read_pointer(Registers.rbx, 0))
			end
		end},
		{"restore_after_setup", "4C 8D 9C 24 A8 06 00 00 41 0F 28 73 E8 41 0F 28 7B D8", function(Registers)
			RestoreCampaignType(Registers.rsi)
		end},
	}
	for _, Site in ipairs(Sites) do
		local Address, Count = Mr.find_pattern(Site[2])
		if Count ~= 1 then
			ModLog("[" .. Name .. "] unsupported executable layout at " .. Site[1])
			return
		end
		Site[2] = Address
	end
	local TerrainSite, TerrainMatches = Mr.find_pattern(
		"8B 86 1C 01 00 00 41 89 85 F0 00 00 00 48 8B 86 F0 00 00 00 4C 8B CE"
	)
	if TerrainMatches ~= 1 then
		ModLog("[" .. Name .. "] unsupported deployment terrain layout")
		return
	end

	local Patch, Problem = Mr.patcher(Name)
	if not Patch then
		ModLog("[" .. Name .. "] " .. tostring(Problem))
		return
	end
	for i, Site in ipairs(Sites) do
		local Installed, InstallError = Patch:site(Site[1], Site[2], Site[3])
		if not Installed then
			for j = 1, i - 1 do Patch:remove(Sites[j][1]) end
			ModLog("[" .. Name .. "] " .. tostring(InstallError))
			return
		end
	end
	local TerrainPatch, TerrainError = Patch:cave("authored_deployment_sides", TerrainSite, {asm = DeploymentGeometry})
	if not TerrainPatch then
		for _, Site in ipairs(Sites) do Patch:remove(Site[1]) end
		ModLog("[" .. Name .. "] " .. tostring(TerrainError))
		return
	end

	local function Clear()
		ActivePending, ActiveAttacker, ActiveDefender, DefendingAlliance = nil, nil, nil, nil
	end

	local function PrepareBattle()
		local Battle = cm:model():pending_battle()
		if Battle:is_null_interface() or not Battle:is_active()
			or not EligibleTypes[Battle:battle_type()] or Battle:set_piece_battle_key() ~= "" then
			Clear()
			return
		end
		local Pending = Mr.read_pointer(Mr.ud_topointer(Battle), 0x10)
		if Mr.is_null(Pending) then
			Clear()
			return
		end
		local PendingType = Mr.read_int32(Pending, 0xe0)
		if PendingType ~= Land and PendingType ~= Bridge and PendingType ~= Unfortified then
			Clear()
			return
		end

		local Faction = cm:get_local_faction_name(true)
		local LocalAlliance
		if cm:pending_battle_cache_faction_is_attacker(Faction) then
			LocalAlliance = 0
		elseif cm:pending_battle_cache_faction_is_defender(Faction) then
			LocalAlliance = 1
		else
			Clear()
			return
		end

		local AlreadyPrepared = IsActive(Pending) and DefendingAlliance == LocalAlliance
		ActivePending, DefendingAlliance = Pending, LocalAlliance
		ActiveAttacker = Mr.read_pointer(Pending, 0xf0)
		ActiveDefender = Mr.read_pointer(Pending, 0xf8)
		SetDefender(Mr.read_pointer(Pending, 0x100))
		-- The refresh can emit ScriptEventPendingBattle again for the same
		-- pending record. Its native rebuild already sees the active alliance.
		if not AlreadyPrepared then
			cm.game_interface:update_pending_battle()
		end
	end

	core:add_listener(Name .. "_pending", "ScriptEventPendingBattle", true, function()
		local Ok, ErrorMessage = pcall(PrepareBattle)
		if not Ok then
			Clear()
			ModLog("[" .. Name .. "] could not prepare battle: " .. tostring(ErrorMessage))
		end
	end, true)
	core:add_listener(Name .. "_approach", "BattleApproach", true, Clear, true)
	core:add_listener(Name .. "_completed", "BattleCompleted", true, Clear, true)
end

cm:add_first_tick_callback(Initialise)
