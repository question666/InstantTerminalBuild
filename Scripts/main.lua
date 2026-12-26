-- ============================================================================
-- Instant Terminal Build  v1.13.2  (Palworld 1.1 / Steam / Windows)
-- v1.12.10: smoothness fix - StaticFindObject path lookup (zero hot FindAllOf
--          scans, <=1/s throttled fallback, per-tick capsule memo) and exact
--          modal-window whitelist (no build-HUD unresolved stalls).
-- v1.12.9: v1.12.1-style free move / jump / crouch / roll / chest / summon-recall
--          during auto build (quiet post-interrupt resume via MOF delay), MOF + local
--          JSON options, manual terminal recognition toggle. Fixes TMap key unwrap.
-- v1.12.2: MOF (Mod Options Framework) live options: custom external-interrupt resume
--          delay (ms) and manual-terminal auto-build toggle; Apply takes effect instantly.
-- v1.12.1: summon/return Pal yield hardened (action instance observer + ActionQueue 65/68 + 1.2 s post-drop quiet delay)
-- 默认只建 SBB 蓝图终端虚影；接入 MOF 模组选项面板，可即时开关手动终端自动建造与自定义续建延时（客户端模组）
--
-- What it does (v1.12.0 targeting rule)
--   Only a PalBoxV2 build ghost that was spawned by SBB (Simple Building
--   Blueprints / BlueprintResearch) blueprint placement is finished
--   automatically through the game's own build flow. SBB's dedicated
--   session callback SBB_BuildSessionObserveBuildActor on
--   BP_SBBBuildSessionActor_C identifies the exact spawned PalBuildObject
--   actors owned by SBB; only terminal actors (PalBoxV2) among them are
--   whitelisted and tracked. Manually placed terminals, terminals placed
--   by other mods, and non-terminal SBB blueprint members (walls,
--   foundations, roofs, etc.) are NEVER triggered.
--   Free movement while hammering, fast resume after jump/cancel and the
--   summon/return Pal yield guard (v1.11.3) are all kept unchanged.
--
-- Original build flow (unchanged):
--   Each accepted terminal ghost is finished automatically:
--     * single-player / host (authority): instant finish;
--     * dedicated server (remote client): the character performs the work at
--       its own work speed (~10 s at the default 100), from any distance and
--       from any facing direction.
--
-- 360° remote interaction (v1.9.x)
--   a. For the whole build the ghost's interact capsule is kept glued to the
--      local player ("follow" strategy).  The stock StartTriggerInteract only
--      enters the interacting state while that capsule is within the
--      character's interaction reach.
--   b. Before every trigger, UPalInteractComponent.TargetInteractiveObject is
--      pointed directly at the ghost's capsule through the engine's own
--      FInterfaceProperty::ImportText (read back and verified first), so the
--      character and camera do NOT need to face the ghost.
--   c. The capsule is always moved back when tracking ends (finish, dismantle,
--      refusal or give-up).  If the capsule cannot be moved the tracker falls
--      back to the stock target ("direct") path.
--
-- Robustness
--   * an idle duplicate ghost (a placement spawns two actors about a second
--     apart) never touches the shared interact component;
--   * dismantling a ghost mid-build frees the follow claim immediately so the
--     next ghost takes over within one poll;
--   * a refused work request releases the interaction at once; three
--     consecutive refusals stop tracking;
--   * if the work amount never moves before any progress is made, tracking
--     stops after 16 triggers or 45 s, releasing the character cleanly.

-- Free movement & jump while building (v1.11.0, dedicated-server client path)
--   a. Hammering sets the local CharacterMovement MoveDisableFlag 'action'
--      entry to true, locking movement. While interacting we set only that
--      'action' entry (and the same 'action' entry in JumpDisableFlag) back
--      to false through TMap element value setters. Other flags (such as
--      GroundRayCheck or death states) are never touched. The character can
--      walk and jump freely while the server-side work continues; the mod
--      itself never moves the character or the camera.
--   b. If an action (for example a jump) still ends the work interaction,
--      once work has already been accepted by the server we detect the drop
--      and re-issue the stock interaction after one 150 ms poll tick (only
--      when no request reply is pending). The server's accumulated work
--      amount is kept and the hammering resumes immediately. All original
--      safety valves (3 consecutive refusals, initial no-progress) remain.
--   c. Player action guard (v1.11.3): before re-triggering hammering we read
--      ActionComponent:GetCurrentActionType(false). While SpawnOtomoPal (65)
--      or ReturnOtomoPal (68) is active, ITB does not start an interaction
--      and lets that action finish; hammering resumes once it ends.
-- Frozen-replication recovery (v1.9.3)
--   On a dedicated server the ghost build actor stops replicating to a client
--   that is far away (out of the map-object relevance range).  The server
--   still performs and finishes the work the mod requested, but the client
--   keeps its last snapshot (Building / 9 s countdown / cur=0) until the
--   player walks back into range.  v1.9.3 detects that: after an accepted work
--   request, when the client has seen no progress at all for the expected
--   build time, it ends the swing and re-requests the work once.  The reply is
--   either Success (still building: keep waiting and probe again) or
--   FailedNotFoundWork (the server no longer has this work: it finished it).
--   In the latter case the completion is applied to the local ghost through
--   the game's OWN RepNotify handlers (OnRep_StateChanged /
--   OnRep_CurrentWorkAmount / OnRep_InProgress / OnRep_BuildProgressVisualRate
--   / OnRep_CurrentState), so the native visual / HUD / state machine complete
--   exactly as if the state had replicated.  When the player later walks back
--   into range the server replicates the same final values, so nothing flips.
--
-- Standalone UE4SS Lua mod. CLIENT ONLY: nothing has to be installed on the
-- server (no UE4SS, no mod, no server restart, no config).
--
-- Two execution modes, chosen at runtime:
--
--   1) AUTHORITY (single-player, or the host of a co-op / listen-server world)
--      The v1.0 path: top up UPalWorkProgress.CurrentWorkAmount and call the
--      game's own server routine UPalBuildProcess:OnFinishWorkInServer().
--      This works because in these modes the local process IS the server.
--
--   2) REMOTE CLIENT (dedicated server, or a non-host co-op player)
--      A mod cannot legally finish a build from a remote client by writing
--      state (the work / actor state is replicated server -> client one way)
--      and hand-made "start player work" RPCs crash the stock client (the
--      stock reply handler asserts on RequestIDs that were not issued by the
--      stock interaction code, PalNetworkWorkProgressComponent.cpp:59).
--      So v1.2.0 does exactly what the player's keyboard does: it calls the
--      game's own interaction entry on the local character
--
--        UPalInteractComponent::StartTriggerInteract(
--            EPalInteractiveObjectActionType.Interact1 (1), false, false)
--
--      which is the same local call the game makes when the player holds F
--      on the ghost. The stock client code then creates a real RequestID,
--      registers it in its own table, sends RequestStartPlayerWork_ToServer,
--      and the SERVER performs the work at the player's work speed
--      (~10 s for the 1000 work PalBox terminal), finishes the build process
--      on the server, saves it, and replicates "Available" to everybody.
--      Nothing is faked: the terminal becomes a real solid building and is
--      still solid after a reconnect.
--
--      For the whole build the ghost's interact capsule is moved onto the
--      local player ("follow" strategy) and kept glued there, because the
--      stock StartTriggerInteract only enters the interacting state when that
--      capsule is within the character's interaction reach. The capsule is
--      moved back afterwards. To be independent of facing, the ghost capsule
--      is also written into TargetInteractiveObject right before every trigger.
--      The SERVER still does all the work at the player's own work speed:
--      build time is entirely decided by the server (1000 work / player work
--      speed, about 10 s at the default work speed of 100). Nothing is faked
--      or written locally.
--
-- Discovery: NotifyOnNewObject("/Script/Pal.PalBuildObject"),
-- RegisterHook("PalBuildObject:OnRep_CurrentState"), plus a delayed
-- FindAllOf("PalBuildObject") sweep after possession / at load so ghosts that
-- already existed when the client joined are picked up as well.
-- ============================================================================

local TAG = "[ITB] "
local VERSION = "1.13.2"

-- Authority-side (single-player / listen-server host) completion
local RETRY_DELAY_MS = 250
local MAX_ATTEMPTS = 80
local FINISH_CALL_INTERVAL = 2
local SAMPLE_LOG_LIMIT = 12

-- Remote-client (dedicated server) auto-interact completion
local CLIENT_POLL_MS = 150
local CLIENT_TRIGGER_RETRY_MS = 700
local CLIENT_TRIGGER_MAX_ATTEMPTS = 300
local CLIENT_PROGRESS_LOG_MS = 1000
local CLIENT_TRACK_TIMEOUT_MS = 300000
local CLIENT_DIRECT_DISTANCE = 700  -- v1.9.0: only used to retry "follow" after a direct fallback
local CLIENT_STALL_MS = 1300
local CLIENT_NO_WORK_GIVEUP_MS = 12000
local CLIENT_REPLY_GRACE_MS = 900
-- [v1.9.2] Safety valves: never hammer forever (it locks the character in the
-- swing animation).  Abort when the server keeps refusing the work request,
-- or when the work amount has not moved at all after this many triggers.
local CLIENT_REJECT_GIVEUP = 3
local CLIENT_NO_PROGRESS_ATTEMPTS = 16
local CLIENT_NO_PROGRESS_MS = 45000
local WORK_REQUEST_SUCCESS = 0
local WORK_REQUEST_FAILED_NOT_FOUND = 3
-- [v1.9.3] frozen-replication recovery: completion probe schedule (ms)
local CLIENT_PROBE_MIN_MS = 2500
local CLIENT_PROBE_MAX_MS = 12000
local CLIENT_PROBE_GAP_MS = 2500
local CLIENT_PROBE_RATIO = 1.05
local CLIENT_PROBE_PAD_MS = 500
local INTERACT_ACTION_INTERACT1 = 1
local ACTION_TYPE_SPAWN_OTOMO = 65
local ACTION_TYPE_RETURN_OTOMO = 68
-- [v1.12.9] Non-hammer EPalActionType values that ITB must yield to (read
-- directly from the game executable's UEnum table): 13 JumpAction,
-- 14 RollingAction, 69-72 Step_*, 103 BackStep, 104-105 SideStep_*,
-- 111-112 RoundStep_*. Never include 26 (Architecture = our hammer) or
-- 106 (GetOff_HorseRide = stock stale idle return with nil action class).
local PLAYER_YIELD_ACTION_TYPES = {
    [13] = true, [14] = true,
    [69] = true, [70] = true, [71] = true, [72] = true,
    [103] = true, [104] = true, [105] = true,
    [111] = true, [112] = true,
}
-- [v1.12.1] Summon/return Pal yield settings
local CLIENT_EXTERNAL_DROP_RESUME_MS = 1200
-- [v1.12.2] Mod Options Framework (MOF / PalModOptions) live settings
local MOF_SCHEMA_ID = "InstantTerminalBuild"
local MOF_PREFIX = "PalModOptions.V1."
local MOF_DELAY_MIN_MS = 150
local MOF_DELAY_MAX_MS = 60000
local mof_settings = {
    manual_terminal_enabled = false,
    external_resume_delay_ms = CLIENT_EXTERNAL_DROP_RESUME_MS,
}
-- [v1.12.6] Forward-declared event-driven MOF sync (official SDK Client.sync).
local mof_sync_from_event = nil
local function get_external_resume_delay_ms()
    local v = tonumber(mof_settings.external_resume_delay_ms) or CLIENT_EXTERNAL_DROP_RESUME_MS
    if v < MOF_DELAY_MIN_MS then return MOF_DELAY_MIN_MS end
    if v > MOF_DELAY_MAX_MS then return MOF_DELAY_MAX_MS end
    return math.floor(v)
end
local OTOMO_YIELD_SECONDS = 3.5
local OTOMO_ACTION_CLASS_PATHS = {
    "/Game/Pal/Blueprint/Action/Palmi/BP_ActionSpawnOtomoPal.BP_ActionSpawnOtomoPal_C",
    "/Game/Pal/Blueprint/Action/Palmi/BP_ActionReturnOtomoPal.BP_ActionReturnOtomoPal_C",
}
local otomo_yield_until_clock = 0
local otomo_yield_log_count = 0

local TERMINAL_ACTOR_NAME_PATTERN = "palbox"
local TERMINAL_BUILD_ID_PATTERN = "palboxv2"
local ACTOR_STATE_AVAILABLE = 3
local PROCESS_STATE_COMPLETED = 1

local ACTOR_STATE_NAMES = {
    { pattern = "notavailable", value = 4 },
    { pattern = "available", value = ACTOR_STATE_AVAILABLE },
    { pattern = "building", value = 2 },
    { pattern = "simulation", value = 1 },
    { pattern = "init", value = 0 },
}

local PROCESS_STATE_NAMES = {
    { pattern = "completed", value = PROCESS_STATE_COMPLETED },
    { pattern = "building", value = 0 },
}

-- Release build: only key events are logged.  Set to true (and reload /
-- restart) to print step-by-step diagnostics to UE4SS.log when reporting an
-- issue.
local DEBUG = false

local function log(message)
    print(TAG .. tostring(message) .. "\n")
end

-- Verbose step-by-step diagnostics are off in release builds; set DEBUG = true
-- (and reload / restart) when tracing a problem.
local function dlog(message)
    if DEBUG then
        print(TAG .. tostring(message) .. "\n")
    end
end

-- [v1.12.6] NEVER issue value["get"] on a UObject/userdata: in UE4SS __index("get")
-- falls back to ClassPrivate -> UStruct fields and dereferences ChildProperties in
-- native C++ (a hardware AV that pcall cannot catch if the object was freed/reused).
-- General unwrap() only unwraps plain Lua wrapper tables via rawget("get").
local function unwrap(value)
    if type(value) ~= "table" then return value end
    local getter = rawget(value, "get")
    if type(getter) ~= "function" then return value end
    local ok, result = pcall(getter, value)
    if ok and result ~= nil then return result end
    return value
end

-- For RemoteUnrealParam / TMap ForEach wrappers ONLY inside the synchronous
-- callback that received them (the native caller keeps them alive on its stack).
local function unwrap_live_param(value)
    if type(value) ~= "table" and type(value) ~= "userdata" then return value end
    local ok, result = pcall(function() return value:get() end)
    if ok and result ~= nil then return result end
    return value
end

local function is_valid_object(value)
    value = unwrap(value)
    if value == nil or (type(value) ~= "table" and type(value) ~= "userdata") then
        return false
    end
    local ok, valid = pcall(function() return value:IsValid() end)
    return ok and valid == true
end

local function value_to_string(value)
    value = unwrap(value)
    if value == nil then return "<nil>" end
    local ok, result = pcall(function() return value:ToString() end)
    if ok and result ~= nil then return tostring(result) end
    ok, result = pcall(function() return value:GetFullName() end)
    if ok and result ~= nil then return tostring(result) end
    return tostring(value)
end

local function object_name(value)
    value = unwrap(value)
    if value == nil then return "<nil>" end
    local ok, valid = pcall(function() return value:IsValid() end)
    if not ok or not valid then return "<invalid>" end
    ok, valid = pcall(function() return value:GetFullName() end)
    if ok then return valid end
    return tostring(value)
end

local function safe_object_address(value)
    value = unwrap(value)
    if not is_valid_object(value) then return nil end
    local ok, address = pcall(function() return value:GetAddress() end)
    if not ok or address == nil then return nil end
    return tostring(address)
end

local function safe_property(value, property_name)
    value = unwrap(value)
    if value == nil then return nil end
    local ok, result = pcall(function() return value[property_name] end)
    if ok then return result end
    return nil
end

local function short_text(text, limit)
    text = tostring(text or "")
    if #text > limit then
        return string.sub(text, 1, limit) .. "..."
    end
    return text
end

-- ----------------------------------------------------------------------------
-- Deferred scheduler: keeps a strong Lua reference to every pending callback
-- until UE4SS has entered it (this Palworld build can collect an otherwise
-- unreferenced closure early).
-- ----------------------------------------------------------------------------
local pending_callbacks = {}
local callback_sequence = 0

local function schedule_delayed(delay_ms, work)
    callback_sequence = callback_sequence + 1
    local callback_id = callback_sequence
    local callback = function()
        pending_callbacks[callback_id] = nil
        local ok, error_value = pcall(work)
        if not ok then
            log("deferred callback error=" .. tostring(error_value))
        end
    end
    pending_callbacks[callback_id] = callback
    local scheduled = false
    if type(ExecuteInGameThreadWithDelay) == "function" then
        scheduled = pcall(function()
            return ExecuteInGameThreadWithDelay(delay_ms, callback)
        end)
    end
    if not scheduled and type(ExecuteWithDelay) == "function" then
        scheduled = pcall(function()
            return ExecuteWithDelay(delay_ms, callback)
        end)
    end
    if not scheduled then
        pending_callbacks[callback_id] = nil
        return false
    end
    return true
end

-- ----------------------------------------------------------------------------
-- UE4SS helpers (lazy: never break loading if the module is missing)
-- ----------------------------------------------------------------------------
local ue_helpers = nil
local ue_helpers_tried = false
local function get_ue_helpers()
    if ue_helpers ~= nil then return ue_helpers end
    if ue_helpers_tried then return ue_helpers end
    ue_helpers_tried = true
    local ok, module = pcall(function() return require("UEHelpers") end)
    if ok and module ~= nil then
        ue_helpers = module
        return ue_helpers
    end
    if type(UEHelpers) == "table" then
        ue_helpers = UEHelpers
    end
    return ue_helpers
end

local function get_player_controller()
    local helpers = get_ue_helpers()
    if helpers == nil then return nil end
    local ok, pc = pcall(function() return helpers.GetPlayerController() end)
    if not ok then return nil end
    pc = unwrap(pc)
    if is_valid_object(pc) then return pc end
    return nil
end

local function get_world()
    local helpers = get_ue_helpers()
    if helpers == nil then return nil end
    local ok, world = pcall(function() return helpers.GetWorld() end)
    if not ok then return nil end
    world = unwrap(world)
    if is_valid_object(world) then return world end
    return nil
end

local function get_player_pawn()
    local pc = get_player_controller()
    if pc == nil then return nil end
    local pawn = unwrap(safe_property(pc, "Pawn"))
    if is_valid_object(pawn) then return pawn end
    local ok, result = pcall(function() return pc:K2_GetPawn() end)
    if ok then
        result = unwrap(result)
        if is_valid_object(result) then return result end
    end
    return nil
end

local function get_interact_component()
    local pawn = get_player_pawn()
    if pawn == nil then return nil, nil end
    local component = unwrap(safe_property(pawn, "InteractComponent"))
    if is_valid_object(component) then return component, pawn end
    return nil, pawn
end

local function actor_distance_to_pawn(actor, pawn)
    if not is_valid_object(actor) or not is_valid_object(pawn) then return nil end
    local ok1, a = pcall(function() return actor:K2_GetActorLocation() end)
    local ok2, b = pcall(function() return pawn:K2_GetActorLocation() end)
    if not ok1 or not ok2 or a == nil or b == nil then return nil end
    a, b = unwrap(a), unwrap(b)
    local ax, ay, az = tonumber(a.X), tonumber(a.Y), tonumber(a.Z)
    local bx, by, bz = tonumber(b.X), tonumber(b.Y), tonumber(b.Z)
    if ax == nil or ay == nil or az == nil
        or bx == nil or by == nil or bz == nil then
        return nil
    end
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- ----------------------------------------------------------------------------
-- Property readers
-- ----------------------------------------------------------------------------
local function read_number(object, property_name, getter_name)
    local number = nil
    local raw = safe_property(object, property_name)
    if raw ~= nil then
        local unwrapped = unwrap_live_param(raw)
        local ok_num, parsed = pcall(tonumber, unwrapped)
        if ok_num and parsed ~= nil then
            number = parsed
        else
            local ok_str, text = pcall(
                function() return tostring(value_to_string(unwrapped)) end
            )
            if ok_str then
                local ok_parse, parsed2 = pcall(tonumber, text)
                if ok_parse then number = parsed2 end
            end
        end
    end
    if number == nil and type(getter_name) == "string" then
        local ok_getter, result = pcall(function()
            return object[getter_name](object)
        end)
        if ok_getter and result ~= nil then
            number = tonumber(unwrap_live_param(result))
        end
    end
    return number
end

local function read_enum_number(object, property_name, name_table)
    local value = safe_property(object, property_name)
    if value == nil then return nil end
    local unwrapped = unwrap_live_param(value)
    local ok_num, number = pcall(tonumber, unwrapped)
    if ok_num and number ~= nil then return number end
    local text = ""
    local ok_str, converted = pcall(
        function() return tostring(value_to_string(unwrapped)) end
    )
    if ok_str then text = converted end
    text = string.lower(text .. " " .. tostring(unwrapped))
    if text == "" then return nil end
    for _, entry in ipairs(name_table) do
        if string.find(text, entry.pattern, 1, true) ~= nil then
            return entry.value
        end
    end
    return nil
end

local function get_model(actor)
    local model = unwrap(safe_property(actor, "MapObjectModel"))
    if is_valid_object(model) then return model end
    local ok, fallback = pcall(function() return actor:GetModel() end)
    if ok then
        fallback = unwrap(fallback)
        if is_valid_object(fallback) then return fallback end
    end
    return nil
end

local function get_build_process(actor)
    local model = get_model(actor)
    if model == nil then return nil end
    local build_process = unwrap(safe_property(model, "BuildProcess"))
    if is_valid_object(build_process) then return build_process end
    return nil
end

local function get_work_progress(build_process)
    if not is_valid_object(build_process) then return nil end
    local work_progress = unwrap(safe_property(build_process, "BuildWork"))
    if is_valid_object(work_progress) then return work_progress end
    local ok_getter, progress = pcall(function()
        return build_process:GetWorkProgress()
    end)
    if ok_getter then
        progress = unwrap(progress)
        if is_valid_object(progress) then return progress end
    end
    return nil
end

-- ----------------------------------------------------------------------------
-- GUID helpers (FGuid = four uint32 words: A, B, C, D)
-- ----------------------------------------------------------------------------
local function read_guid_words(value)
    value = unwrap(value)
    if value == nil then return nil end
    local ok, a, b, c, d = pcall(function()
        return value.A, value.B, value.C, value.D
    end)
    if not ok or a == nil then return nil end
    a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
    if a == nil or b == nil or c == nil or d == nil then return nil end
    return a, b, c, d
end

local function guid_key_from_words(a, b, c, d)
    return tostring(a) .. "," .. tostring(b) .. "," .. tostring(c) .. "," .. tostring(d)
end

local function guid_words_text(value)
    local a, b, c, d = read_guid_words(value)
    if a == nil then return "<unparsed>" end
    return guid_key_from_words(a, b, c, d)
end

-- ----------------------------------------------------------------------------
-- Authority detection
-- ----------------------------------------------------------------------------
local function world_is_server()
    local world = get_world()
    if world == nil then return nil end
    local ok, utility = pcall(function()
        return StaticFindObject("/Script/Pal.Default__PalUtility")
    end)
    utility = unwrap(utility)
    if not ok or not is_valid_object(utility) then return nil end
    local ok2, result = pcall(function() return utility:IsServer(world) end)
    if not ok2 then return nil end
    result = unwrap(result)
    if type(result) == "boolean" then return result end
    local text = string.lower(value_to_string(result))
    if text == "true" or text == "1" then return true end
    if text == "false" or text == "0" then return false end
    return nil
end

local function actor_has_authority(actor)
    local role = unwrap(safe_property(actor, "Role"))
    if role == nil then return nil end
    local number = tonumber(role)
    if number ~= nil then return number == 3 end
    local text = string.lower(value_to_string(role))
    if string.find(text, "authority", 1, true) ~= nil then return true end
    if string.find(text, "proxy", 1, true) ~= nil then return false end
    return nil
end

local function resolve_authority(actor)
    local authority, used = world_is_server(), "world"
    if authority == nil then
        authority, used = actor_has_authority(actor), "actor-role"
    end
    if authority == nil then
        return true, "unknown-default"
    end
    return authority, used
end

-- ----------------------------------------------------------------------------
-- Terminal identification (cheap name check first, id text as fallback)
-- ----------------------------------------------------------------------------
local function add_id_candidate(parts, value)
    if value == nil then return end
    local raw = tostring(value)
    if raw ~= "" then parts[#parts + 1] = raw end
    local ok_text, text = pcall(function() return value:ToString() end)
    if ok_text and text ~= nil then
        parts[#parts + 1] = tostring(text)
    end
    local unwrapped = unwrap(value)
    if unwrapped ~= nil and unwrapped ~= value then
        parts[#parts + 1] = tostring(unwrapped)
    end
    local converted = value_to_string(value)
    if converted ~= nil then
        local converted_text = tostring(converted)
        if converted_text ~= "" then parts[#parts + 1] = converted_text end
    end
end

local function read_build_id_text(actor)
    local parts = {}
    add_id_candidate(parts, safe_property(actor, "BuildObjectId"))
    local ok_direct, direct = pcall(function() return actor.BuildObjectId end)
    if ok_direct then add_id_candidate(parts, direct) end
    local model = get_model(actor)
    if model ~= nil then
        add_id_candidate(parts, safe_property(model, "BuildObjectId"))
    end
    return table.concat(parts, " ")
end

local function name_is_terminal(actor)
    -- One FFI call in the common case (raw UObject): GetFullName().
    local full = nil
    local ok, result = pcall(function() return actor:GetFullName() end)
    if ok and type(result) == "string" then
        full = result
    else
        full = object_name(actor)
    end
    if full == nil then return false end
    local low = string.lower(tostring(full))
    return string.find(low, TERMINAL_ACTOR_NAME_PATTERN, 1, true) ~= nil
end

local function id_text_is_terminal(text)
    if text == nil then return false end
    local low = string.lower(text)
    return string.find(low, TERMINAL_BUILD_ID_PATTERN, 1, true) ~= nil
end

local function is_terminal_actor(actor)
    -- [v1.12.4] Name check ONLY. Never probe BuildObjectId / MapObjectModel via
    -- property reflection (GetPropertyValue) on arbitrary PalBuildObject objects
    -- (blueprint previews / incomplete natives caused a native access violation).
    return name_is_terminal(actor)
end

local function is_level_palbox_instance(actor, full_name_out)
    -- Direct IsValid()/GetFullName() method calls on the raw object: NO unwrap()
    -- (avoiding value["get"] __index lookup) and NO property reflection on candidates.
    if actor == nil then return false end
    local ok_valid, valid = pcall(function() return actor:IsValid() end)
    if not ok_valid or valid ~= true then return false end
    local ok, full = pcall(function() return actor:GetFullName() end)
    if not ok or type(full) ~= "string" then return false end
    local low = string.lower(full)
    if string.sub(low, 1, 9) == "default__" then return false end
    if string.find(low, "palbox", 1, true) == nil then return false end
    if string.find(low, "persistentlevel", 1, true) == nil then return false end
    if full_name_out then full_name_out[1] = full end
    return true
end


-- [v1.12.10] Pure object path string (same format SBB get_asset_path uses for
-- StaticFindObject handle resolution). Never caches a UObject across callbacks.
local function get_object_path_string(value)
    if value == nil then return nil end
    local ok_full, full = pcall(function() return value:GetFullName() end)
    if not ok_full or type(full) ~= "string" or full == "" then return nil end
    local path = string.match(full, "^%S+%s+(.+)$") or full
    if string.sub(path, 1, 1) ~= "/" then return nil end
    return path
end

-- Resolve by path via engine StaticFindObject (hash/object lookup, no GUObjectArray
-- scan) and verify identity by GetAddress(). Fresh same-stack handle only.
local function find_live_by_path_and_address(path, expected_address)
    if type(path) ~= "string" or path == "" or type(StaticFindObject) ~= "function" then
        return nil
    end
    local ok, raw = pcall(StaticFindObject, path)
    if not ok or raw == nil then return nil end
    local obj = raw
    if not is_valid_object(obj) then obj = unwrap_live_param(raw) end
    if not is_valid_object(obj) then return nil end
    if expected_address ~= nil and safe_object_address(obj) ~= expected_address then
        return nil
    end
    return obj
end

-- [v1.12.6] Resolve a currently-live PalBox terminal by its string address from
-- a fresh FindAllOf snapshot. Returned UObject is for THIS synchronous call only.
local function find_live_terminal_by_address(address)
    if type(address) ~= "string" or address == "" then return nil end
    if type(FindAllOf) ~= "function" then return nil end
    local ok, list = pcall(function() return FindAllOf("BP_BuildObject_PalBoxV2_C") end)
    if not ok or type(list) ~= "table" then return nil end
    for _, actor in pairs(list) do
        if is_level_palbox_instance(actor) then
            local a = safe_object_address(actor)
            if a ~= nil and a == address then return actor end
        end
    end
    return nil
end

-- [v1.12.0] Only terminal ghosts explicitly claimed by SBB blueprint placement
-- (via SBB_BuildSessionObserveBuildActor) are admitted into this whitelist.
-- [v1.12.6] Pure address-string -> true set ONLY. Never store a UObject userdata
-- across callbacks (its C++ object may be destroyed and memory reused later).
local sbb_terminal_ghosts = {}
local schedule_sbb_resume = nil -- assigned after begin_tracking; stores only address strings
local sbb_hook_registered = false
local sbb_hook_retry_scheduled = false
local sbb_claim_count = 0

local function is_sbb_terminal_ghost(actor)
    actor = unwrap(actor)
    if not is_valid_object(actor) then return false end
    if not is_terminal_actor(actor) then return false end
    local address = tostring(safe_object_address(actor) or "")
    if address == "" then return false end
    return sbb_terminal_ghosts[address] ~= nil
end

-- [v1.12.2] Central gate: SBB-claimed terminals always allowed; manual terminals
-- also allowed when enabled in Mod Options Framework (live Apply).
local function is_terminal_build_allowed(actor)
    actor = unwrap(actor)
    if not is_valid_object(actor) then return false end
    if not is_terminal_actor(actor) then return false end
    if mof_settings.manual_terminal_enabled then return true end
    return is_sbb_terminal_ghost(actor)
end

-- Active client tracker control handles so MOF Apply (manual OFF) can stop
-- an in-progress manual build immediately without waiting for the next tick.
local active_client_controls = {}
local mof_manual_side_effect_pending = false

-- ----------------------------------------------------------------------------
-- Shared state
-- ----------------------------------------------------------------------------
local inflight = {}
local active_claims = 0  -- [v1.9.1] # trackers that have issued at least one trigger
local completed_actors = {}
-- [v1.9.2] Ghosts we gave up on (server refused / no progress / dismantled):
-- the delayed sweeps (2 s / 6 s / 15 s) must not pick them up again and swing
-- the hammer three more times each.  Cleared when entering a world.
local abandoned_actors = {}
local notify_seen = 0
local last_work_reply = nil
local work_reply_count = 0

-- ----------------------------------------------------------------------------
-- Authority path (single-player / listen-server host): legacy v1.0 completion
-- ----------------------------------------------------------------------------
local function top_up_work_amount(work_progress, required)
    local ok_direct = pcall(function()
        work_progress.CurrentWorkAmount = required
    end)
    if ok_direct then return true end
    local ok_setter = pcall(function()
        work_progress:SetPropertyValue("CurrentWorkAmount", required)
    end)
    return ok_setter
end

local function try_complete(actor, source, attempt)
    actor = unwrap(actor)
    if not is_valid_object(actor) then return true end
    local address = tostring(safe_object_address(actor) or "")
    if address ~= "" and completed_actors[address] then return true end
    if not is_terminal_build_allowed(actor) then return true end

    local actor_state = read_enum_number(
        actor, "CurrentState", ACTOR_STATE_NAMES
    )
    if actor_state == ACTOR_STATE_AVAILABLE then
        if address ~= "" then completed_actors[address] = true end
        dlog("terminal already solid, nothing to do actor="
            .. object_name(actor))
        return true
    end

    local model = get_model(actor)
    if model == nil then return false end

    local build_process = unwrap(safe_property(model, "BuildProcess"))
    if not is_valid_object(build_process) then return false end

    local process_state = read_enum_number(
        build_process, "State", PROCESS_STATE_NAMES
    )
    if process_state == nil then
        local ok_done, done = pcall(function()
            return build_process:IsCompleted()
        end)
        if ok_done and done == true then
            process_state = PROCESS_STATE_COMPLETED
        end
    end

    if process_state == PROCESS_STATE_COMPLETED then
        -- Build process finished but the actor has not flipped to Available
        -- yet: nudge the state sync occasionally.
        if attempt % FINISH_CALL_INTERVAL == 0 then
            local ok, err = pcall(function()
                actor:OnFinishBuildWork_ServerInternal(build_process)
            end)
            local new_actor_state = read_enum_number(
                actor, "CurrentState", ACTOR_STATE_NAMES
            )
            dlog("process already completed, state sync actor="
                .. object_name(actor) .. " ok=" .. tostring(ok)
                .. " error=" .. tostring(err)
                .. " actorState=" .. tostring(new_actor_state))
            if new_actor_state == ACTOR_STATE_AVAILABLE then
                if address ~= "" then completed_actors[address] = true end
                log("finished: terminal is now a solid Available building actor="
                    .. object_name(actor))
                return true
            end
        end
        return actor_state == ACTOR_STATE_AVAILABLE
    end

    local work_progress = get_work_progress(build_process)
    if not is_valid_object(work_progress) then return false end

    -- Throttle repeated top-up/finish calls (every FINISH_CALL_INTERVAL
    -- attempts) so a ghost that is still initializing is not hammered.
    if attempt > 1 and attempt % FINISH_CALL_INTERVAL ~= 1 then
        return false
    end

    local required = read_number(
        work_progress, "RequiredWorkAmount", "GetRequiredWorkAmount"
    )
    local current = read_number(
        work_progress, "CurrentWorkAmount", "GetCurrentWorkAmount"
    )
    dlog(string.format(
        "attempt=%d source=%s actorState=%s processState=%s req=%s cur=%s",
        attempt, tostring(source), tostring(actor_state),
        tostring(process_state), tostring(required), tostring(current)
    ))

    local top_up_ok = true
    if required ~= nil and (current == nil or current < required) then
        top_up_ok = top_up_work_amount(work_progress, required)
    end

    local ok, err = pcall(function()
        build_process:OnFinishWorkInServer(work_progress)
    end)
    dlog("OnFinishWorkInServer ok=" .. tostring(ok)
        .. " error=" .. tostring(err)
        .. " topUp=" .. tostring(top_up_ok))
    if not ok then
        local fallback_ok, fallback_err = pcall(function()
            actor:OnFinishBuildWork_ServerInternal(build_process)
        end)
        log("fallback OnFinishBuildWork_ServerInternal ok="
            .. tostring(fallback_ok)
            .. " error=" .. tostring(fallback_err))
        if not fallback_ok then return false end
    end

    local new_process_state = read_enum_number(
        build_process, "State", PROCESS_STATE_NAMES
    )
    local new_actor_state = read_enum_number(
        actor, "CurrentState", ACTOR_STATE_NAMES
    )
    dlog(string.format(
        "result attempt=%d processState=%s actorState=%s",
        attempt, tostring(new_process_state), tostring(new_actor_state)
    ))
    if new_actor_state == ACTOR_STATE_AVAILABLE then
        pcall(function() actor:OnRep_CurrentState() end)
        if address ~= "" then completed_actors[address] = true end
        log("finished: terminal is now a solid Available building actor="
            .. object_name(actor))
        return true
    end
    return false
end

-- ----------------------------------------------------------------------------
-- Remote-client path (dedicated server / non-host player):
-- drive the game's own "hold F on the ghost" interaction
--
--   follow : the default (v1.9.0, any distance). The ghost's interact capsule
--            (an invisible overlap volume the stock client uses to pick "what
--            is the F target" AND for the interaction reach check) is moved
--            onto the local player for the duration of the build and kept
--            glued there. Before every StartTriggerInteract the ghost capsule
--            is also written into TargetInteractiveObject, so neither distance
--            nor facing matters. The capsule is restored to its original
--            place when the build completes (or the tracking stops).
--   direct : fallback only, used when the capsule cannot be moved. Writes the
--            target pointer and calls StartTriggerInteract with the capsule
--            left where it is (works only when the player is in reach).
--
-- Whatever the strategy, the work is performed by the SERVER at the stock
-- player work rate through the stock RequestStartPlayerWork_ToServer reply
-- flow; nothing is faked or written locally.
-- ----------------------------------------------------------------------------
local function is_character_interacting(interact_component)
    if not is_valid_object(interact_component) then return false end
    local ok, result = pcall(function()
        return interact_component:IsInteracting()
    end)
    if not ok then return false end
    return unwrap_live_param(result) == true
end

-- Read-only EPalActionType query: returns numeric action type and current action
-- label (for transition logging / yielding to non-build actions).
local function read_player_action_type(pawn)
    pawn = unwrap(pawn)
    if pawn == nil or not is_valid_object(pawn) then return nil, nil end
    local ac = unwrap(safe_property(pawn, "ActionComponent"))
    if ac == nil or not is_valid_object(ac) then
        local ok_ac, got_ac = pcall(function() return pawn:GetActionComponent() end)
        if ok_ac then ac = unwrap(got_ac) end
    end
    if ac == nil or not is_valid_object(ac) then return nil, nil end
    local label = nil
    local ok_c, cur = pcall(function() return ac:GetCurrentAction() end)
    local cur_obj = (ok_c and cur ~= nil) and unwrap_live_param(cur) or nil
    if cur_obj ~= nil and is_valid_object(cur_obj) then
        local ok_cn, cn = pcall(function() return object_name(cur_obj) end)
        if ok_cn and cn ~= nil then label = tostring(cn) end
    end
    local ok_t, at = pcall(function() return ac:GetCurrentActionType(false) end)
    if not ok_t or at == nil then return nil, label end
    local ok_n, n = pcall(tonumber, unwrap_live_param(at))
    if not ok_n or n == nil then return nil, label end
    return math.floor(n), label
end

-- [v1.12.1] Read queued action type but ONLY surface SpawnOtomoPal (65) /
-- ReturnOtomoPal (68). Checking only 65/68 avoids the v1.11.1 false-positive
-- where a stale queue entry (e.g. 106 GetOff_HorseRide) blocked building.
local function read_player_queued_otomo_type(pawn)
    pawn = unwrap(pawn)
    if pawn == nil or not is_valid_object(pawn) then return nil end
    local ac = unwrap(safe_property(pawn, "ActionComponent"))
    if ac == nil or not is_valid_object(ac) then
        local ok_ac, got_ac = pcall(function() return pawn:GetActionComponent() end)
        if ok_ac then ac = unwrap(got_ac) end
    end
    if ac == nil or not is_valid_object(ac) then return nil end
    local ok_t, at = pcall(function() return ac:GetCurrentActionType(true) end)
    if not ok_t or at == nil then return nil end
    local ok_n, n = pcall(tonumber, unwrap_live_param(at))
    if not ok_n or n == nil then return nil end
    n = math.floor(n)
    if n == ACTION_TYPE_SPAWN_OTOMO or n == ACTION_TYPE_RETURN_OTOMO then
        return n
    end
    return nil
end

local function mark_otomo_yield(source)
    otomo_yield_until_clock = os.clock() + OTOMO_YIELD_SECONDS
    -- [v1.12.8] Never keep SBB blueprint terminals on the abandon blacklist; a summon
    -- or external action interrupt must never permanently block their rebuild.
    for address in pairs(sbb_terminal_ghosts) do
        if abandoned_actors[address] then
            abandoned_actors[address] = nil
            log("cleared stale abandon mark for SBB terminal address=" .. tostring(address))
        end
    end
    if schedule_sbb_resume ~= nil then
        local yield_ms = math.floor(OTOMO_YIELD_SECONDS * 1000)
        local delay_ms = yield_ms + math.max(1000, get_external_resume_delay_ms())
        for address in pairs(sbb_terminal_ghosts) do
            if not completed_actors[address] and not inflight[address] then
                schedule_sbb_resume(address, "otomo-yield-end", delay_ms)
            end
        end
    end
    otomo_yield_log_count = otomo_yield_log_count + 1
    if otomo_yield_log_count <= 40 then
        log(string.format(
            "otomo summon/return yield window armed (%.1f s) by %s",
            OTOMO_YIELD_SECONDS, tostring(source)
        ))
    end
end

local function is_otomo_yield_active()
    return os.clock() < otomo_yield_until_clock
end

local function read_vector3(value)
    value = unwrap(value)
    if value == nil then return nil end
    local x, y, z = tonumber(value.X), tonumber(value.Y), tonumber(value.Z)
    if x == nil or y == nil or z == nil then return nil end
    return x, y, z
end

local function get_actor_location(actor)
    if not is_valid_object(actor) then return nil end
    local ok, value = pcall(function() return actor:K2_GetActorLocation() end)
    if not ok or value == nil then return nil end
    return read_vector3(value)
end

local function get_component_location(component)
    if not is_valid_object(component) then return nil end
    local ok, value = pcall(function() return component:K2_GetComponentLocation() end)
    if not ok or value == nil then return nil end
    return read_vector3(value)
end

local function move_component_to(component, x, y, z)
    if not is_valid_object(component) then return false, "invalid component" end
    local location = { X = x, Y = y, Z = z }
    local variants = {
        { name = "K2_SetWorldLocation({},teleport)", fn = function()
            component:K2_SetWorldLocation(location, false, {}, true)
        end },
        { name = "K2_SetWorldLocation({})", fn = function()
            component:K2_SetWorldLocation(location, false, {})
        end },
        { name = "SetWorldLocation({},teleport)", fn = function()
            component:SetWorldLocation(location, false, {}, true)
        end },
        { name = "K2_SetRelativeLocation({},teleport)", fn = function()
            component:K2_SetRelativeLocation(location, false, {}, true)
        end },
    }
    local errors = {}
    for _, variant in ipairs(variants) do
        local ok, err = pcall(variant.fn)
        if ok then
            local cx, cy, cz = get_component_location(component)
            if cx ~= nil and math.abs(cx - x) < 80 and math.abs(cy - y) < 80
                and math.abs(cz - z) < 80 then
                return true, variant.name
            end
            errors[#errors + 1] = string.format(
                "%s: called but at (%.0f,%.0f,%.0f)", variant.name,
                cx or -9999, cy or -9999, cz or -9999)
        else
            errors[#errors + 1] = variant.name .. ": " .. tostring(err)
        end
    end
    return false, table.concat(errors, " | ")
end

local capsule_hijack_owner = nil
local INTERACT_CAPSULE_CLASSES = {
    "BP_InteractableCapsule_C",
    "PalInteractiveObjectCapsuleComponent",
}

-- [v1.12.6] Fresh FindAllOf scan by component address (no cross-tick UObject cache).
local function find_live_capsule_by_address(capsule_address)
    if type(capsule_address) ~= "string" or capsule_address == "" then return nil end
    if type(FindAllOf) ~= "function" then return nil end
    for _, class_name in ipairs(INTERACT_CAPSULE_CLASSES) do
        local ok, list = pcall(function() return FindAllOf(class_name) end)
        if ok and type(list) == "table" then
            for _, c in pairs(list) do
                if is_valid_object(c) then
                    local a = safe_object_address(c)
                    if a ~= nil and a == capsule_address then return c end
                end
            end
        end
    end
    return nil
end

local function find_interact_capsule(actor, address)
    if type(FindAllOf) ~= "function" or actor == nil then return nil end
    local actor_name = nil
    local ok_name, raw_name = pcall(function() return actor:GetName() end)
    if ok_name and type(raw_name) == "string" and raw_name ~= "" then
        actor_name = raw_name
    else
        local full = tostring(object_name(actor))
        actor_name = string.match(full, "([^%./%s]+)$") or full
    end
    if actor_name == nil or actor_name == "" then return nil end
    for _, class_name in ipairs(INTERACT_CAPSULE_CLASSES) do
        local ok, list = pcall(function() return FindAllOf(class_name) end)
        if ok and type(list) == "table" then
            for _, capsule in pairs(list) do
                if is_valid_object(capsule) then
                    local ok_full, full = pcall(function() return capsule:GetFullName() end)
                    if ok_full and type(full) == "string"
                        and string.find(full, actor_name .. ".", 1, true) ~= nil then
                        return capsule
                    end
                end
            end
        end
    end
    return nil
end

-- Read the object currently stored in UPalInteractComponent.TargetInteractiveObject.
-- The property is a TScriptInterface (FInterfaceProperty): UE4SS returns the
-- ObjectPointer as a UObject userdata (or an invalid wrapper when it is null).
-- A struct-style wrapper (if the property ever shows up as a struct with an
-- ObjectPointer field) is handled as well.
local function read_target_object(component)
    if not is_valid_object(component) then return nil end
    local ok, raw = pcall(function() return component.TargetInteractiveObject end)
    if not ok or raw == nil then return nil end
    local ok_field, field = pcall(function() return raw.ObjectPointer end)
    if ok_field and field ~= nil and is_valid_object(field) then
        return unwrap(field)
    end
    local obj = unwrap(raw)
    if obj ~= nil and is_valid_object(obj) then return obj end
    return nil
end

local function target_pointer_text(component)
    if not is_valid_object(component) then return "<no-component>" end
    local target = read_target_object(component)
    if target == nil then return "<none>" end
    return object_name(target)
end

local function trigger_client_work()
    local component = get_interact_component()
    if component == nil then
        return false, "pawn / InteractComponent unavailable"
    end
    local ok, err = pcall(function()
        component:StartTriggerInteract(INTERACT_ACTION_INTERACT1, false, false)
    end)
    if not ok then
        return false, "StartTriggerInteract failed: " .. tostring(err)
    end
    return true, "StartTriggerInteract called"
end

-- ----------------------------------------------------------------------------
-- v1.8.0 direct target-pointer helpers
--
-- The stock interaction code only fills TargetInteractiveObject with the ghost
-- while the local character/camera faces the ghost's real position.  These
-- helpers write that property directly right before StartTriggerInteract:
-- TargetInteractiveObject is a TScriptInterface<IPalInteractiveObjectComponentInterface>
-- (reflected as an FInterfaceProperty = FScriptInterface { ObjectPointer,
-- InterfacePointer }).  ImportText is the engine's own property text importer:
-- it resolves the object path and calls UObject::GetInterfaceAddress, so both
-- the object pointer and the native interface pointer (interface sub-object
-- offset inside the capsule component) are filled exactly as the stock
-- selector would fill them.  The camera / pawn rotation is never touched.
-- ----------------------------------------------------------------------------
-- [v1.12.6] FProperty handles are resolved fresh on each write (no cross-call cache).

local function find_target_property(component, property_name)
    if not is_valid_object(component) then return nil end
    local ok, prop = pcall(function()
        local reflection = component:Reflection()
        if reflection == nil then return nil end
        return reflection:GetProperty(property_name)
    end)
    if ok and prop ~= nil then
        local ok_valid, valid = pcall(function() return prop:IsValid() end)
        if not ok_valid or valid == true then return prop end
    end
    -- Fallback: walk the class property list.
    local found = nil
    pcall(function()
        local class = component:GetClass()
        class:ForEachProperty(function(candidate)
            local ok_name, fname = pcall(function() return candidate:GetFName() end)
            if ok_name and fname ~= nil then
                local ok_txt, txt = pcall(function() return fname:ToString() end)
                local name = ok_txt and tostring(txt) or tostring(fname)
                if name == property_name then
                    found = candidate
                    return true
                end
            end
            return false
        end)
    end)
    return found
end

local function object_text_candidates(obj)
    local candidates, seen = {}, {}
    local function add(text)
        if text ~= nil and text ~= "" and not seen[text] then
            seen[text] = true
            candidates[#candidates + 1] = text
        end
    end
    local ok_full, full = pcall(function() return obj:GetFullName() end)
    if ok_full and full ~= nil then
        local text = tostring(full)
        local class_name, path_name = string.match(text, "^(%S+)%s+(.+)$")
        if class_name ~= nil and path_name ~= nil then
            add(class_name .. "'" .. path_name .. "'")
            add('"' .. path_name .. '"')
            add(path_name)
        end
        add(text)
    end
    return candidates
end

-- Write the ghost capsule into component.TargetInteractiveObject through the
-- engine's own FInterfaceProperty::ImportText and verify by reading it back.
-- Returns ok, detail.
local function write_target_object(component, capsule)
    if not is_valid_object(component) or not is_valid_object(capsule) then
        return false, "invalid component/capsule"
    end
    local prop = find_target_property(component, "TargetInteractiveObject")
    if prop == nil then
        return false, "TargetInteractiveObject property not found"
    end
    local ok_data, data = pcall(function() return prop:ContainerPtrToValuePtr(component, 0) end)
    if not ok_data or data == nil then
        return false, "ContainerPtrToValuePtr failed: " .. tostring(data)
    end
    local capsule_addr = safe_object_address(capsule)
    local errors = {}
    for _, text in ipairs(object_text_candidates(capsule)) do
        local ok_import, err = pcall(function()
            prop:ImportText(text, data, 0, component)
        end)
        if ok_import then
            local now = read_target_object(component)
            if now ~= nil and safe_object_address(now) == capsule_addr then
                return true, "ImportText(" .. text .. ")"
            end
            errors[#errors + 1] = "ImportText(" .. text .. ") -> target="
                .. target_pointer_text(component)
        else
            errors[#errors + 1] = "ImportText(" .. text .. ") err=" .. tostring(err)
        end
    end
    return false, table.concat(errors, " | ")
end

local function read_member_number(object, names)
    if not is_valid_object(object) then return nil end
    for _, name in ipairs(names) do
        local raw = safe_property(object, name)
        if raw ~= nil then
            local ok, number = pcall(tonumber, unwrap(raw))
            if ok and number ~= nil then return number end
        end
    end
    return nil
end

local function describe_workers(work_progress)
    if not is_valid_object(work_progress) then return "<no-work>" end
    local raw = safe_property(work_progress, "WorkingPlayerUIds")
    if raw == nil then return "<nil>" end
    local parts = {}
    local ok1, n1 = pcall(function() return #raw end)
    parts[#parts + 1] = "len=" .. (ok1 and tostring(n1) or "err")
    local ok2, n2 = pcall(function() return raw:Num() end)
    parts[#parts + 1] = "Num=" .. (ok2 and tostring(n2) or "err")
    local ok3, n3 = pcall(function() return raw:GetArrayNum() end)
    parts[#parts + 1] = "GetArrayNum=" .. (ok3 and tostring(n3) or "err")
    return table.concat(parts, "/")
end

local function read_player_craft_speed(pawn)
    if not is_valid_object(pawn) then return nil end
    local params = unwrap(safe_property(pawn, "CharacterParameterComponent"))
    if not is_valid_object(params) then return nil end
    local ok, value = pcall(function() return params:GetCraftSpeed() end)
    if ok and value ~= nil then return tonumber(unwrap(value)) end
    return nil
end

local function read_work_guid_text(work_progress)
    if not is_valid_object(work_progress) then return "<no-work>" end
    local ok, value = pcall(function() return work_progress:GetId() end)
    if not ok or value == nil then return "<no-id>" end
    return guid_words_text(value)
end

-- ----------------------------------------------------------------------------
-- [v1.9.3] Frozen-replication recovery helpers
-- ----------------------------------------------------------------------------
-- Delay (ms after the FIRST accepted reply) before the first completion probe:
-- the server needs about RequiredWorkAmount / work-speed seconds to finish, and
-- we only want to ask again once it should be done.  Later probes use a fixed gap.
local function probe_gap_ms(probe_count, required, craft)
    if probe_count >= 1 then return CLIENT_PROBE_GAP_MS end
    if required ~= nil and craft ~= nil and craft > 0 then
        local gap = required / craft * 1000 * CLIENT_PROBE_RATIO + CLIENT_PROBE_PAD_MS
        if gap < CLIENT_PROBE_MIN_MS then gap = CLIENT_PROBE_MIN_MS end
        if gap > CLIENT_PROBE_MAX_MS then gap = CLIENT_PROBE_MAX_MS end
        return gap
    end
    return CLIENT_PROBE_GAP_MS
end

-- Apply the server's final "build finished" values to the local ghost and let
-- the game's own RepNotify handlers run the native completion path.
-- Returns ok, detail.
local function reconcile_client_completion(actor, tag)
    actor = unwrap(actor)
    if not is_valid_object(actor) then return false, "actor invalid" end
    local state_before = read_enum_number(actor, "CurrentState", ACTOR_STATE_NAMES)
    if state_before == ACTOR_STATE_AVAILABLE then
        return true, "already Available"
    end
    local build_process = get_build_process(actor)
    if not is_valid_object(build_process) then
        return false, "no build process"
    end
    local work_progress = get_work_progress(build_process)
    if is_valid_object(work_progress) then
        local required = read_number(
            work_progress, "RequiredWorkAmount", "GetRequiredWorkAmount"
        )
        if required ~= nil then
            pcall(function() work_progress.CurrentWorkAmount = required end)
        end
        pcall(function() work_progress.bInProgress = false end)
    end
    pcall(function() build_process.State = PROCESS_STATE_COMPLETED end)
    pcall(function() build_process:OnRep_StateChanged() end)
    if is_valid_object(work_progress) then
        pcall(function() work_progress:OnRep_CurrentWorkAmount() end)
        pcall(function() work_progress:OnRep_InProgress() end)
    end
    pcall(function() actor.BuildProgressVisualRate = 1.0 end)
    pcall(function() actor:OnRep_BuildProgressVisualRate() end)
    pcall(function() actor.CurrentState = ACTOR_STATE_AVAILABLE end)
    local ok_rep, err_rep = pcall(function() actor:OnRep_CurrentState() end)
    local after = read_enum_number(actor, "CurrentState", ACTOR_STATE_NAMES)
    if after == ACTOR_STATE_AVAILABLE then
        return true, string.format("state %s -> %s (%s, onRep ok=%s)",
            tostring(state_before), tostring(after), tostring(tag), tostring(ok_rep))
    end
    return false, string.format("state stayed %s after reconcile (%s, onRep ok=%s err=%s)",
        tostring(after), tostring(tag), tostring(ok_rep), tostring(err_rep))
end


-- [v1.12.10] Track ONLY genuine modal container / inventory / PalBox / menu root
-- windows (chest, storage, inventory, PalBox management, ESC, settings, MOF).
-- Build-mode placement HUD widgets and SBB library panels are NEVER captured.
-- Across callbacks ONLY pure address -> label strings are stored. Live presence
-- and IsInViewport() are verified by ONE shared throttled FindAllOf snapshot
-- (<=4 Hz and ONLY while a whitelisted modal is open; 0 Hz otherwise), plus
-- immediate removal on native Close / OnPostClose. Never blocks on unresolved
-- ghosts and never touches cross-callback UObject userdata.
local has_blocking_ui_open = nil
local register_ui_stack_observer = nil
local remove_open_ui_hook = nil
local clear_open_ui_hook = nil
do
    local open_modal_uis = {}
    local last_reconcile_clock = -100.0
    local reconcile_dirty = false
    local ui_cache = { blocking = false, label = "" }
    local ui_notify_registered = false
    local ui_close_native_registered = false
    local UI_STACK_CLASS = "/Script/Pal.PalUserWidgetStackableUI"
    local UI_POST_CLOSE_FUNC = UI_STACK_CLASS .. ":OnPostClose"
    local RECONCILE_INTERVAL_S = 0.25

    local MODAL_PREFIXES = {
        "wbp_ingamemenu_chest",
        "wbp_common_inventory",
        "wbp_ingamemenu_palbox",
        "wbp_palstoragemenu",
        "wbp_menuesc",
        "wbp_optionsettings",
        "wbp_option_modmenu",
    }
    local MODAL_EXACT_NAMES = {
        ["wbp_itemchest_c"] = true,
        ["wbp_inventoryequipment_fordisplay_c"] = true,
        ["wbp_globalpalstorage_fordisplay_c"] = true,
        ["wbp_dimensionpalstorage_fordisplay_c"] = true,
    }

    local function short_widget_label(full_name)
        return string.match(tostring(full_name or ""), "^([^%s]+)") or tostring(full_name or "")
    end

    local function is_whitelisted_modal_widget(full_name)
        local label = string.lower(short_widget_label(full_name))
        if MODAL_EXACT_NAMES[label] then return true end
        for _, p in ipairs(MODAL_PREFIXES) do
            if string.sub(label, 1, #p) == p then return true end
        end
        return false
    end

    local function widget_is_in_viewport(w)
        local ok_v, in_vp = pcall(function() return w:IsInViewport() end)
        if ok_v then return in_vp == true end
        local ok_s, vis = pcall(function() return w:IsVisible() end)
        return (ok_s and vis == true)
    end

    local function remember_widget(widget_obj)
        if widget_obj == nil then return end
        local ok_valid, valid = pcall(function() return widget_obj:IsValid() end)
        if not ok_valid or valid ~= true then
            widget_obj = unwrap_live_param(widget_obj)
        end
        if widget_obj == nil then return end
        local ok_v2, valid2 = pcall(function() return widget_obj:IsValid() end)
        if not ok_v2 or valid2 ~= true then return end
        local ok_full, full = pcall(function() return widget_obj:GetFullName() end)
        if not ok_full or type(full) ~= "string" or full == "" then return end
        local low = string.lower(full)
        if string.sub(low, 1, 9) == "default__" then return end
        if not is_whitelisted_modal_widget(full) then return end
        local address = safe_object_address(widget_obj)
        if address == nil or address == "" then return end
        if open_modal_uis[address] == nil then
            open_modal_uis[address] = { label = short_widget_label(full) }
            reconcile_dirty = true
            ui_cache.blocking = false
            ui_cache.label = ""
        end
    end

    local function remove_widget(context)
        if context == nil then return end
        local obj = unwrap_live_param(context)
        if obj == nil then obj = context end
        local ok_a, addr = pcall(function() return obj:GetAddress() end)
        if (not ok_a or addr == nil) and obj ~= context then
            ok_a, addr = pcall(function() return context:GetAddress() end)
        end
        if ok_a and addr ~= nil then
            local key = tostring(addr)
            if open_modal_uis[key] ~= nil then
                open_modal_uis[key] = nil
                if next(open_modal_uis) == nil then
                    ui_cache.blocking = false
                    ui_cache.label = ""
                    last_reconcile_clock = os.clock()
                else
                    reconcile_dirty = true
                end
            end
        end
    end
    remove_open_ui_hook = remove_widget

    clear_open_ui_hook = function()
        for k in pairs(open_modal_uis) do open_modal_uis[k] = nil end
        ui_cache.blocking = false
        ui_cache.label = ""
        last_reconcile_clock = os.clock()
        reconcile_dirty = false
    end

    has_blocking_ui_open = function()
        if next(open_modal_uis) == nil then
            ui_cache.blocking = false
            ui_cache.label = ""
            return false, ""
        end
        local now_clock = os.clock()
        if not reconcile_dirty and (now_clock - last_reconcile_clock) < RECONCILE_INTERVAL_S then
            return ui_cache.blocking, ui_cache.label
        end
        last_reconcile_clock = now_clock
        reconcile_dirty = false
        if type(FindAllOf) ~= "function" then return ui_cache.blocking, ui_cache.label end

        local ok_l, list = pcall(FindAllOf, "PalUserWidgetStackableUI")
        if not ok_l or type(list) ~= "table" then
            return ui_cache.blocking, ui_cache.label
        end
        -- Fresh synchronous handles only; never stored beyond this call.
        local live_by_addr = {}
        for _, w in pairs(list) do
            local obj = w
            if not is_valid_object(obj) then obj = unwrap_live_param(w) end
            if is_valid_object(obj) then
                local a = safe_object_address(obj)
                if a ~= nil then live_by_addr[a] = obj end
            end
        end
        local blocking_label = nil
        for addr, entry in pairs(open_modal_uis) do
            local w = live_by_addr[addr]
            if w == nil then
                -- No longer exists among live StackableUI instances: drop cleanly.
                open_modal_uis[addr] = nil
            elseif blocking_label == nil and widget_is_in_viewport(w) then
                blocking_label = entry.label
            end
        end
        ui_cache.blocking = blocking_label ~= nil
        ui_cache.label = blocking_label or ""
        return ui_cache.blocking, ui_cache.label
    end

    register_ui_stack_observer = function()
        if type(NotifyOnNewObject) ~= "function" then return false end
        if not ui_notify_registered then
            local ok = pcall(
                NotifyOnNewObject,
                UI_STACK_CLASS,
                function(context)
                    local ok_cb, err_cb = pcall(remember_widget, context)
                    if not ok_cb then dlog("stackable UI observer error=" .. tostring(err_cb)) end
                end
            )
            if ok then
                ui_notify_registered = true
                log("stackable UI observer registered (/Script/Pal.PalUserWidgetStackableUI) for chest/menu yield")
            else
                schedule_delayed(3000, function()
                    pcall(register_ui_stack_observer)
                end)
            end
        end
        if not ui_close_native_registered and type(RegisterHook) == "function" then
            local ok_c = pcall(
                RegisterHook,
                UI_POST_CLOSE_FUNC,
                function(context) remove_widget(context) end,
                function() end
            )
            if ok_c then ui_close_native_registered = true end
        end
        return ui_notify_registered
    end
end

-- ITB 1.13: hold only the SBB wake timer owned by this session.
local terminal_gate = { generation = 0 }
do
    local gate = terminal_gate
    local pending = {}
    local wake = "SBB_BuildSessionWake"
    local warned = false
    gate.options = {
        {"sbb_sync", true, "SBB 终端同步等待", "Wait for SBB terminal"},
        {"sbb_buffer_ms", 300, "据点同步缓冲（毫秒）", "Base sync buffer (ms)", 0, 3000, 10},
        {"sbb_timeout_s", 30, "队列最长等待（秒）", "Maximum queue wait (s)", 10, 120, 1},
        {"sbb_retry", true, "中断后重新追踪 SBB 终端", "Retry interrupted SBB tracking"},
        {"sbb_notify", true, "显示队列状态提示", "Show queue messages"},
        {"sbb_limit_hint", true, "首次等待时提示待建造上限", "Show queue limit reminder once"},
        {"itb_debug", false, "详细调试日志", "Verbose logging"}
    }
    for _,spec in ipairs(gate.options) do mof_settings[spec[1]] = spec[2] end

    function gate.copy(out, source)
        for _,spec in ipairs(gate.options) do
            local key = spec[1]
            local value = source[key]
            if type(value) == "table" then value = value.live end
            if type(value) == "number" and spec[5] and value == value then
                value = math.min(spec[6], math.max(spec[5], value))
                value = math.floor(value/spec[7]+0.5)*spec[7]
            elseif type(value) ~= "boolean" or spec[5] then
                value = mof_settings[key]
            end
            out[key] = value
        end
        return out
    end

    function gate.diff(a,b)
        for _,spec in ipairs(gate.options) do
            if a[spec[1]] ~= b[spec[1]] then return true end
        end
        return false
    end

    local function notify(message)
        if not mof_settings.sbb_notify then return end
        local ok, err = pcall(function()
            local world = get_ue_helpers().GetWorld()
            local utility = StaticFindObject("/Script/Pal.Default__PalUtility")
            if not is_valid_object(world) or not is_valid_object(utility) then return end
            local manager = unwrap(utility:GetLogManager(world))
            if is_valid_object(manager) then manager:AddLog(1,FText("[ITB] "..message),{}) end
        end)
        if not ok then dlog("TerminalGate message: "..tostring(err)) end
    end

    local function later(ms, fn)
        if type(ExecuteInGameThreadWithDelay) ~= "function" then return false end
        local ok, result = pcall(ExecuteInGameThreadWithDelay, ms, fn)
        return ok and result ~= false
    end

    local function release(g, reason)
        if not g or pending[g.key] ~= g then return end
        local ok, err = pcall(function()
            local session = find_live_by_path_and_address(g.path,g.address)
            if not session then error("session unavailable") end
            local sys = unwrap(get_ue_helpers().GetKismetSystemLibrary())
            sys:K2_UnPauseTimer(session,wake)
            assert(not sys:K2_IsTimerPaused(session,wake),"still paused")
        end)
        if not ok then
            log("TerminalGate release failed "..tostring(err))
            g.retries = g.retries + 1
            if g.retries <= 3 and later(500,function() release(g,reason) end) then return end
            if reason == "timeout" or g.expired then pending[g.key] = nil end
            return
        end
        pending[g.key] = nil
        log("TerminalGate resumed "..reason)
        if reason == "timeout" then
            notify("终端等待超时，已恢复蓝图队列，请检查据点状态。")
        elseif reason == "available" then
            notify("终端已建成，继续提交蓝图。")
        elseif reason ~= "world" then
            notify("终端等待已结束，蓝图队列已恢复。")
        end
    end

    function gate.start(context,key)
        if not mof_settings.sbb_sync or pending[key] then return end
        local session = unwrap_live_param(context)
        local g = {key=key,address=safe_object_address(session),path=get_object_path_string(session),
                   retries=0,buffer=mof_settings.sbb_buffer_ms}
        if not g.address or not g.path or not find_live_by_path_and_address(g.path,g.address) then
            log("TerminalGate skipped: session lookup failed")
            return
        end
        local sys = unwrap(get_ue_helpers().GetKismetSystemLibrary())
        if not sys:K2_IsTimerActive(session,wake) or sys:K2_IsTimerPaused(session,wake) then
            log("TerminalGate skipped: no active wake")
            return
        end
        if not later(mof_settings.sbb_timeout_s*1000,function()
            g.expired = true
            release(g,"timeout")
        end) then
            log("TerminalGate skipped: no game-thread watchdog")
            return
        end
        pending[key] = g
        local ok, err = pcall(function()
            sys:K2_PauseTimer(session,wake)
            assert(sys:K2_IsTimerPaused(session,wake),"pause not confirmed")
        end)
        if not ok then
            log("TerminalGate pause failed "..tostring(err))
            release(g,"rollback")
            return
        end
        log("TerminalGate paused buffer_ms="..g.buffer.." timeout_s="..mof_settings.sbb_timeout_s)
        notify("正在建造终端，蓝图队列已暂停。")
        if not warned and mof_settings.sbb_limit_hint and mof_settings.sbb_notify then
            warned = true
            notify("原版每人最多保留10个待建造框架。大型蓝图请确认服务端已提高上限。")
        end
    end

    function gate.ready(key)
        local g = pending[key]
        if not g or g.ready then return end
        g.ready = true
        if g.buffer == 0 or not later(g.buffer,function() release(g,"available") end) then
            release(g,"available")
        end
    end

    function gate.cancel(key,reason) release(pending[key],reason) end
    function gate.clear(reason)
        for _,g in pairs(pending) do release(g,reason) end
        if reason == "world" then
            pending = {}
            warned = false
            gate.generation = gate.generation+1
        end
    end
end

local function run_client_tracking(is_sbb_origin, address, source, initial_actor_path)
    local tracker_generation = terminal_gate.generation
    active_client_controls[address] = { is_sbb = is_sbb_origin == true, stop = nil }
    local state = {
        stopped = false,
        address = address,
        actor_path = initial_actor_path,
        capsule_path = nil,
        source = source,
        elapsed = 0,
        attempts = 0,
        next_wait_log = 0,
        last_progress_log = nil,
        work_progress_address = nil,
        last_reply_seen = work_reply_count,
        last_reply_result = nil,
        last_reply_elapsed = -1,
        last_cur = nil,
        last_cur_change_elapsed = 0,
        last_trigger_elapsed = -1,
        pending_reply = false,
        reply_ok_for_trigger = false,
        strategy = nil,
        capsule_address = nil,
        capsule_orig = nil,
        capsule_hijacked = false,
        capsule_restored = false,
        capsule_logged = false,
        capsule_gone = false,
        move_failed_logged = false,
        -- [v1.9.2] abort safety valves
        reject_streak = 0,
        ever_progressed = false,
        -- [v1.9.3] frozen-replication recovery
        accepted_once = false,
        first_accept_elapsed = -1,
        probe_count = 0,
        stale_end_step = 0,
        stale_end_at = -10000,
        -- [v1.8.0 direct target pointer]
        target_stock_logged = false,
        target_write_logged = false,
        target_fail_logged = false,
        target_missing_logged = false,
        ui_hold_now = false,
        other_hold_now = false,
        otomo_hold_now = false,
        total_hold_ms = 0,
        last_hold_desc = nil,
    }

    -- [v1.12.6] Resolve capsule from current FindAllOf every time it is needed.
    -- Never reuse a capsule UObject captured on an earlier tick.
    -- [v1.12.10] Hot-path lookup via StaticFindObject(path) + address verify:
    -- no GUObjectArray FindAllOf scans in steady state, no cross-callback UObject
    -- handles cached. Capsule result memoized for THIS tick only so repeated
    -- checks within one step share one fresh resolution. Every logic tick still
    -- executes fully (no skipped-tick timing drift); FindAllOf fallback only runs
    -- on ticks where StaticFindObject did not return the matching live object.
    local tick_capsule_cache = nil
    local tick_capsule_cache_elapsed = -1

    local function resolve_live_actor()
        if state.actor_path ~= nil then
            local by_path = find_live_by_path_and_address(state.actor_path, state.address)
            if by_path ~= nil then return by_path end
        end
        local scanned = find_live_terminal_by_address(state.address)
        if scanned ~= nil then
            state.actor_path = get_object_path_string(scanned) or state.actor_path
            if not state.fallback_scan_logged then
                state.fallback_scan_logged = true
                log("client: StaticFindObject path lookup missed; using fresh FindAllOf fallback for address=" .. tostring(state.address))
            end
        end
        return scanned
    end

    local function resolve_state_capsule()
        if tick_capsule_cache_elapsed == state.elapsed then
            return tick_capsule_cache
        end
        local result = nil
        if state.capsule_path ~= nil and state.capsule_address ~= nil then
            result = find_live_by_path_and_address(state.capsule_path, state.capsule_address)
        end
        if result == nil then
            local found = nil
            if state.capsule_address ~= nil then
                found = find_live_capsule_by_address(state.capsule_address)
            else
                local fresh_actor = resolve_live_actor()
                if fresh_actor ~= nil then
                    found = find_interact_capsule(fresh_actor, state.address)
                end
            end
            if found ~= nil then
                state.capsule_address = safe_object_address(found) or state.capsule_address
                state.capsule_path = get_object_path_string(found) or state.capsule_path
            end
            result = found
        end
        tick_capsule_cache = result
        tick_capsule_cache_elapsed = state.elapsed
        return result
    end

    -- A hijacked capsule whose address no longer appears in live FindAllOf (or
    -- reads (0,0,0)) has been torn down with its ghost.
    local function ghost_capsule_gone()
        local capsule = resolve_state_capsule()
        if capsule == nil then
            return state.capsule_hijacked == true and state.capsule_address ~= nil
        end
        local cx, cy, cz = get_component_location(capsule)
        if cx == nil then return true end
        if math.abs(cx) < 1 and math.abs(cy) < 1 and math.abs(cz) < 1 then return true end
        return false
    end

    local function restore_capsule(tag)
        if not state.capsule_hijacked or state.capsule_restored then return end
        if capsule_hijack_owner == state.address then
            capsule_hijack_owner = nil
        end
        -- [v1.9.2] Ghost dismantled/cancelled: its capsule is already gone,
        -- there is nothing left to move back (and moving a dead component
        -- would only burn three retry rounds).
        if state.capsule_gone or ghost_capsule_gone() then
            state.capsule_hijacked = false
            state.capsule_restored = true
            state.capsule_gone = true
            dlog("remote: capsule restore (" .. tostring(tag)
                .. "): ghost capsule gone (dismantled), nothing to restore")
            return
        end
        local retry_delays = { 250, 700, 1500 }
        local function settle(reason)
            state.capsule_hijacked = false
            state.capsule_restored = true
            log("warn: ghost interact capsule not restored (" .. tostring(tag)
                .. ") " .. tostring(reason) .. "; relog resets it")
        end
        local function attempt(round)
        if tracker_generation ~= terminal_gate.generation then return end
            if state.capsule_restored then return end
            local orig = state.capsule_orig
            if orig == nil then
                settle("no original position")
                return
            end
            local fresh_actor = find_live_terminal_by_address(state.address)
            if fresh_actor == nil then
                -- Ghost actor already gone from live scan: nothing left to move back.
                state.capsule_hijacked = false
                state.capsule_restored = true
                dlog("remote: capsule restore (" .. tostring(tag)
                    .. "): actor gone, nothing to restore")
                return
            end
            local target = resolve_state_capsule()
            local moved, how = false, "no capsule"
            if target ~= nil and is_valid_object(target) then
                local cx, cy, cz = get_component_location(target)
                if cx ~= nil and math.abs(cx - orig[1]) < 80
                    and math.abs(cy - orig[2]) < 80
                    and math.abs(cz - orig[3]) < 80 then
                    moved, how = true, "already at origin"
                else
                    -- Right after completion the capsule may be Static, in
                    -- which case moving it is a silent no-op; make it
                    -- Movable first (best effort).
                    pcall(function() target:SetMobility(2) end)
                    moved, how = move_component_to(target, orig[1], orig[2], orig[3])
                end
            end
            if moved then
                state.capsule_hijacked = false
                state.capsule_restored = true
                dlog(string.format(
                    "remote: ghost interact capsule restored (%s) round=%d via=%s",
                    tostring(tag), round, tostring(how)))
                return
            end
            local delay = retry_delays[round]
            if delay ~= nil then
                schedule_delayed(delay, function() attempt(round + 1) end)
            else
                settle(how)
            end
        end
        attempt(1)
    end

    local claimed = false  -- [v1.9.1] this tracker has issued a trigger

    local function finish(message)
        if state.stopped then return end
        state.stopped = true
        active_client_controls[state.address] = nil
        restore_capsule("finish")
        if claimed then
            claimed = false
            if active_claims > 0 then active_claims = active_claims - 1 end
        end
        inflight[state.address] = nil
        log(message)
    end

    -- [v1.9.2] Stop our own interaction so the character is not left locked
    -- in the hammer swing when tracking gives up (dismantled ghost, server
    -- refusing the request, no progress).  Called before finish().
    local function release_interaction(tag)
        if not claimed then return end
        if state.ui_hold_now or state.other_hold_now or state.otomo_hold_now then
            dlog("client: skip release_interaction during player action/UI hold (" .. tostring(tag) .. ")")
            return
        end
        local component = get_interact_component()
        if component == nil or not is_valid_object(component) then return end
        local ok1, err1 = pcall(function()
            component:EndTriggerInteract(INTERACT_ACTION_INTERACT1)
        end)
        local ok2, err2 = pcall(function() component:TerminateInteract() end)
        local ok3, err3 = pcall(function() component:CancelCurrentInteract() end)
        dlog(string.format(
            "client: released interaction (%s) end=%s/%s term=%s/%s cancel=%s/%s",
            tostring(tag), tostring(ok1), tostring(err1), tostring(ok2),
            tostring(err2), tostring(ok3), tostring(err3)))
    end

    active_client_controls[address].stop = function(tag)
        release_interaction(tag)
        finish("client: tracking stopped immediately (" .. tostring(tag) .. ") address=" .. tostring(state.address))
    end

    local function ensure_ghost_capsule()
        local capsule = resolve_state_capsule()
        if capsule ~= nil and is_valid_object(capsule) then
            state.capsule_address = safe_object_address(capsule) or state.capsule_address
            state.capsule_path = get_object_path_string(capsule) or state.capsule_path
            if state.capsule_orig == nil then
                local ox, oy, oz = get_component_location(capsule)
                if ox ~= nil then state.capsule_orig = { ox, oy, oz } end
            end
            return capsule
        end
        return nil
    end

    -- [v1.8.0] Make sure component.TargetInteractiveObject points at the ghost's
    -- interact capsule right before StartTriggerInteract.  If the stock selector
    -- already picked the ghost (player facing it) nothing is written.
    local function prepare_ghost_target(component)
        if component == nil or not is_valid_object(component) then
            return false, "no-component"
        end
        local capsule = ensure_ghost_capsule()
        if capsule == nil then
            if not state.target_missing_logged then
                state.target_missing_logged = true
                log("target: ghost interact capsule not found, using stock target")
            end
            return false, "no-capsule"
        end
        local capsule_addr = safe_object_address(capsule)
        local current = read_target_object(component)
        if current ~= nil and capsule_addr ~= nil
            and safe_object_address(current) == capsule_addr then
            if not state.target_stock_logged then
                state.target_stock_logged = true
                dlog("target: stock selector already points at ghost capsule "
                    .. object_name(capsule))
            end
            return true, "stock"
        end
        local before_text = target_pointer_text(component)
        local ok, how = write_target_object(component, capsule)
        if ok then
            if not state.target_write_logged then
                state.target_write_logged = true
                log(string.format(
                    "target: wrote TargetInteractiveObject -> ghost capsule via %s (was %s)",
                    tostring(how), tostring(before_text)))
            else
                dlog("target: rewrote TargetInteractiveObject via " .. tostring(how))
            end
            return true, "written", how
        end
        if not state.target_fail_logged then
            state.target_fail_logged = true
            log("target: WRITE FAILED, falling back to stock target: " .. tostring(how))
        end
        return false, "failed", how
    end

    local function current_pawn_location()
        local _, pawn = get_interact_component()
        if pawn == nil then return nil end
        return get_actor_location(pawn)
    end

    local function step()
        if state.stopped or tracker_generation ~= terminal_gate.generation then return end
        if mof_sync_from_event ~= nil then mof_sync_from_event("client.step") end
        if state.stopped then return end
        state.elapsed = state.elapsed + CLIENT_POLL_MS
        local tick_actor = resolve_live_actor()
        if tick_actor == nil then
            terminal_gate.cancel(state.address,"removed")
            finish("client: actor no longer valid, tracking ended address=" .. tostring(state.address))
            return
        end
        if not is_terminal_build_allowed(tick_actor) then
            release_interaction("terminal disabled by MOF")
            finish("client: tracking stopped (terminal disabled by MOF) actor=" .. object_name(tick_actor))
            return
        end

        local actor_state = read_enum_number(tick_actor, "CurrentState", ACTOR_STATE_NAMES)
        if actor_state == ACTOR_STATE_AVAILABLE then
            completed_actors[state.address] = true
            terminal_gate.ready(state.address)
            finish(string.format(
                "client: DONE terminal is solid Available after %.0f ms"
                .. " (attempts=%d strategy=%s source=%s) actor=%s",
                state.elapsed, state.attempts, tostring(state.strategy),
                tostring(state.source), object_name(tick_actor)
            ))
            return
        end

        -- [v1.9.2] Ghost dismantled / cancelled mid-build: release at once.
        -- The actor can stay "valid" for 20+ seconds; without this check the
        -- tracker kept the follow claim (capsule_hijack_owner) and every
        -- ghost placed afterwards waited forever on the old one and never
        -- auto-built.
        if state.capsule_hijacked and not state.capsule_gone
            and ghost_capsule_gone() then
            state.capsule_gone = true
            abandoned_actors[state.address] = true
            terminal_gate.cancel(state.address,"dismantled")
            release_interaction("dismantled")
            finish(string.format(
                "client: ghost dismantled/cancelled (interact capsule gone at"
                .. " %.0f ms) -> follow claim released, tracking ended actor=%s",
                state.elapsed, object_name(tick_actor)))
            return
        end

        -- Resolve (and re-resolve) the work progress object of the ghost.
        local work_progress = get_work_progress(get_build_process(tick_actor))
        if work_progress ~= nil and is_valid_object(work_progress) then
            local fresh_address = tostring(safe_object_address(work_progress) or "")
            if state.work_progress_address ~= nil
                and fresh_address ~= state.work_progress_address then
                dlog(string.format(
                    "client: work progress object changed %s -> %s",
                    tostring(state.work_progress_address), tostring(fresh_address)
                ))
                state.last_cur = nil
            end
            state.work_progress_address = fresh_address
        end
        local cur, required = nil, nil
        if work_progress ~= nil and is_valid_object(work_progress) then
            cur = read_number(work_progress, "CurrentWorkAmount", "GetCurrentWorkAmount")
            required = read_number(work_progress, "RequiredWorkAmount", "GetRequiredWorkAmount")
        end
        if cur ~= nil and (state.last_cur == nil or cur > state.last_cur + 0.001) then
            state.last_cur = cur
            state.last_cur_change_elapsed = state.elapsed
        end
        if cur ~= nil and cur > 0.5 then
            state.ever_progressed = true
        end

        local component, pawn = get_interact_component()
        local interacting_now = is_character_interacting(component)
        local player_action_type, player_action_label = read_player_action_type(pawn)
        local queued_otomo_type = read_player_queued_otomo_type(pawn)
        local otomo_hold_now = (
            is_otomo_yield_active()
            or queued_otomo_type ~= nil
            or (
                player_action_label ~= nil
                and player_action_type ~= nil
                and (player_action_type == ACTION_TYPE_SPAWN_OTOMO
                    or player_action_type == ACTION_TYPE_RETURN_OTOMO)
            )
        )
        -- [v1.12.9] Yield to any concrete non-hammer action instance (roll,
        -- dodge step, jump action, interact-with-chest action, etc.) and to open
        -- modal UIs (chest / storage / menus). Idle stale type 106 with nil
        -- action class and our own Architecture (26) hammer action never hold.
        local is_hammer_act = (player_action_type == 26)
            or (player_action_label ~= nil
                and string.find(string.lower(player_action_label), "actionarchitecture", 1, true) ~= nil)
        local other_action_hold_now = false
        if not is_hammer_act then
            if player_action_label ~= nil and player_action_label ~= "" then
                other_action_hold_now = true
            elseif player_action_type ~= nil and PLAYER_YIELD_ACTION_TYPES[player_action_type] then
                other_action_hold_now = true
            end
        end
        local ui_hold_now, ui_hold_label = has_blocking_ui_open()
        ui_hold_now = ui_hold_now and true or false
        state.ui_hold_now = ui_hold_now
        state.other_hold_now = other_action_hold_now
        state.otomo_hold_now = otomo_hold_now and true or false
        if ui_hold_now or other_action_hold_now then
            state.total_hold_ms = (state.total_hold_ms or 0) + CLIENT_POLL_MS
        end
        local player_busy_other_action = otomo_hold_now or other_action_hold_now or ui_hold_now
        if state.last_seen_action_type ~= player_action_type
            or state.last_seen_action_label ~= player_action_label then
            log(string.format(
                "client: player action -> type=%s class=%s interacting=%s",
                tostring(player_action_type), tostring(player_action_label),
                tostring(interacting_now)
            ))
            state.last_seen_action_type = player_action_type
            state.last_seen_action_label = player_action_label
        end
        -- Walk and jump freely during hammering: clear ONLY the local 'action' entry in
        -- MoveDisableFlag / JumpDisableFlag on this UE4SS build (returning nil from ForEach continues).
        if interacting_now and pawn ~= nil then
            pcall(function()
                local cm = unwrap(safe_property(pawn, "CharacterMovement"))
                local ok_gm, gm = pcall(function() return pawn:GetMovementComponent() end)
                if ok_gm and gm ~= nil and is_valid_object(gm) then cm = unwrap(gm) end
                if cm == nil or not is_valid_object(cm) then return end
                local capture_flags = not state.move_flag_dump_logged
                local seen_true = capture_flags and {} or nil
                for _, flag_prop in ipairs({ "MoveDisableFlag", "JumpDisableFlag" }) do
                    local cont = unwrap(safe_property(cm, flag_prop))
                    local tmap = cont ~= nil and unwrap(safe_property(cont, "Flags")) or nil
                    if tmap ~= nil then
                        local cleared_now = 0
                        tmap:ForEach(function(k, v)
                            -- k and v are RemoteUnrealParam wrappers inside the
                            -- synchronous ForEach callback: unwrap BOTH live.
                            local k_val = unwrap_live_param(k)
                            local key_name = string.lower(value_to_string(k_val))
                            local v_bool = unwrap_live_param(v) == true
                            if seen_true ~= nil and v_bool then
                                if #seen_true < 20 then
                                    seen_true[#seen_true + 1] = flag_prop .. ":" .. key_name
                                end
                            end
                            if v_bool and key_name == "action" then
                                local ok_s = pcall(function() return v:set(false) end)
                                if ok_s then
                                    cleared_now = cleared_now + 1
                                else
                                    local ok_a = pcall(function() tmap:Add(k_val, false) end)
                                    if ok_a then cleared_now = cleared_now + 1 end
                                end
                            end
                        end)
                        if capture_flags then
                            capture_flags = false
                            state.move_flag_dump_logged = true
                            log("client: current Move/Jump true flags=[" .. table.concat(seen_true or {}, ",") .. "]")
                        end
                        if cleared_now > 0 then
                            state.move_unlock_count = (state.move_unlock_count or 0) + cleared_now
                            if not state.move_unlock_logged then
                                state.move_unlock_logged = true
                                log("client: free movement while building active (cleared local action flag, count=" .. tostring(state.move_unlock_count) .. ")")
                            end
                        end
                    end
                end
            end)
        end

        -- Fast resume: if an external cancel (e.g. jump) drops the interaction after work was
        -- accepted, re-issue one stock request after one poll tick, never while a reply is pending.
        if state.was_interacting == nil then state.was_interacting = interacting_now end
        if not interacting_now and state.was_interacting then
            if state.attempts > 0 or state.accepted_once then
                state.interact_dropped_elapsed = state.elapsed
                log(string.format("client: interaction dropped while building (jump/cancel/roll/chest/summon) -> resume armed at %.0f ms (hold=%s)", state.elapsed, tostring(player_busy_other_action)))
            end
        elseif interacting_now then
            state.interact_dropped_elapsed = nil
        end
        -- [v1.12.1 + v1.12.9] Slide the post-drop quiet timer while summon/recall,
        -- roll/crouch/any non-hammer action, or a modal UI window (chest/menu) is
        -- active: quiet delay only counts AFTER the player action/UI has ended.
        if player_busy_other_action and not interacting_now then
            state.interact_dropped_elapsed = state.elapsed
        end
        state.was_interacting = interacting_now

        -- [v1.9.1] A stale interaction (left over from a previous session or a
        -- reload) keeps blocking fresh triggers: end it before starting.
        -- Only a tracker that actually owns a readable build (cur ~= nil) may
        -- do this, and only while no tracker has issued a trigger yet: a
        -- placement spawns two ghost actors, and the extra tracker (cur=nil,
        -- attempts stays 0) used to run these calls right after the real
        -- tracker's first swings, cancelling the first four swings one by one.
        if state.attempts == 0 and interacting_now
            and not player_busy_other_action and not ui_hold_now
            and cur ~= nil and active_claims == 0
            and component ~= nil and is_valid_object(component) then
            local step_due = (state.stale_end_step == 0 and state.elapsed >= 450)
                or (state.stale_end_step >= 1 and state.stale_end_step < 4
                    and (state.elapsed - state.stale_end_at) >= 700)
            if step_due then
                state.stale_end_step = state.stale_end_step + 1
                state.stale_end_at = state.elapsed
                local n = state.stale_end_step
                local okx, errx = true, nil
                if n == 1 then
                    okx, errx = pcall(function()
                        component:EndTriggerInteract(INTERACT_ACTION_INTERACT1)
                    end)
                elseif n == 2 then
                    okx, errx = pcall(function() component:TerminateInteract() end)
                else
                    okx, errx = pcall(function() component:CancelCurrentInteract() end)
                end
                dlog(string.format("client: clearing stale interaction step=%d ok=%s err=%s",
                    n, tostring(okx), tostring(errx)))
            end
        end

        if state.elapsed - (state.last_progress_log or -100000) >= CLIENT_PROGRESS_LOG_MS then
            state.last_progress_log = state.elapsed
            local extra = ""
            if work_progress ~= nil and is_valid_object(work_progress) then
                extra = string.format(
                    " inProgress=%s selfRate=%s exp=%s players=%s workId=%s wp=%s",
                    tostring(unwrap(safe_property(work_progress, "bInProgress"))),
                    tostring(read_member_number(work_progress, { "AutoWorkSelfAmountBySec" })),
                    tostring(read_member_number(work_progress, { "WorkExp" })),
                    describe_workers(work_progress),
                    read_work_guid_text(work_progress),
                    tostring(state.work_progress_address)
                )
            end
            local dist_now = (pawn ~= nil) and actor_distance_to_pawn(tick_actor, pawn) or nil
            extra = extra .. string.format(" dist=%s",
                dist_now ~= nil and string.format("%.0f", dist_now) or "?")
            dlog(string.format(
                "client: progress cur=%s req=%s elapsed=%.0f ms attempts=%d strategy=%s"
                .. " interacting=%s craft=%s reply=%s%s",
                tostring(cur), tostring(required), state.elapsed, state.attempts,
                tostring(state.strategy), tostring(interacting_now),
                tostring(read_player_craft_speed(pawn)),
                tostring(state.last_reply_result), extra
            ))
        end

        if work_reply_count ~= state.last_reply_seen then
            state.last_reply_seen = work_reply_count
            if last_work_reply ~= nil then
                local reply_result = last_work_reply.result
                local accepted = reply_result == WORK_REQUEST_SUCCESS
                local was_pending = state.pending_reply
                state.pending_reply = false
                state.reply_ok_for_trigger = accepted
                state.last_reply_result = reply_result
                state.last_reply_elapsed = state.elapsed
                if was_pending then
                    if accepted then
                        state.reject_streak = 0
                        state.accepted_once = true
                        if state.first_accept_elapsed < 0 then
                            state.first_accept_elapsed = state.elapsed
                        end
                    else
                        state.reject_streak = state.reject_streak + 1
                        -- A refused request leaves the character in
                        -- interacting=true with no work; the retry logic only
                        -- fires while interacting=false, so break the swing
                        -- now (otherwise the hammer animation sticks until
                        -- the 45 s no-progress valve fires).
                        release_interaction("rejected-" .. tostring(state.reject_streak))
                        -- [v1.9.3] Frozen-replication recovery: the server
                        -- accepted this work earlier and now reports the work
                        -- no longer exists -> it finished the build while our
                        -- copy stopped receiving updates.  Apply the native
                        -- completion locally instead of waiting for the
                        -- player to walk back into replication range.
                        if reply_result == WORK_REQUEST_FAILED_NOT_FOUND
                            and state.accepted_once then
                            local ok_rec, rec_msg = reconcile_client_completion(
                                tick_actor,
                                string.format("after probe #%d FailedNotFoundWork at %.0f ms",
                                    state.probe_count, state.elapsed))
                            if ok_rec then
                                completed_actors[state.address] = true
                                finish(string.format(
                                    "client: server finished the build but replication"
                                    .. " was frozen here (cur=%s, probes=%d, %.0f ms)"
                                    .. " -> native completion applied locally: %s"
                                    .. " actor=%s",
                                    tostring(cur), state.probe_count, state.elapsed,
                                    tostring(rec_msg), object_name(tick_actor)))
                                return
                            end
                            log("client: local completion reconcile failed: "
                                .. tostring(rec_msg))
                        end
                        if state.reject_streak >= CLIENT_REJECT_GIVEUP then
                            -- [v1.9.2] The server keeps refusing the work
                            -- request (e.g. result=3 not accepted): retrying
                            -- only locks the character in the swing forever,
                            -- so stop tracking and release the interaction.
                            -- [v1.12.8] SBB whitelist terminals are NOT permanently
                            -- abandoned: they resume after a delay once external
                            -- actions (summon etc.) have settled.
                            local sbb_keep = sbb_terminal_ghosts[state.address] ~= nil
                            local sbb_addr = state.address
                            finish(string.format(
                                "client: server refused the work request %d times in a row"
                                .. " (result=%s) -> %s actor=%s",
                                state.reject_streak, tostring(state.last_reply_result),
                                sbb_keep and "stop this pass, SBB resume scheduled" or "stop tracking, interaction released",
                                object_name(tick_actor)))
                            if sbb_keep then
                                if schedule_sbb_resume ~= nil then
                                    schedule_sbb_resume(sbb_addr, "rejected")
                                end
                            else
                                abandoned_actors[sbb_addr] = true
                            end
                            return
                        end
                    end
                end
            end
        end

        -- follow strategy keep-alive: keep the capsule glued to the player
        if state.strategy == "follow" and state.capsule_hijacked then
            local keep_capsule = resolve_state_capsule()
            if keep_capsule ~= nil and is_valid_object(keep_capsule) then
                local px, py, pz = current_pawn_location()
                if px ~= nil then
                    move_component_to(keep_capsule, px, py, pz + 10)
                end
            end
        end

        if state.strategy == "direct" then
            local _, pawn_now = get_interact_component()
            if pawn_now ~= nil then
                local d_now = actor_distance_to_pawn(tick_actor, pawn_now)
                if d_now ~= nil and d_now > CLIENT_DIRECT_DISTANCE then
                    state.strategy = "follow"
                    dlog(string.format(
                        "client: player is now %.0f cm away from ghost -> strategy=follow",
                        d_now
                    ))
                end
            end
        end

        local now = state.elapsed
        local since_trigger = now - state.last_trigger_elapsed
        local stalled = (now - state.last_cur_change_elapsed) >= CLIENT_STALL_MS

        -- [v1.9.3] Silent completion probe for a frozen ghost build: accepted
        -- work, but the client has never seen any progress (the ghost actor is
        -- out of replication range).  Once the expected build time has passed,
        -- end the swing and re-request the work once; the reply tells us
        -- whether the server is still working (Success) or has already
        -- finished (FailedNotFoundWork -> handled in the reply block above).
        if state.accepted_once and not state.ever_progressed
            and not player_busy_other_action and not ui_hold_now
            and state.reply_ok_for_trigger and not state.pending_reply
            and stalled and interacting_now
            and state.attempts < CLIENT_TRIGGER_MAX_ATTEMPTS then
            local gap = probe_gap_ms(state.probe_count, required,
                read_player_craft_speed(pawn))
            -- the first probe is timed from the first accepted reply; later
            -- probes from the previous probe reply
            local since = state.last_reply_elapsed
            if state.probe_count == 0 and state.first_accept_elapsed >= 0 then
                since = state.first_accept_elapsed
            end
            if since >= 0 and (now - since) >= gap then
                state.probe_count = state.probe_count + 1
                state.reply_ok_for_trigger = false
                release_interaction("probe-" .. tostring(state.probe_count))
                dlog(string.format(
                    "client: no progress %.0f ms after accepted work (cur=%s req=%s craft=%s)"
                    .. " -> completion probe #%d: end swing, re-request work",
                    now - since, tostring(cur), tostring(required),
                    tostring(read_player_craft_speed(pawn)), state.probe_count))
            end
        end

        -- Decide whether to (re)issue the stock interaction.
        -- Never call StartTriggerInteract while the character is already
        -- interacting: v1.3 did that every ~1 s while "stalled", which kept
        -- hammering the interaction while the server-side work session was
        -- supposed to be running.
        -- Never compete with a non-building player action (summoning Pal etc.):
        -- skip this tick's trigger; dropped/interact flags stay armed so hammering
        -- resumes on the first tick after that action finishes.
        if player_busy_other_action then
            local hold_desc = nil
            local log_line = nil
            if ui_hold_now then
                hold_desc = "ui:" .. tostring(ui_hold_label or "?")
            elseif otomo_hold_now then
                hold_desc = "otomo-summon"
            else
                hold_desc = string.format("action:%s(type=%s)", tostring(player_action_label), tostring(player_action_type))
            end
            if state.last_hold_desc ~= hold_desc then
                if hold_desc == "otomo-summon" then
                    log_line = string.format(
                        "client: summon/return hold active (actionType=%s queued=%s interacting=%s) -> holding hammer trigger",
                        tostring(player_action_type), tostring(queued_otomo_type), tostring(interacting_now)
                    )
                else
                    log_line = string.format(
                        "client: player/UI hold active (%s, interacting=%s) -> holding hammer trigger",
                        tostring(hold_desc), tostring(interacting_now)
                    )
                end
                log(log_line)
                state.last_hold_desc = hold_desc
            end
            state.player_action_hold_logged = true
        else
            if state.last_hold_desc ~= nil or state.player_action_hold_logged then
                log("client: player/UI hold ended -> resuming hammer after quiet delay")
            end
            state.last_hold_desc = nil
            state.player_action_hold_logged = nil
        end

        local trigger_due = false
        if state.attempts < CLIENT_TRIGGER_MAX_ATTEMPTS and not interacting_now
            and not player_busy_other_action and not ui_hold_now then
            if state.interact_dropped_elapsed ~= nil then
                -- [v1.12.2] Exclusive post-drop quiet wait: while the quiet delay has
                -- NOT elapsed, never fall through to pending_reply / stalled / else
                -- retry branches (v1.12.1 fell through to the 700 ms else branch,
                -- so its effective resume was ~0.7 s rather than 1.2 s).
                local pending_grace_expired = state.pending_reply
                    and (now - state.last_trigger_elapsed) >= CLIENT_REPLY_GRACE_MS
                if (not state.pending_reply or pending_grace_expired)
                    and (now - state.interact_dropped_elapsed) >= get_external_resume_delay_ms() then
                    state.pending_reply = false
                    trigger_due = true
                    state.interact_dropped_elapsed = nil
                    log(string.format("client: quiet-delay resume -> re-issuing work request at %.0f ms (delay=%dms)", now, get_external_resume_delay_ms()))
                end
            elseif state.last_trigger_elapsed < 0 then
                trigger_due = true
            elseif state.pending_reply then
                trigger_due = since_trigger >= CLIENT_REPLY_GRACE_MS
            elseif state.reply_ok_for_trigger then
                trigger_due = stalled
                    and since_trigger >= CLIENT_TRIGGER_RETRY_MS
                    and state.last_reply_elapsed >= 0
                    and (now - state.last_reply_elapsed) >= 1500
            else
                trigger_due = since_trigger >= CLIENT_TRIGGER_RETRY_MS
            end
        end

        if trigger_due then
            if component == nil or not is_valid_object(pawn) then
                if now >= state.next_wait_log then
                    state.next_wait_log = now + 5000
                    dlog("client: waiting for local character (pawn / InteractComponent)")
                end
            elseif work_progress == nil or not is_valid_object(work_progress) then
                if now >= state.next_wait_log then
                    state.next_wait_log = now + 5000
                    dlog("client: ghost has no readable work progress yet, waiting")
                end
            else
                state.attempts = state.attempts + 1
                if not claimed then
                    claimed = true
                    active_claims = active_claims + 1
                end
                state.last_trigger_elapsed = now
                state.pending_reply = true
                state.reply_ok_for_trigger = false

                local distance = actor_distance_to_pawn(tick_actor, pawn)
                local px, py, pz = get_actor_location(pawn)
                local perform = true

                if state.strategy == nil then
                    -- [v1.9.0] Always keep the ghost's interact capsule on the
                    -- player ("follow"), regardless of distance.  The stock
                    -- StartTriggerInteract only enters the interacting state
                    -- when the capsule is within the character's interaction
                    -- reach; with the capsule left at the ghost (old "direct"
                    -- inside 7 m) the server accepted the request (result=0)
                    -- but the work never started until the player walked up.
                    state.strategy = "follow"
                    dlog(string.format(
                        "client: tracking ghost %.0f cm away -> strategy=follow"
                        .. " (capsule stays on player + target pointer written)",
                        distance or -1
                    ))
                end

                if state.strategy == "follow" and perform then
                    if capsule_hijack_owner ~= nil and capsule_hijack_owner ~= state.address then
                        dlog("remote: another ghost is using the follow strategy, waiting")
                        state.last_trigger_elapsed = -1
                        state.pending_reply = false
                        state.attempts = state.attempts - 1
                        perform = false
                    else
                        local was_hijacked = state.capsule_hijacked
                        local follow_capsule = ensure_ghost_capsule()
                        if follow_capsule ~= nil and px ~= nil then
                            local moved, how = move_component_to(follow_capsule, px, py, pz + 10)
                            if moved then
                                state.capsule_hijacked = true
                                capsule_hijack_owner = state.address
                                if not state.capsule_logged then
                                    state.capsule_logged = true
                                    dlog(string.format(
                                        "remote: follow strategy moved ghost interact capsule"
                                        .. " to player (via=%s orig=(%.0f,%.0f,%.0f))",
                                        tostring(how),
                                        state.capsule_orig and state.capsule_orig[1] or -1,
                                        state.capsule_orig and state.capsule_orig[2] or -1,
                                        state.capsule_orig and state.capsule_orig[3] or -1
                                    ))
                                end
                                if not was_hijacked then
                                    state.last_trigger_elapsed = -1
                                    state.pending_reply = false
                                    state.attempts = state.attempts - 1
                                    perform = false
                                    dlog("remote: capsule placed on player, triggering on next tick")
                                end
                            else
                                if not state.move_failed_logged then
                                    state.move_failed_logged = true
                                    log("remote: capsule move failed: " .. tostring(how))
                                end
                                state.last_trigger_elapsed = -1
                                state.pending_reply = false
                                state.attempts = state.attempts - 1
                                perform = false
                                -- [v1.9.0] Capsule cannot be moved: fall back to
                                -- the direct path (written pointer + stock
                                -- trigger) instead of never triggering.
                                if not state.capsule_hijacked then
                                    state.strategy = "direct"
                                    dlog("client: capsule move failed -> fallback strategy=direct")
                                end
                            end
                        else
                            if not state.move_failed_logged then
                                state.move_failed_logged = true
                                log("remote: no capsule / pawn location available for follow strategy")
                            end
                            state.last_trigger_elapsed = -1
                            state.pending_reply = false
                            state.attempts = state.attempts - 1
                            perform = false
                            if not state.capsule_hijacked then
                                state.strategy = "direct"
                                dlog("client: no ghost capsule available -> fallback strategy=direct")
                            end
                        end
                    end
                end

                if perform then
                    local was_interacting = is_character_interacting(component)
                    local target_mode, target_detail = prepare_ghost_target(component)
                    local ok_trigger, message = trigger_client_work()
                    local target_text = target_pointer_text(component)
                    dlog(string.format(
                        "client: auto-interact attempt #%d strategy=%s ok=%s (%s)"
                        .. " dist=%s interacting=%s targetSet=%s target=%s",
                        state.attempts, tostring(state.strategy),
                        tostring(ok_trigger), tostring(message),
                        distance ~= nil and string.format("%.0fcm", distance) or "?",
                        tostring(was_interacting),
                        tostring(target_mode)
                            .. (target_detail ~= nil and ("/" .. tostring(target_detail)) or ""),
                        tostring(target_text)
                    ))
                end
            end
        end

        -- [v1.9.2] Accepted requests but the work amount never moved (client
        -- state out of sync, or the ghost was cancelled without its capsule
        -- disappearing).  Stop instead of hammering forever and leaving the
        -- character locked in the swing.
        if not state.ever_progressed
            and (state.attempts >= CLIENT_NO_PROGRESS_ATTEMPTS
                or (state.elapsed - (state.total_hold_ms or 0)) >= CLIENT_NO_PROGRESS_MS) then
            release_interaction("no-progress")
            local sbb_keep = sbb_terminal_ghosts[state.address] ~= nil
            local sbb_addr = state.address
            local sbb_att = state.attempts
            local sbb_el = state.elapsed
            finish(string.format(
                "client: no work progress after %d trigger attempts / %.0f ms"
                .. " -> %s actor=%s",
                sbb_att, sbb_el,
                sbb_keep and "SBB resume scheduled, interaction released" or "stop tracking, interaction released",
                object_name(tick_actor)))
            if sbb_keep then
                if schedule_sbb_resume ~= nil then
                    schedule_sbb_resume(sbb_addr, "no-progress")
                end
            else
                abandoned_actors[sbb_addr] = true
            end
            return
        end

        if cur == nil and state.attempts == 0 and state.elapsed >= CLIENT_NO_WORK_GIVEUP_MS then
            finish(string.format(
                "client: actor has no readable work progress after %.0f ms, stop tracking actor=%s",
                state.elapsed, object_name(tick_actor)
            ))
            return
        end

        if state.elapsed >= CLIENT_TRACK_TIMEOUT_MS then
            local sbb_keep = sbb_terminal_ghosts[state.address] ~= nil
            local sbb_addr = state.address
            local sbb_el = state.elapsed
            local sbb_att = state.attempts
            finish(string.format(
                "client: tracking timed out after %.0f ms (attempts=%d)"
                .. " ghost still not built%s actor=%s",
                sbb_el, sbb_att,
                sbb_keep and " (SBB resume scheduled)" or "",
                object_name(tick_actor)
            ))
            if sbb_keep and schedule_sbb_resume ~= nil then
                schedule_sbb_resume(sbb_addr, "timeout")
            end
            return
        end

        local scheduled = schedule_delayed(CLIENT_POLL_MS, step)
        if not scheduled then
            active_client_controls[state.address] = nil
            terminal_gate.cancel(state.address,"scheduler")
            restore_capsule("scheduler unavailable")
            if claimed then
                claimed = false
                if active_claims > 0 then active_claims = active_claims - 1 end
            end
            inflight[state.address] = nil
            log("client tracking aborted: scheduler unavailable")
        end
    end

    local scheduled = schedule_delayed(CLIENT_POLL_MS, step)
    if not scheduled then
        terminal_gate.cancel(address,"scheduler")
        active_client_controls[address] = nil
        inflight[address] = nil
        log("client tracking aborted: scheduler unavailable")
    end
end

local function on_player_work_result(context, request_id, result)
    -- [v1.12.8] RegisterHook arguments are RemoteUnrealParam USERDATA wrappers.
    -- General unwrap() only unwraps Lua tables (to protect UObject userdata from
    -- __index("get")), which previously turned result into nil after tonumber and
    -- turned EVERY server reply (including 0 = Success) into a phantom refusal.
    -- Here we are on the synchronous hook stack with live parameters, so :get()
    -- via unwrap_live_param is the official, safe way to unwrap them.
    local raw_result = unwrap_live_param(result)
    local result_number = tonumber(raw_result)
    if result_number == nil and type(raw_result) == "userdata" then
        local ok_ts, ts = pcall(function() return raw_result:ToString() end)
        if ok_ts and ts ~= nil then result_number = tonumber(tostring(ts)) end
        if result_number == nil then result_number = tonumber(tostring(raw_result)) end
    end
    if result_number == nil then
        -- Never treat an unparseable notification as a server rejection: the
        -- tracker's normal CLIENT_REPLY_GRACE_MS timeout handles retries safely.
        log("player work reply ignored (unparseable result; not counted as refusal)")
        return
    end
    last_work_reply = { result = result_number, at = os.clock() }
    work_reply_count = work_reply_count + 1
    local req_unwrapped = unwrap_live_param(request_id)
    local a, b, c, d = read_guid_words(req_unwrapped)
    local key = a ~= nil and guid_key_from_words(a, b, c, d) or "<unparsed>"
    dlog("player work request result request=" .. key
        .. " result=" .. tostring(result_number)
        .. " (" .. (result_number == WORK_REQUEST_SUCCESS and "Success" or "not accepted") .. ")")
end

-- ----------------------------------------------------------------------------
-- Tracking dispatcher
-- ----------------------------------------------------------------------------
local function begin_tracking(actor, source)
    if mof_sync_from_event ~= nil then mof_sync_from_event("begin_tracking") end
    actor = unwrap(actor)
    if not is_valid_object(actor) then return end
    if not is_terminal_build_allowed(actor) then return end
    local address = tostring(safe_object_address(actor) or "")
    if address == "" then return end
    if inflight[address] or completed_actors[address] or abandoned_actors[address] then return end
    inflight[address] = true

    local actor_state = read_enum_number(actor, "CurrentState", ACTOR_STATE_NAMES)
    if actor_state == ACTOR_STATE_AVAILABLE then
        terminal_gate.ready(address)
        completed_actors[address] = true
        inflight[address] = nil
        return
    end

    local authority, authority_source = resolve_authority(actor)
    local is_sbb_origin = is_sbb_terminal_ghost(actor)
    log("tracking terminal actor=" .. object_name(actor)
        .. " source=" .. tostring(source)
        .. " mode=" .. (authority and "authority" or "client-auto-interact")
        .. " via=" .. tostring(authority_source)
        .. " origin=" .. (is_sbb_origin and "SBB" or "manual"))

    if not authority then
        -- Pass only pure Lua values into the long-lived tracker; no UObject capture.
        run_client_tracking(is_sbb_origin, address, source, get_object_path_string(actor))
        return
    end

    -- [v1.12.6] Authority retries also re-resolve a fresh live handle by address
    -- on every scheduled step instead of capturing this tick's actor userdata.
    local generation = terminal_gate.generation
    local actor_path = get_object_path_string(actor)
    local function step(attempt)
        if generation ~= terminal_gate.generation then return end
        if mof_sync_from_event ~= nil then mof_sync_from_event("authority.step") end
        local tick_actor = find_live_by_path_and_address(actor_path,address) or find_live_terminal_by_address(address)
        if tick_actor == nil then
            inflight[address] = nil
            terminal_gate.cancel(address,"removed")
            dlog("tracking ended (actor gone from live scan) address=" .. tostring(address))
            return
        end
        local done = false
        local ok, error_value = pcall(function()
            done = try_complete(tick_actor, source, attempt)
        end)
        if not ok then
            log("step error attempt=" .. tostring(attempt)
                .. " error=" .. tostring(error_value))
        end
        if completed_actors[address] then
            terminal_gate.ready(address)
            done = true
        elseif done or attempt >= MAX_ATTEMPTS then
            terminal_gate.cancel(address,"authority-stopped")
        end
        if done or attempt >= MAX_ATTEMPTS then
            inflight[address] = nil
            dlog("tracking ended attempt=" .. tostring(attempt)
                .. " done=" .. tostring(done))
            return
        end
        local scheduled = schedule_delayed(RETRY_DELAY_MS, function()
            step(attempt + 1)
        end)
        if not scheduled then
            inflight[address] = nil
            terminal_gate.cancel(address,"scheduler")
            log("tracking aborted: scheduler unavailable attempt="
                .. tostring(attempt))
        end
    end
    step(1)
end

-- ----------------------------------------------------------------------------
-- Event handlers
-- ----------------------------------------------------------------------------
local function on_new_build_object(object)
    if mof_sync_from_event ~= nil then mof_sync_from_event("NotifyOnNewObject") end
    notify_seen = notify_seen + 1
    local actor = object
    if not is_level_palbox_instance(actor) then
        actor = unwrap_live_param(object)
    end
    if not is_level_palbox_instance(actor) then return end
    if not is_terminal_build_allowed(actor) then return end
    local state = read_enum_number(actor, "CurrentState", ACTOR_STATE_NAMES)
    if state ~= ACTOR_STATE_AVAILABLE then
        begin_tracking(actor, is_sbb_terminal_ghost(actor)
            and "NotifyOnNewObject.SBBWhitelist" or "NotifyOnNewObject.ManualMOF")
    end
end

local function resolve_context_actor(context)
    if context == nil then return nil end
    local candidate = unwrap_live_param(context)
    if is_valid_object(candidate) then return candidate end
    -- UE4SS hook Context wrapper: Context:get().self
    local ok_inner, inner = pcall(function()
        local raw = context:get()
        if type(raw) == "table" then return raw.self end
        return nil
    end)
    if ok_inner then
        inner = unwrap(inner)
        if is_valid_object(inner) then return inner end
    end
    -- plain Lua table { self = actor }
    local ok_field, field = pcall(function() return context.self end)
    if ok_field then
        field = unwrap(field)
        if is_valid_object(field) then return field end
    end
    return nil
end

local function on_state_changed(context)
    local actor = resolve_context_actor(context)
    if actor == nil then return end
    if not is_terminal_build_allowed(actor) then return end
    local state = read_enum_number(actor, "CurrentState", ACTOR_STATE_NAMES)
    if state == ACTOR_STATE_AVAILABLE then
        local address = tostring(safe_object_address(actor) or "")
        if address ~= "" then
            completed_actors[address] = true
            terminal_gate.ready(address)
        end
        return
    end
    begin_tracking(actor, "OnRep_CurrentState")
end

-- [v1.12.8] Pure address-based SBB resume scheduler: never stores a UObject.
-- Coalesces duplicate requests per address and defers while otomo yield is active.
local sbb_resume_pending = {}
schedule_sbb_resume = function(address, reason, explicit_delay_ms)
    if type(address) ~= "string" or address == "" then return end
    if sbb_terminal_ghosts[address] == nil then return end
    if completed_actors[address] or sbb_resume_pending[address] then return end
    if not mof_settings.sbb_retry then
        terminal_gate.cancel(address,"retry-disabled")
        return
    end
    local generation = terminal_gate.generation
    local delay_ms = tonumber(explicit_delay_ms) or math.max(1500, get_external_resume_delay_ms())
    sbb_resume_pending[address] = true
    local ok_s = schedule_delayed(math.floor(delay_ms), function()
        if generation ~= terminal_gate.generation then return end
        sbb_resume_pending[address] = nil
        if sbb_terminal_ghosts[address] == nil or completed_actors[address] or inflight[address] then
            return
        end
        if is_otomo_yield_active() then
            schedule_sbb_resume(address, "wait-yield", 1000)
            return
        end
        local fresh = find_live_terminal_by_address(address)
        if fresh == nil then terminal_gate.cancel(address,"removed") return end
        if not is_terminal_build_allowed(fresh) then return end
        local st = read_enum_number(fresh, "CurrentState", ACTOR_STATE_NAMES)
        if st == ACTOR_STATE_AVAILABLE then
            terminal_gate.ready(address)
            completed_actors[address] = true
            return
        end
        log("SBB terminal resume after interrupt (" .. tostring(reason) .. ") -> re-begin tracking address=" .. tostring(address))
        begin_tracking(fresh, "SBB.ResumeAfterInterrupt")
    end)
    if not ok_s then
        sbb_resume_pending[address] = nil
    end
end

-- Delayed sweep for terminals that already existed when the client joined
-- (their OnRep / Notify events happened before this script was ready).
local function sweep_terminals(tag)
    if mof_sync_from_event ~= nil then mof_sync_from_event("sweep:" .. tostring(tag)) end
    local found, ghosts = 0, 0
    if type(FindAllOf) == "function" then
        -- [v1.12.4] Exact terminal class only; [v1.12.6] use fresh handles in this
        -- synchronous pass ONLY and never cache actor userdata across callbacks.
        local ok, list = pcall(function() return FindAllOf("BP_BuildObject_PalBoxV2_C") end)
        if ok and type(list) == "table" then
            local handled = {}
            for _, actor in pairs(list) do
                if is_level_palbox_instance(actor) then
                    local address = safe_object_address(actor)
                    if address ~= nil and not handled[address] then
                        local is_sbb = sbb_terminal_ghosts[address] ~= nil
                        if is_sbb or mof_settings.manual_terminal_enabled then
                            handled[address] = true
                            found = found + 1
                            local state = read_enum_number(actor, "CurrentState", ACTOR_STATE_NAMES)
                            if state == ACTOR_STATE_AVAILABLE then
                                completed_actors[address] = true
                            else
                                ghosts = ghosts + 1
                                local sub = is_sbb and ".SBB" or ".MOFManualSweep"
                                begin_tracking(actor, tostring(tag) .. sub)
                            end
                        end
                    end
                end
            end
        end
    end
    dlog(string.format("sweep (%s): manualMOF=%s candidates=%d", tostring(tag), tostring(mof_settings.manual_terminal_enabled), ghosts))
end

local function schedule_sweeps()
    local delays = { 2000, 6000, 15000 }
    for _, delay in ipairs(delays) do
        schedule_delayed(delay, function()
            sweep_terminals("sweep+" .. tostring(delay) .. "ms")
        end)
    end
end

-- ----------------------------------------------------------------------------
-- [v1.12.0] SBB blueprint placement ownership hook
--   SBB's BP_SBBBuildSessionActor_C:SBB_BuildSessionObserveBuildActor is called
--   by SBB itself ONLY for a PalBuildObject spawned by SBB's own in-flight
--   RequestBuild_ToServer blueprint queue (see SBB main.lua observe_new_
--   blueprint_build_actor). Manual placement never calls it. Among claimed
--   actors we admit ONLY PalBoxV2 terminals into sbb_terminal_ghosts.
-- ----------------------------------------------------------------------------
local SBB_SESSION_CLASS_PATH =
    "/Game/Mods/BlueprintResearch/BP_SBBBuildSessionActor.BP_SBBBuildSessionActor_C"
local SBB_OBSERVE_FUNC_PATH =
    SBB_SESSION_CLASS_PATH .. ":SBB_BuildSessionObserveBuildActor"
local sbb_hook_callback = nil

local function on_sbb_observe_build_actor(context, raw_actor)
    if mof_sync_from_event ~= nil then mof_sync_from_event("SBB.Observe") end
    local actor = unwrap_live_param(raw_actor)
    if not is_valid_object(actor) then return end
    if not is_terminal_actor(actor) then return end
    local address = tostring(safe_object_address(actor) or "")
    if address == "" then return end
    sbb_terminal_ghosts[address] = true
    sbb_claim_count = sbb_claim_count + 1
    log(string.format(
        "SBB blueprint terminal claimed (#%d): starting auto build actor=%s",
        sbb_claim_count, object_name(actor)
    ))
    local state = read_enum_number(actor, "CurrentState", ACTOR_STATE_NAMES)
    if state ~= ACTOR_STATE_AVAILABLE then
        -- Host completion can take several ticks before the base is available.
        if not abandoned_actors[address] and not completed_actors[address] then
            local ok, err = pcall(terminal_gate.start, context, address)
            if not ok then log("TerminalGate skipped " .. tostring(err)) end
        end
        begin_tracking(actor, "SBB.BuildSessionObserve")
    end
end

local function try_register_sbb_hook()
    if sbb_hook_registered then return true end
    if type(RegisterHook) ~= "function" then
        log("RegisterHook unavailable; cannot hook SBB blueprint session")
        return false
    end
    sbb_hook_callback = function(context, raw_actor)
        local ok_cb, err_cb = pcall(on_sbb_observe_build_actor, context, raw_actor)
        if not ok_cb then
            log("SBB observe handler error=" .. tostring(err_cb))
        end
    end
    local ok, pre_id = pcall(RegisterHook, SBB_OBSERVE_FUNC_PATH, sbb_hook_callback)
    if ok then
        sbb_hook_registered = true
        log("SBB blueprint terminal hook registered (id=" .. tostring(pre_id) .. ")")
        return true
    end
    if not sbb_hook_retry_scheduled then
        sbb_hook_retry_scheduled = true
        local retry_ok = schedule_delayed(2000, function()
            sbb_hook_retry_scheduled = false
            try_register_sbb_hook()
        end)
        if not retry_ok then
            sbb_hook_retry_scheduled = false
            log("SBB hook retry scheduler unavailable error=" .. tostring(pre_id))
        end
    end
    return false
end

local otomo_observers_registered = {}
local function try_register_otomo_observers()
    if type(NotifyOnNewObject) ~= "function" then return end
    local all_ok = true
    for _, class_path in ipairs(OTOMO_ACTION_CLASS_PATHS) do
        if not otomo_observers_registered[class_path] then
            local ok, err = pcall(NotifyOnNewObject, class_path, function(context)
                local obj = unwrap(context)
                if obj ~= nil and is_valid_object(obj) then
                    mark_otomo_yield(object_name(obj))
                end
            end)
            if ok then
                otomo_observers_registered[class_path] = true
                log("otomo action observer registered: " .. class_path)
            else
                all_ok = false
                dlog("otomo action observer pending " .. class_path .. " err=" .. tostring(err))
            end
        end
    end
    if not all_ok then
        schedule_delayed(3000, try_register_otomo_observers)
    end
end

local function register_hooks()
    try_register_otomo_observers()
    register_ui_stack_observer()
    if type(NotifyOnNewObject) == "function" then
        local ok, err = pcall(
            NotifyOnNewObject,
            "/Script/Pal.PalBuildObject",
            function(context)
                local ok_cb, error_cb = pcall(on_new_build_object, context)
                if not ok_cb then
                    log("notify handler error=" .. tostring(error_cb))
                end
            end
        )
        if ok then
            dlog("observer registered (/Script/Pal.PalBuildObject)")
        else
            log("observer registration failed error=" .. tostring(err))
        end
    else
        log("NotifyOnNewObject unavailable in this UE4SS build")
    end

    if type(RegisterHook) ~= "function" then
        log("RegisterHook unavailable in this UE4SS build")
        return
    end

    local ok_state, state_err = pcall(
        RegisterHook,
        "/Script/Pal.PalBuildObject:OnRep_CurrentState",
        function() end,
        function(context)
            local ok_cb, error_cb = pcall(on_state_changed, context)
            if not ok_cb then
                log("state hook error=" .. tostring(error_cb))
            end
        end
    )
    if ok_state then
        dlog("state hook registered (PalBuildObject:OnRep_CurrentState)")
    else
        log("state hook registration failed error=" .. tostring(state_err))
    end

    local ok_possess, possess_err = pcall(
        RegisterHook,
        "/Script/Engine.PlayerController:ServerAcknowledgePossession",
        function()
            terminal_gate.clear("world")
            active_claims = 0
            capsule_hijack_owner = nil
            sbb_resume_pending = {}
            for key in pairs(completed_actors) do
                completed_actors[key] = nil
            end
            for key in pairs(abandoned_actors) do
                abandoned_actors[key] = nil
            end
            for key in pairs(inflight) do
                inflight[key] = nil
            end
            for key in pairs(active_client_controls) do
                active_client_controls[key] = nil
            end
            for key in pairs(sbb_terminal_ghosts) do
                sbb_terminal_ghosts[key] = nil
            end
            if clear_open_ui_hook ~= nil then clear_open_ui_hook() end
            dlog("possession hook: entering world, caches cleared")
            try_register_sbb_hook()
            schedule_sweeps()
        end
    )
    if ok_possess then
        dlog("possession hook registered "
            .. "(PlayerController:ServerAcknowledgePossession)")
    else
        log("possession hook registration failed error="
            .. tostring(possess_err))
    end

    -- Log only (no return value!): the stock client handler must run normally
    -- so it can register / resolve the RequestIDs that the stock interaction
    -- code itself creates.
    local ok_work, work_err = pcall(
        RegisterHook,
        "/Script/Pal.PalNetworkWorkProgressComponent:ReceiveStartPlayerWork_ToRequestClient",
        function(context, request_id, result)
            local ok_cb, error_cb = pcall(on_player_work_result, context, request_id, result)
            if not ok_cb then
                log("work-result hook error=" .. tostring(error_cb))
            end
        end
    )
    if ok_work then
        dlog("player-work result logger registered "
            .. "(PalNetworkWorkProgressComponent:ReceiveStartPlayerWork_ToRequestClient)")
    else
        log("player-work result hook registration failed error="
            .. tostring(work_err))
    end

    -- [v1.12.6] Event-driven MOF sync from UI close lifecycle (no recurring timer).
    local ok_ui_close, ui_close_err = pcall(
        RegisterHook,
        "/Script/Pal.PalUserWidgetStackableUI:Close",
        function() end,
        function(context)
            if remove_open_ui_hook ~= nil then
                local ok_r, err_r = pcall(remove_open_ui_hook, context)
                if not ok_r then dlog("UI.Close remove open-widget error=" .. tostring(err_r)) end
            end
            if mof_sync_from_event ~= nil then
                local ok_s, err_s = pcall(mof_sync_from_event, "UI.Close")
                if not ok_s then dlog("MOF UI-close sync error=" .. tostring(err_s)) end
            end
        end
    )
    if ok_ui_close then
        dlog("MOF UI-close sync hook registered")
    else
        dlog("MOF UI-close sync hook unavailable: " .. tostring(ui_close_err))
    end

    try_register_sbb_hook()
end


-- ============================================================================
-- [v1.12.2] Mod Options Framework (MOF / PalModOptions, API v1) live client
--   - Single-file embedded official pmo_json codec (no require / package.path).
--   - Publishes schema manifest via official shared-variable keys. Never writes
--     `Values` or `Generation` (owned by MOF, so hot reload never resets user
--     settings; before MOF publishes Values we fall back to its INI file).
--   - Polls Generation every 50 ms; Apply increments Generation and updates
--     `Values` -> applied within <=50 ms without restarting the mod.
-- ============================================================================
local mof_json = (function()
-- Mod Options Framework JSON codec.
-- Deliberately data-only: it never evaluates Lua source.

local json = {}

local function encode_string(value)
    local escapes = {
        ['"'] = '\\"',
        ['\\'] = '\\\\',
        ['\b'] = '\\b',
        ['\f'] = '\\f',
        ['\n'] = '\\n',
        ['\r'] = '\\r',
        ['\t'] = '\\t',
    }
    return '"' .. value:gsub('[%z\1-\31\\"]', function(character)
        return escapes[character] or string.format("\\u%04x", character:byte())
    end) .. '"'
end

local function is_array(value)
    local count = 0
    for key, _ in pairs(value) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then
            return false
        end
        count = math.max(count, key)
    end
    for index = 1, count do
        if value[index] == nil then
            return false
        end
    end
    return true, count
end

local function encode_value(value, stack)
    local value_type = type(value)
    if value == nil then
        return "null"
    elseif value_type == "boolean" then
        return value and "true" or "false"
    elseif value_type == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            error("cannot encode a non-finite number")
        end
        return string.format("%.17g", value)
    elseif value_type == "string" then
        return encode_string(value)
    elseif value_type ~= "table" then
        error("cannot encode JSON value of type " .. value_type)
    end

    if stack[value] then
        error("cannot encode a cyclic table")
    end
    stack[value] = true
    local array, count = is_array(value)
    local parts = {}
    if array then
        for index = 1, count do
            parts[index] = encode_value(value[index], stack)
        end
        stack[value] = nil
        return "[" .. table.concat(parts, ",") .. "]"
    end

    local keys = {}
    for key, _ in pairs(value) do
        if type(key) ~= "string" then
            error("JSON object keys must be strings")
        end
        table.insert(keys, key)
    end
    table.sort(keys)
    for index, key in ipairs(keys) do
        parts[index] = encode_string(key) .. ":" .. encode_value(value[key], stack)
    end
    stack[value] = nil
    return "{" .. table.concat(parts, ",") .. "}"
end

function json.encode(value)
    return encode_value(value, {})
end

local function utf8_character(codepoint)
    if codepoint <= 0x7f then
        return string.char(codepoint)
    elseif codepoint <= 0x7ff then
        return string.char(
            0xc0 + math.floor(codepoint / 0x40),
            0x80 + codepoint % 0x40
        )
    elseif codepoint <= 0xffff then
        return string.char(
            0xe0 + math.floor(codepoint / 0x1000),
            0x80 + math.floor(codepoint / 0x40) % 0x40,
            0x80 + codepoint % 0x40
        )
    elseif codepoint <= 0x10ffff then
        return string.char(
            0xf0 + math.floor(codepoint / 0x40000),
            0x80 + math.floor(codepoint / 0x1000) % 0x40,
            0x80 + math.floor(codepoint / 0x40) % 0x40,
            0x80 + codepoint % 0x40
        )
    end
    error("invalid Unicode codepoint")
end

local function decoder(source)
    return {
        source = source,
        index = 1,
        length = #source,
    }
end

local function skip_whitespace(state)
    local _, finish = state.source:find("^[ \t\r\n]*", state.index)
    state.index = (finish or state.index - 1) + 1
end

local parse_value

local function parse_string(state)
    if state.source:sub(state.index, state.index) ~= '"' then
        error("expected JSON string at byte " .. state.index)
    end
    state.index = state.index + 1
    local parts = {}
    local start = state.index
    while state.index <= state.length do
        local character = state.source:sub(state.index, state.index)
        if character == '"' then
            table.insert(parts, state.source:sub(start, state.index - 1))
            state.index = state.index + 1
            return table.concat(parts)
        elseif character == "\\" then
            table.insert(parts, state.source:sub(start, state.index - 1))
            local escape = state.source:sub(state.index + 1, state.index + 1)
            local simple = {
                ['"'] = '"',
                ['\\'] = '\\',
                ['/'] = '/',
                b = '\b',
                f = '\f',
                n = '\n',
                r = '\r',
                t = '\t',
            }
            if simple[escape] ~= nil then
                table.insert(parts, simple[escape])
                state.index = state.index + 2
            elseif escape == "u" then
                local hex = state.source:sub(state.index + 2, state.index + 5)
                if not hex:match("^%x%x%x%x$") then
                    error("invalid Unicode escape at byte " .. state.index)
                end
                local codepoint = tonumber(hex, 16)
                state.index = state.index + 6
                if codepoint >= 0xd800 and codepoint <= 0xdbff
                    and state.source:sub(state.index, state.index + 1) == "\\u" then
                    local low_hex = state.source:sub(state.index + 2, state.index + 5)
                    local low = low_hex:match("^%x%x%x%x$") and tonumber(low_hex, 16) or nil
                    if low ~= nil and low >= 0xdc00 and low <= 0xdfff then
                        codepoint = 0x10000 + (codepoint - 0xd800) * 0x400 + (low - 0xdc00)
                        state.index = state.index + 6
                    end
                end
                table.insert(parts, utf8_character(codepoint))
            else
                error("invalid escape at byte " .. state.index)
            end
            start = state.index
        elseif character:byte() < 32 then
            error("control character in JSON string at byte " .. state.index)
        else
            state.index = state.index + 1
        end
    end
    error("unterminated JSON string")
end

local function parse_number(state)
    local token = state.source:sub(state.index):match(
        "^-?%d+%.?%d*[eE]?[+-]?%d*"
    )
    local value = token ~= nil and tonumber(token) or nil
    if value == nil or token == "" then
        error("invalid JSON number at byte " .. state.index)
    end
    state.index = state.index + #token
    return value
end

local function parse_array(state)
    state.index = state.index + 1
    skip_whitespace(state)
    local result = {}
    if state.source:sub(state.index, state.index) == "]" then
        state.index = state.index + 1
        return result
    end
    while true do
        table.insert(result, parse_value(state))
        skip_whitespace(state)
        local character = state.source:sub(state.index, state.index)
        if character == "]" then
            state.index = state.index + 1
            return result
        elseif character ~= "," then
            error("expected ',' or ']' at byte " .. state.index)
        end
        state.index = state.index + 1
        skip_whitespace(state)
    end
end

local function parse_object(state)
    state.index = state.index + 1
    skip_whitespace(state)
    local result = {}
    if state.source:sub(state.index, state.index) == "}" then
        state.index = state.index + 1
        return result
    end
    while true do
        local key = parse_string(state)
        skip_whitespace(state)
        if state.source:sub(state.index, state.index) ~= ":" then
            error("expected ':' at byte " .. state.index)
        end
        state.index = state.index + 1
        skip_whitespace(state)
        result[key] = parse_value(state)
        skip_whitespace(state)
        local character = state.source:sub(state.index, state.index)
        if character == "}" then
            state.index = state.index + 1
            return result
        elseif character ~= "," then
            error("expected ',' or '}' at byte " .. state.index)
        end
        state.index = state.index + 1
        skip_whitespace(state)
    end
end

parse_value = function(state)
    skip_whitespace(state)
    local character = state.source:sub(state.index, state.index)
    if character == '"' then
        return parse_string(state)
    elseif character == "{" then
        return parse_object(state)
    elseif character == "[" then
        return parse_array(state)
    elseif character == "-" or character:match("%d") then
        return parse_number(state)
    elseif state.source:sub(state.index, state.index + 3) == "true" then
        state.index = state.index + 4
        return true
    elseif state.source:sub(state.index, state.index + 4) == "false" then
        state.index = state.index + 5
        return false
    elseif state.source:sub(state.index, state.index + 3) == "null" then
        state.index = state.index + 4
        return nil
    end
    error("unexpected JSON token at byte " .. state.index)
end

function json.decode(source)
    if type(source) ~= "string" then
        error("JSON source must be a string")
    end
    local state = decoder(source)
    local value = parse_value(state)
    skip_whitespace(state)
    if state.index <= state.length then
        error("trailing JSON data at byte " .. state.index)
    end
    return value
end

return json
end)()

local function mof_shared_get(key)
    if ModRef == nil then return nil end
    local ok, value = pcall(function() return ModRef:GetSharedVariable(key) end)
    if ok then return value end
    return nil
end

local function mof_registry_contains(registry, id)
    for item in tostring(registry or ""):gmatch("[^\r\n]+") do
        if item == id then return true end
    end
    return false
end

local function mof_localized(zh_hans, en, zh_hant, ja)
    return {
        ["zh-Hans"] = zh_hans,
        ["zh-Hant"] = zh_hant or zh_hans,
        en = en,
        ja = ja or en,
    }
end

local function mof_build_schema()
    local manual_opt = {
        key = "manual_terminal_enabled",
        type = "boolean",
        label = "手动放置终端也自动建造",
        labels = mof_localized("手动放置终端也自动建造", "Auto-build manual terminals", "手動放置終端也自動建造", "手動設置ターミナルも自動建築"),
        default = false,
        description = "默认关（仅建 SBB 终端）；开启后手动放置的终端也自动建。",
        descriptions = mof_localized(
            "默认关（仅建 SBB 终端）；开启后手动放置的终端也自动建。",
            "Off: SBB only. On: also build manual terminals.",
            "預設關（僅建 SBB 終端）；開啟後手動放置的終端也自動建。",
            "オフ: SBB端末のみ。オン: 手動設置も自動建築。"
        ),
    }
    local delay_opt = {
        key = "external_resume_delay_ms",
        type = "integer",
        label = "外部打断后续建延时（毫秒）",
        labels = mof_localized("外部打断后续建延时（毫秒）", "Resume delay after interrupt (ms)", "外部打斷後續建延時（毫秒）", "中断後の再開遅延(ms)"),
        default = 1200,
        minimum = MOF_DELAY_MIN_MS,
        maximum = MOF_DELAY_MAX_MS,
        step = 10,
        description = "打断后续建延时毫秒（默认1200，150-60000）。召唤让行优先。",
        descriptions = mof_localized(
            "打断后续建延时毫秒（默认1200，150-60000）。召唤让行优先。",
            "Delay ms (default 1200, 150-60000). Summon yield first.",
            "打斷後續建延時毫秒（預設1200，150-60000）。召唤让行优先。",
            "待機ms（既定1200、150-60000）。召唤優先。"
        ),
    }
    local help = {
        sbb_sync={"单机和联机均等待终端可用后再提交。单机与房主保留快速完工。","Wait for a usable terminal in all modes. Hosts retain fast completion."},
        sbb_buffer_ms={"终端建成后额外等待 0～3000 毫秒。网络延迟高时可调大。","Wait 0–3000 ms after completion. Increase for slow servers."},
        sbb_timeout_s={"从暂停时开始计时，到期自动恢复队列。可设 10～120 秒。","Resume the queue after the selected limit (10–120 s)."},
        sbb_retry={"追踪因打断或失败结束后，尝试重新接管未完成的终端。","Try tracking unfinished blueprint terminals again after interruptions."},
        sbb_notify={"在游戏内显示蓝图队列暂停、恢复和等待超时消息。","Show pause, resume and timeout notifications."},
        sbb_limit_hint={"开启状态提示后，每次进入世界首次等待时提醒原版 10 件上限。","With messages on, remind once per world about the default limit of 10."},
        itb_debug={"在 UE4SS.log 记录详细追踪信息，排查问题时开启。","Log detailed tracking information to UE4SS.log for troubleshooting."},
    }
    local options = {manual_opt,delay_opt}
    for _,spec in ipairs(terminal_gate.options) do
        local kind = spec[5] and "integer" or "boolean"
        options[#options+1] = {
            key=spec[1], type=kind, default=spec[2], label=spec[3],
            labels=mof_localized(spec[3],spec[4]),
            description=help[spec[1]][1], descriptions=mof_localized(table.unpack(help[spec[1]])),
            minimum=spec[5],maximum=spec[6],step=spec[7]
        }
    end
    return {
        api = 1,
        id = MOF_SCHEMA_ID,
        mod_folder = "InstantTerminalBuild",
        title = "即时终端建造（ITB）",
        titles = mof_localized("即时终端建造（ITB）", "Instant Terminal Build", "即時終端建造（ITB）", "Instant Terminal Build"),
        description = "点击应用后同步设置。等待时限和缓冲用于下一次终端建造。",
        descriptions = mof_localized(
            "点击应用后同步设置。等待时限和缓冲用于下一次终端建造。",
            "Apply to sync. Timeout and buffer changes affect the next terminal.",
            "按套用後同步，等待時限和緩衝用於下次建造。",
            "適用後に同期。待機時間の変更は次回の端末建築から有効です。"
        ),
        version = 1,
        apply_mode = "event",
        options = options,
    }
end

local function mof_normalize_values(raw)
    local out = {
        manual_terminal_enabled = mof_settings.manual_terminal_enabled,
        external_resume_delay_ms = get_external_resume_delay_ms(),
    }
    terminal_gate.copy(out,type(raw) == "table" and raw or {})
    if type(raw) ~= "table" then return out end
    if type(raw.manual_terminal_enabled) == "boolean" then
        out.manual_terminal_enabled = raw.manual_terminal_enabled
    end
    local d = tonumber(raw.external_resume_delay_ms)
    if d ~= nil and d == d and d ~= math.huge and d ~= -math.huge then
        d = math.floor(d)
        if d < MOF_DELAY_MIN_MS then d = MOF_DELAY_MIN_MS end
        if d > MOF_DELAY_MAX_MS then d = MOF_DELAY_MAX_MS end
        out.external_resume_delay_ms = d
    end
    return out
end

local function mof_read_ini_values(config_dir)
    if type(config_dir) ~= "string" or config_dir == "" then return nil end
    local file = io.open(config_dir .. "\\" .. MOF_SCHEMA_ID .. ".ini", "r")
    if file == nil then return nil end
    local values = {}
    for line in file:lines() do
        local key, encoded = line:match("^([A-Za-z0-9_.-]+)=(.*)$")
        if key ~= nil and encoded ~= nil then
            local ok, decoded = pcall(mof_json.decode, encoded)
            if ok then values[key] = decoded end
        end
    end
    file:close()
    return mof_normalize_values(values)
end

local function mof_apply_values(values, reason)
    local normalized = mof_normalize_values(values)
    local prev_manual = mof_settings.manual_terminal_enabled
    local prev_delay = mof_settings.external_resume_delay_ms
    mof_settings.manual_terminal_enabled = normalized.manual_terminal_enabled
    mof_settings.external_resume_delay_ms = normalized.external_resume_delay_ms

    local gate_changed = terminal_gate.diff(normalized,mof_settings)
    terminal_gate.copy(mof_settings,normalized)
    DEBUG = mof_settings.itb_debug
    if not mof_settings.sbb_sync then terminal_gate.clear("disabled") end
    local changed = gate_changed or (prev_manual ~= normalized.manual_terminal_enabled)
        or (prev_delay ~= normalized.external_resume_delay_ms)
    if changed or reason == "MOF startup" or reason == "MOF ini-preload" or reason == "local-json startup" then
        log(string.format(
            "settings applied (%s): manual_terminal_enabled=%s external_resume_delay_ms=%dms",
            tostring(reason), tostring(mof_settings.manual_terminal_enabled),
            get_external_resume_delay_ms()
        ))
    end

    -- Defer stop / sweep side effects off the calling event stack (20 ms game-thread
    -- timer, coalesced so rapid triggers share one pass on the latest settings).
    if changed or reason == "MOF startup" then
        if not mof_manual_side_effect_pending then
            mof_manual_side_effect_pending = true
            schedule_delayed(20, function()
                mof_manual_side_effect_pending = false
                if not mof_settings.manual_terminal_enabled then
                    local to_stop = {}
                    for address, entry in pairs(active_client_controls) do
                        if entry ~= nil and entry.is_sbb ~= true and type(entry.stop) == "function" then
                            to_stop[#to_stop + 1] = entry.stop
                        end
                    end
                    for _, stop_fn in ipairs(to_stop) do
                        local ok_stop, err_stop = pcall(stop_fn, "manual terminal disabled by MOF")
                        if not ok_stop then log("MOF manual-stop error=" .. tostring(err_stop)) end
                    end
                else
                    -- [v1.12.9] Re-enabling manual terminals revives manual ghosts
                    -- that previously hit a give-up valve, so Apply ON sees them now.
                    for address in pairs(abandoned_actors) do
                        if sbb_terminal_ghosts[address] == nil then
                            abandoned_actors[address] = nil
                        end
                    end
                    local ok_sw, err_sw = pcall(sweep_terminals, "MOF.ManualImmediate")
                    if not ok_sw then log("MOF immediate sweep error=" .. tostring(err_sw)) end
                end
            end)
        end
    end
end

-- [v1.12.7] SBB-style local JSON configuration (MOF is optional, never required).
-- Mirrors SBB's BlueprintResearch.modconfig.json + persist_mod_options_values model:
--   * Local JSON lives at <ModDir>/InstantTerminalBuild.json (mod root, outside Scripts/).
--   * Startup always loads local JSON first as the standalone baseline.
--   * MOF enabled (register_when_ready succeeds): MOF drives settings, and accepted
--     MOF values are mirrored back to local JSON on startup and on each new Apply
--     generation so removing/disabling MOF never restores stale values.
--   * MOF absent / disabled / registration failed: local JSON drives settings and
--     hot-reloads on ITB-owned events plus a local-only 1s content check (this local
--     timer never touches MOF shared variables and never runs while MOF owns values).
local LocalJson = {
    mode = "pending", -- "pending" (startup window), "mof" (MOF owns), "local" (JSON owns)
    active_path = nil,
    last_raw = nil,
    last_bad_raw = nil,
    valid_values = nil,
    ensured = false,
    watcher_running = false,
    last_event_check_clock = -100,
    write_warned = false,
}

local LOCAL_JSON_FILENAME = "InstantTerminalBuild.json"
local LOCAL_JSON_README =
    "MOF未安装或未启用时读取本文件；MOF启用时使用MOF并自动把MOF的值同步回本文件。"
    .. "manual_terminal_enabled: 是否也自动建造手动放置的终端(true/false，默认false)；"
    .. "external_resume_delay_ms: 外部打断后续建延时毫秒(整数150-60000，默认1200；召唤让行优先)。"
local LOCAL_JSON_EVENT_MIN_INTERVAL_S = 0.25
local LOCAL_JSON_TIMER_INTERVAL_MS = 1000

local function local_json_clean_for_decode(raw)
    local cleaned = raw:gsub("^\239\187\191", "") -- tolerate UTF-8 BOM (Notepad)
    local out = {}
    for raw_line in (cleaned .. "\n"):gmatch("([^\n]*)\n") do
        local cleaned_line = raw_line:gsub("\r$", "")
        if not cleaned_line:match("^%s*//") then -- tolerate full-line // comments
            out[#out + 1] = cleaned_line
        end
    end
    local joined = table.concat(out, "\n")
    return (joined:gsub(",%s*([}%]])", "%1")) -- tolerate trailing commas
end

local function local_json_format_text(values)
    local data = terminal_gate.copy({
        _readme = LOCAL_JSON_README,
        manual_terminal_enabled = values.manual_terminal_enabled,
        external_resume_delay_ms = values.external_resume_delay_ms,
    },values)
    return mof_json.encode(data) .. "\n"
end

local function local_json_candidate_paths()
    local paths = {}
    local seen = {}
    local function add(p)
        if type(p) == "string" and p ~= "" and not seen[p] then
            seen[p] = true
            paths[#paths + 1] = p
        end
    end
    local ok, info = pcall(function()
        if debug ~= nil and type(debug.getinfo) == "function" then
            return debug.getinfo(1, "S")
        end
        return nil
    end)
    if ok and type(info) == "table" and type(info.source) == "string" then
        local src = info.source:gsub("^@", "")
        local script_dir = src:match("^(.*)[/\\][^/\\]+$")
        if script_dir ~= nil and script_dir:match("[/\\]Scripts$") then
            local mod_dir = script_dir:gsub("[/\\]Scripts$", "")
            add(mod_dir .. "\\" .. LOCAL_JSON_FILENAME)
        end
    end
    add(".\\Mods\\InstantTerminalBuild\\" .. LOCAL_JSON_FILENAME)
    return paths
end

local function local_json_read_raw(path)
    if type(path) ~= "string" or path == "" then return nil end
    local ok, handle = pcall(io.open, path, "rb")
    if not ok or handle == nil then return nil end
    local ok_read, content = pcall(function() return handle:read("*a") end)
    pcall(function() handle:close() end)
    if not ok_read or type(content) ~= "string" then return nil end
    return content
end

local function local_json_write_file(path, content)
    -- Atomic-style temp write + verify + replace (same idea as SBB FileSystem.atomic_write),
    -- outside Scripts/ and only on file creation or MOF startup/new-generation Apply.
    local tmp_path = path .. ".tmp"
    local ok_w, err_w = pcall(function()
        local f = io.open(tmp_path, "wb")
        if f == nil then error("cannot open tmp file for writing") end
        f:write(content)
        f:close()
    end)
    if not ok_w then
        pcall(os.remove, tmp_path)
        return false, tostring(err_w)
    end
    if local_json_read_raw(tmp_path) ~= content then
        pcall(os.remove, tmp_path)
        return false, "temporary file verification failed"
    end
    local ok_ren_call, ren_res = pcall(os.rename, tmp_path, path)
    local renamed = ok_ren_call and (ren_res == true or ren_res == 0)
    if not renamed then
        -- Windows os.rename does not overwrite existing destination reliably.
        local ok_direct = pcall(function()
            local f = io.open(path, "wb")
            if f == nil then error("cannot open destination for overwrite") end
            f:write(content)
            f:close()
        end)
        pcall(os.remove, tmp_path)
        if not ok_direct then return false, "rename and direct write failed" end
    end
    return true, nil
end

local function local_json_parse_and_validate(raw)
    local ok_dec, decoded = pcall(mof_json.decode, local_json_clean_for_decode(raw))
    if not ok_dec or type(decoded) ~= "table" then
        return nil, "JSON syntax error: " .. tostring(decoded)
    end
    -- Accept plain scalar values; also tolerate SBB-style { "live": value } entries.
    local manual = decoded.manual_terminal_enabled
    if type(manual) == "table" and manual.live ~= nil then manual = manual.live end
    if manual ~= nil and type(manual) ~= "boolean" then
        return nil, "manual_terminal_enabled must be true or false (boolean)"
    end

    local delay = decoded.external_resume_delay_ms
    if type(delay) == "table" and delay.live ~= nil then delay = delay.live end
    if delay ~= nil then
        if type(delay) ~= "number" or delay ~= delay or delay == math.huge or delay == -math.huge then
            return nil, "external_resume_delay_ms must be a finite number"
        end
    end

    if manual == nil then manual = false end
    if delay == nil then delay = CLIENT_EXTERNAL_DROP_RESUME_MS end
    local normalized = mof_normalize_values({
        manual_terminal_enabled = manual,
        external_resume_delay_ms = delay,
    })
    return terminal_gate.copy(normalized,decoded), nil
end

function LocalJson.resolve_existing_or_default_path()
    local candidates = local_json_candidate_paths()
    for _, path in ipairs(candidates) do
        local raw = local_json_read_raw(path)
        if raw ~= nil then
            return path, raw, false
        end
    end
    return candidates[1], nil, false
end

function LocalJson.load_startup()
    local path, raw, _ = LocalJson.resolve_existing_or_default_path()
    LocalJson.active_path = path
    LocalJson.ensured = true
    if raw == nil then
        local defaults_text = local_json_format_text({
            manual_terminal_enabled = false,
            external_resume_delay_ms = CLIENT_EXTERNAL_DROP_RESUME_MS,
        })
        local ok_w, err_w = local_json_write_file(path, defaults_text)
        if ok_w then
            raw = defaults_text
            LocalJson.last_raw = defaults_text
            log("Local JSON created default settings file: " .. tostring(path))
        else
            log("Local JSON could not create default file at " .. tostring(path)
                .. " (" .. tostring(err_w) .. "); using built-in defaults until writable")
            local parsed, _ = local_json_parse_and_validate(defaults_text)
            LocalJson.valid_values = parsed
            mof_apply_values(parsed or {}, "local-json startup")
            return
        end
    end
    LocalJson.apply_raw(raw, "local-json startup", true)
end

function LocalJson.apply_raw(raw, reason, force_apply)
    local values, err = local_json_parse_and_validate(raw)
    if values == nil then
        if raw ~= LocalJson.last_bad_raw then
            LocalJson.last_bad_raw = raw
            log(string.format(
                "Local JSON invalid (%s) at %s; keeping previous settings (manual=%s, delay=%dms)",
                tostring(err), tostring(LocalJson.active_path),
                tostring(mof_settings.manual_terminal_enabled), get_external_resume_delay_ms()
            ))
        end
        return false
    end
    LocalJson.last_bad_raw = nil
    LocalJson.last_raw = raw
    LocalJson.valid_values = values
    if force_apply or terminal_gate.diff(values,mof_settings) or values.manual_terminal_enabled ~= mof_settings.manual_terminal_enabled
        or values.external_resume_delay_ms ~= mof_settings.external_resume_delay_ms then
        mof_apply_values(values, reason)
    end
    return true
end

-- SBB persist_mod_options_values equivalent: mirror accepted MOF values into the
-- user-facing local JSON so removing/disabling MOF never restores stale values.
-- Called ONLY on MOF startup reconciliation and from Client.sync apply_callback
-- (which only fires on a new MOF generation), never on unchanged hot paths.
function LocalJson.persist_mof_values(mof_values)
    if LocalJson.active_path == nil then return false end
    local normalized = mof_normalize_values(mof_values)
    -- Normalization fills missing defaults, so also check what is on disk.
    local complete = true
    for _,spec in ipairs(terminal_gate.options) do
        if not (LocalJson.last_raw or ""):find('"'..spec[1]..'"%s*:') then
            complete = false
            break
        end
    end
    if complete and LocalJson.valid_values ~= nil
        and not terminal_gate.diff(LocalJson.valid_values,normalized)
        and LocalJson.valid_values.manual_terminal_enabled == normalized.manual_terminal_enabled
        and LocalJson.valid_values.external_resume_delay_ms == normalized.external_resume_delay_ms then
        return true -- already mirrored; zero disk writes
    end
    local content = local_json_format_text(normalized)
    local ok_w, err_w = local_json_write_file(LocalJson.active_path, content)
    if not ok_w then
        if not LocalJson.write_warned then
            LocalJson.write_warned = true
            log("Local JSON mirror write failed at " .. tostring(LocalJson.active_path)
                .. " error=" .. tostring(err_w))
        end
        return false
    end
    LocalJson.last_raw = content
    LocalJson.last_bad_raw = nil
    LocalJson.valid_values = normalized
    log(string.format(
        "Local JSON mirrored MOF values: manual_terminal_enabled=%s external_resume_delay_ms=%dms",
        tostring(normalized.manual_terminal_enabled), normalized.external_resume_delay_ms
    ))
    return true
end

-- initial_values for MOF: ONLY known option keys, integer aligned to step=10 from
-- minimum=150 so MOF normalize_schema never rejects the manifest (155 -> 160).
function LocalJson.mof_initial_values()
    local v = LocalJson.valid_values or {
        manual_terminal_enabled = false,
        external_resume_delay_ms = CLIENT_EXTERNAL_DROP_RESUME_MS,
    }
    local d = tonumber(v.external_resume_delay_ms) or CLIENT_EXTERNAL_DROP_RESUME_MS
    d = math.floor(d + 0.5)
    if d < MOF_DELAY_MIN_MS then d = MOF_DELAY_MIN_MS end
    if d > MOF_DELAY_MAX_MS then d = MOF_DELAY_MAX_MS end
    local step = 10
    d = MOF_DELAY_MIN_MS + math.floor((d - MOF_DELAY_MIN_MS) / step + 0.5) * step
    if d > MOF_DELAY_MAX_MS then d = MOF_DELAY_MAX_MS end
    return terminal_gate.copy({
        manual_terminal_enabled = v.manual_terminal_enabled == true,
        external_resume_delay_ms = d,
    },v)
end

function LocalJson.check_now(reason)
    if LocalJson.mode ~= "local" then return false end
    local now = os.clock()
    if reason ~= "timer" then
        if now - LocalJson.last_event_check_clock < LOCAL_JSON_EVENT_MIN_INTERVAL_S then
            return false
        end
        LocalJson.last_event_check_clock = now
    end
    local raw = local_json_read_raw(LocalJson.active_path)
    if raw == nil then
        -- File briefly missing (e.g. editor mid-save) or created later elsewhere:
        -- keep last good settings; never reset unexpectedly.
        return false
    end
    if raw == LocalJson.last_raw then return true end
    return LocalJson.apply_raw(raw, "local-json reload", false)
end

function LocalJson.enter_mof_mode()
    LocalJson.mode = "mof"
    -- Any running local JSON watcher self-terminates on its next tick (mode ~= "local").
end

function LocalJson.enter_local_mode(reason_tag)
    if LocalJson.mode == "local" then return end
    LocalJson.mode = "local"
    -- Re-read file fresh (user may have edited it during the startup retry window).
    if LocalJson.active_path ~= nil then
        local raw = local_json_read_raw(LocalJson.active_path)
        if raw ~= nil and raw ~= LocalJson.last_raw then
            LocalJson.apply_raw(raw, "local-json reload(" .. tostring(reason_tag) .. ")", true)
        else
            log(string.format(
                "Local JSON active (%s): path=%s manual_terminal_enabled=%s external_resume_delay_ms=%dms",
                tostring(reason_tag), tostring(LocalJson.active_path),
                tostring(mof_settings.manual_terminal_enabled), get_external_resume_delay_ms()
            ))
        end
    end
    if not LocalJson.watcher_running and type(ExecuteInGameThreadWithDelay) == "function" then
        LocalJson.watcher_running = true
        local function tick()
            if LocalJson.mode ~= "local" then
                LocalJson.watcher_running = false
                log("Local JSON 1s file watcher stopped (MOF now owns settings)")
                return
            end
            LocalJson.check_now("timer")
            pcall(ExecuteInGameThreadWithDelay, LOCAL_JSON_TIMER_INTERVAL_MS, tick)
        end
        pcall(ExecuteInGameThreadWithDelay, LOCAL_JSON_TIMER_INTERVAL_MS, tick)
    end
end

-- [v1.12.6] Official Mod Options Framework integration (API v1).
-- Uses the official DeveloperSDK files bundled in Scripts/:
--   require("PalModOptionsClient") -> Client.register_when_ready / Client.sync
--   (PalModOptionsClient.lua itself requires pmo_json from this Scripts folder).
-- Per DEVELOPER_API.md: NO recurring settings timer / loop / poll, and NO
-- cross-session liveness monitor. ITB never writes another mod's Manifest/Registry.
local mof_client_ok, mof_client = pcall(require, "PalModOptionsClient")
if not mof_client_ok or type(mof_client) ~= "table" then
    log("MOF official client SDK unavailable (PalModOptionsClient.lua / pmo_json.lua missing?) error="
        .. tostring(mof_client) .. "; standalone defaults/INI only")
    mof_client = nil
end

local mof_client_ready = false
local mof_last_generation = nil
local mof_last_sync_clock = -100
local mof_sync_running = false
local MOF_SYNC_MIN_INTERVAL_S = 0.025

-- Official Client.sync wrapper: called ONLY from ITB-owned gameplay/UI events.
-- Updates ITB's local settings synchronously and defers stop/sweep by 20 ms.
mof_sync_from_event = function(tag)
    if LocalJson.mode == "local" then
        -- In local JSON mode, existing ITB gameplay/UI events trigger an immediate
        -- local JSON check (throttled to 4Hz) without touching MOF at all.
        local ok_local, err_local = pcall(LocalJson.check_now, "event:" .. tostring(tag))
        if not ok_local then log("Local JSON event check error=" .. tostring(err_local)) end
        return false
    end
    if mof_client == nil or not mof_client_ready or mof_client.schema == nil then
        return false
    end
    local now = os.clock()
    if tag ~= "MOF.Apply" and now - mof_last_sync_clock < MOF_SYNC_MIN_INTERVAL_S then return false end
    mof_last_sync_clock = now
    if mof_sync_running then return false end
    mof_sync_running = true
    local ok, err = pcall(function()
        if mof_client.generation() == mof_last_generation and not LocalJson.retry_mirror then return end
        if LocalJson.retry_mirror then
            LocalJson.retry_mirror = not LocalJson.persist_mof_values(mof_client.get())
        end
        local generation, _changed, _values, sync_error = mof_client.sync(
            mof_last_generation,
            function(values, gen)
                mof_apply_values(values, "MOF event:" .. tostring(tag) .. " gen=" .. tostring(gen))
                LocalJson.retry_mirror = not LocalJson.persist_mof_values(values)
                log(string.format("MOF sync %s gen=%s timeout_s=%d buffer_ms=%d mirrored=%s",
                    tag,tostring(gen),mof_settings.sbb_timeout_s,mof_settings.sbb_buffer_ms,
                    tostring(not LocalJson.retry_mirror)))
            end
        )
        if sync_error then error(sync_error) end
        mof_last_generation = generation
    end)
    mof_sync_running = false
    if not ok then log("MOF event sync error=" .. tostring(err)) end
    return ok
end

-- The framework publishes the new generation inside the ESC button event.
-- Defer until all handlers return. Never retain a widget or read pending form values.
function LocalJson.observe_apply()
    if type(ExecuteInGameThreadWithDelay) ~= "function" then return end
    local installed, queued = false, false
    local path = "/Game/Pal/Blueprint/UI/UserInterface/ESCMenu/WBP_MenuESC_Button.WBP_MenuESC_Button_C"
        .. ":BndEvt__WBP_MenuESC_Button_WBP_PalInvisibleButton_K2Node_ComponentBoundEvent_0_CommonButtonBaseClicked__DelegateSignature"
    local function after_click()
        if queued then return end
        queued = true
        local ok, result = pcall(ExecuteInGameThreadWithDelay, 50, function()
            queued = false
            if mof_client_ready then mof_sync_from_event("MOF.Apply") end
        end)
        if not ok or result == false then queued = false end
    end
    local function install()
        if installed then return end
        local ok, hook = pcall(RegisterHook,path,after_click)
        installed = ok and hook ~= false and hook ~= nil
        if installed then log("MOF Apply observer ready") end
    end
    if type(NotifyOnNewObject) == "function" then
        pcall(NotifyOnNewObject,"/Game/Pal/Blueprint/UI/UserInterface/ESCMenu/WBP_MenuESC.WBP_MenuESC_C",
            function()
                if not installed then pcall(ExecuteInGameThreadWithDelay,100,install) end
            end)
    end
    if type(StaticFindObject) == "function" and is_valid_object(StaticFindObject(path)) then install() end
end

local function start_mof_client()
    -- SBB-style: always read local JSON first (creates default file if absent).
    LocalJson.load_startup()

    -- If MOF already published its ConfigDirectory, one-shot preload its saved INI
    -- during the startup window so MOF values win as early as possible (no timer).
    local config_dir = mof_shared_get(MOF_PREFIX .. "ConfigDirectory")
    if type(config_dir) == "string" and config_dir ~= "" then
        local from_ini = mof_read_ini_values(config_dir)
        if from_ini ~= nil then mof_apply_values(from_ini, "MOF ini-preload") end
    end

    if mof_client == nil then
        log("MOF client SDK unavailable; MOF not active -> using local JSON settings")
        LocalJson.enter_local_mode("SDK unavailable")
        return
    end

    local schema = mof_build_schema()
    schema.initial_values = LocalJson.mof_initial_values()
    local queued = mof_client.register_when_ready(schema, function(values, registration_error)
        if values == nil then
            mof_client_ready = false
            log("MOF register_when_ready unavailable (" .. tostring(registration_error)
                .. ") -> MOF not enabled; using local JSON (" .. tostring(LocalJson.active_path) .. ")")
            LocalJson.enter_local_mode("MOF unavailable: " .. tostring(registration_error))
            return
        end
        mof_client_ready = true
        LocalJson.enter_mof_mode()
        mof_last_generation = mof_client.generation()
        mof_last_sync_clock = os.clock()
        mof_apply_values(values, "MOF startup")
        LocalJson.retry_mirror = not LocalJson.persist_mof_values(values)
        local ok, err = pcall(LocalJson.observe_apply)
        if not ok then log("MOF Apply observer unavailable: "..tostring(err)) end
        log("MOF official SDK registered; JSON mirrored="..tostring(not LocalJson.retry_mirror))
    end)
    if not queued then
        log("MOF register_when_ready call returned false: " .. tostring(mof_client.error and mof_client.error() or "unknown"))
        LocalJson.enter_local_mode("register_when_ready rejected")
    else
        log("MOF optional register_when_ready queued (local JSON baseline active; if MOF settles it takes over)")
    end
end


log("v" .. VERSION .. " loaded (TerminalGate host + client, MOF + local JSON)")
register_hooks()
schedule_sweeps()
start_mof_client()
