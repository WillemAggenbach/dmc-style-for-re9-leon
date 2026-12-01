-- dmc_style.lua: a Devil May Cry 5 style rank for RE9 (Leon). Needs the dmc_style plugin
-- (reframework\plugins\dmc_style.dll) for images and sound; assets in reframework\data\dmc_style\.
--
-- Style model (DMC-like): rank 1..7 = D C B A S SS SSS, each with a gauge 0..1. Actions add points (scaled by a
-- variety multiplier that punishes repeats); the gauge drains after a short grace period, faster at high ranks;
-- an empty gauge drops a rank. Damage taken removes ranks in proportion to HP lost (HIT_RANKS_PER_HALF_HP).
-- Read-only towards the game: hooks only observe damage calls, nothing is written.

local RANKS = { "D", "C", "B", "A", "S", "SS", "SSS" }
local CFG_PATH = "dmc_style_config.json"

local cfg = {
    enabled = true,
    scale = 1.0,
    x = 0.75,              -- letter centre, fraction of screen width
    y = 0.24,              -- letter centre, fraction of screen height
    volume = 0.8,
    announcer = true,
    show_points = true,
    pause_detect = true,       -- freeze the meter while the game is paused
    leon_only = true,          -- idle while playing as anyone but Leon (Grace)
    music = true,              -- DMC5 Devil Trigger during the game's battle state
    music_volume = 1.0,
    intense_rank = 5,          -- switch to the chorus loop from this rank (5 = S)
    calm_rank = 3,             -- ...and back to the verses after the rank stays at or below this (3 = B)
    calm_after = 6.0,          -- ...for this many seconds
    -- tuning
    rank_size = { 100, 150, 200, 300, 400, 550, 700 },        -- points to fill each rank's gauge (SS/SSS: a long clean streak)
    -- gauge drained per second once the hold is over: an empty-to-full bar takes ~29 s at D, ~10 s at SSS
    decay = { 0.035, 0.04, 0.05, 0.06, 0.07, 0.085, 0.10 },
    grace = 5.0,                                                -- seconds the gauge holds after gaining points
    idle_hide = 6.0,                                            -- hide the meter after this long at empty D
    damage_rank_loss = 2.0,    -- losing 50% max HP = this many ranks lost
    hit_rank_loss = 0.5,       -- plus this for every separate hit (damage within hit_merge_s counts as one hit)
    hit_merge_s = 2.0,         -- a grab and its bites, or a combo, arrive closer than this
    miss_rank_loss = 0.25,     -- a shot (all pellets of it) that hits no enemy costs this much rank
    taunt_hold_min = 0.3,      -- a taunt only refreshes the gauge hold while its variety multiplier is at least this
    freeze_when_busy = true,   -- no drain while Leon is invincible or in a finisher animation
    freeze_without_enemies = true, -- no drain unless the game's battle state is "Battle" (an enemy engaging Leon)
    finisher_freeze_max = 12,  -- a finisher freeze ends after this long even if no hit landed
    final_rank = true,         -- FINAL RANK card when a fight ends
    show_feed = true,          -- named events with their points under the meter
    session_end_s = 5.0,       -- out of battle this long (game time) = the fight is over
    activate_enemies = 1,      -- the meter shows only once this many enemies are in the fight... (TEMP: 1, user 4 Nov; planned 2)
    engage_window = 15,        -- ...within this many seconds of each other (or one boss, boss_hp)
    -- Gun and explosive hits score by damage: damage_points * (share of the enemy's max HP)^damage_curve, at least
    -- min_hit, times zone_mult and weapon_mult. The curve keeps one-shot hand cannons from dwarfing everything.
    damage_points = 80,
    damage_curve = 0.6,
    -- Damage share is taken against at most this much HP, so tough enemies score like normal ones for the same
    -- damage (first boss cp_C100: 18000 HP; a pistol headshot was < 1% of it and scored the minimum)
    damage_ref_hp = 600,
    boss_hp = 3000,            -- enemies with at least this much max HP count as bosses...
    boss_kill_bonus = 300,     -- ...and killing one adds this (3000 shown) as "Boss Kill"
    min_hit = 6,
    zone_mult = { body = 1.0, head = 1.6 },
    weapon_mult = { pistol = 1.0, shotgun = 1.0, sniper = 1.0, smg = 1.0, handcannon = 1.0, grenade = 1.0, unknown = 1.0 },
    -- Hits from the same weapon on the same enemy this close together count as one action (chainsaw bursts,
    -- shotgun pellets)
    merge_window = 0.3,
    -- Close-quarters moves score a fixed amount (their damage says little about style)
    -- parry_heavy = the chainsaw parry; heavy_melee = the hatchet's strong attack (Damage.Axe_GuardAttack)
    -- parry_gun = the gun parry (dodge + point-blank shot), the rarest and hardest move
    fixed = { melee = 35, heavy_melee = 55, kick = 50, finisher = 90, parry = 150, parry_heavy = 220, parry_gun = 350,
              improvised = 70, taunt = 10, counter = 20, resupply = 5 },
    -- Added when the hit kills (not repeat-penalised); guns use the zone, everything else its kind
    kill_bonus = { body = 40, head = 80, explosive = 60, melee = 60, heavy_melee = 60, kick = 70, finisher = 60,
                   parry = 60, parry_heavy = 60, parry_gun = 100,
                   improvised = 80 },
    switch_bonus = 0.25,       -- first hit with a different weapon than the previous hit: base x (1 + this)
    multikill_window = 0.6,    -- kills this close together count as a multi-kill (grenades, shotgun spread)
    multikill_bonus = 50,      -- per extra kill in the window
    crit_bonus = 30,           -- the game's own critical hit (flag IsCritical, e.g. a 284-damage pistol headshot)
    -- Variety: how often the same weapon (guns and melee weapons) or move (kick, parry...) is among the last
    -- `history` actions picks the multiplier. Criticals (headshots) use a gentler curve, so a weapon you keep
    -- landing criticals with still pays; repeated body shots dry up fast. Kill bonuses take half the penalty.
    repeat_mult = { 1.0, 0.65, 0.42, 0.27, 0.17, 0.1, 0.06 },
    crit_repeat_mult = { 1.0, 0.88, 0.76, 0.66, 0.58, 0.5, 0.44 },
    history = 10,
}

local function load_cfg()
    local ok, data = pcall(json.load_file, CFG_PATH)
    if ok and type(data) == "table" then
        -- only the menu settings persist; tuning always comes from this file
        local PERSIST = { enabled = true, scale = true, x = true, y = true, volume = true, announcer = true,
                          show_points = true, pause_detect = true, damage_rank_loss = true,
                          music = true, music_volume = true, leon_only = true, final_rank = true, show_feed = true,
                          freeze_without_enemies = true }
        for k, v in pairs(data) do
            if PERSIST[k] and type(v) == type(cfg[k]) then cfg[k] = v end
        end
    end
end
local function save_cfg() pcall(json.dump_file, CFG_PATH, cfg) end
load_cfg()

----------------------------------------------------------------------------------------------------------------
-- Assets

local P = nil -- the plugin's table (global dmc_style; nil if the DLL isn't installed), resolved in on_frame
local assets = { loaded = false, err = nil, letter = {}, word = {}, voice = {}, hype = {},
                 fx = { glow = {}, flash = {} } } -- effect sprites from scripts/fx_assets.py

local function load_assets()
    if assets.loaded or not P then return end
    assets.loaded = true
    for i, r in ipairs(RANKS) do
        local id, w, h = P.load_image("img/letter_" .. r .. ".png")
        if not id then assets.err = "missing img/letter_" .. r .. ".png (" .. tostring(w) .. ")" end
        assets.letter[i] = { id = id, w = w, h = h }
        id, w, h = P.load_image("img/word_" .. r .. ".png")
        if not id then assets.err = "missing img/word_" .. r .. ".png (" .. tostring(w) .. ")" end
        assets.word[i] = { id = id, w = w, h = h }
        assets.voice[i] = {}
        for take = 1, 2 do
            local sid = P.load_sound("snd/rank_" .. r .. "_" .. take .. ".wav")
            if sid then table.insert(assets.voice[i], sid) end
        end
    end
    for _, n in ipairs({ "do_better", "nice_one", "jackpot", "showtime" }) do
        assets.hype[n] = P.load_sound("snd/hype_" .. n .. ".wav")
    end
    for i, r in ipairs(RANKS) do
        assets.fx.glow[i] = P.load_image("img/glow_" .. r .. ".png")
        assets.fx.flash[i] = P.load_image("img/flash_" .. r .. ".png")
    end
    for _, n in ipairs({ "ring", "spark", "bar", "noise" }) do assets.fx[n] = P.load_image("img/" .. n .. ".png") end
    if P.blend == nil then P.blend = function() end end -- plugin older than v0.5: no additive blending
    P.load_font("C:/Windows/Fonts/impact.ttf")
end

----------------------------------------------------------------------------------------------------------------
-- Style state

-- True during cutscenes, movies and loading (set by update_pause from app.PauseManager): the meter hides, stops
-- draining and ignores scripted damage.
local in_cutscene = false

local st = {
    rank = 0,           -- 0 = meter hidden/inactive, 1..7 = D..SSS
    gauge = 0.0,
    total = 0,          -- stylish points this encounter
    last_action = -100,
    last_change = -100, -- for animations
    change_dir = 0,     -- +1 rank up, -1 rank down
    history = {},       -- variety keys of recent hits
    kills = {},         -- times of recent kills (multi-kill)
    last_weapon = nil,  -- for the weapon-switch bonus
    voice_take = 1,
    log = {},           -- last events for the menu
}

-- Game clock: advances only while the game is running, so the meter, its timers and the HUD animation all freeze
-- while the game is paused (see the pause detection below on_frame).
local game_t = 0
local function now() return game_t end

local function note(s)
    table.insert(st.log, 1, string.format("%.1f  %s", now(), s))
    if #st.log > 10 then table.remove(st.log) end
end

local function announce(rank)
    if not (P and cfg.announcer) or not st.activated then return end
    st.announced = st.announced or {}
    if st.announced[rank] then return end -- each rank is called out once per fight
    st.announced[rank] = true
    local takes = assets.voice[rank]
    if takes and #takes > 0 then
        P.play(takes[(st.voice_take - 1) % #takes + 1], cfg.volume)
        st.voice_take = st.voice_take + 1
    end
end

local function set_rank(r, dir)
    if r == st.rank then return end
    st.rank = r
    st.change_dir = dir
    st.last_change = now()
    if dir > 0 then announce(r) end
end


----------------------------------------------------------------------------------------------------------------
-- Event names shown in the feed under the meter. Edit freely: {weapon} is replaced by the weapon's name.
local WEAPON_NAMES = {
    pistol = "Pistol", handcannon = "Requiem", shotgun = "Shotgun", sniper = "Sniper", smg = "SMG",
    grenade = "Grenade", barrel = "Explosive Barrel", hatchet = "Hatchet", chainsaw = "Chainsaw",
    unarmed = "Bare Hands", unknown = "Gun",
}
local EVENT_NAMES = {
    gun_body = "{weapon}",                  -- body shot
    gun_head = "{weapon} Critical",         -- headshot / weak spot
    explosive = "{weapon}",                 -- grenade or explosive barrel blast
    melee = "{weapon}",                     -- hatchet, chainsaw, other melee hit
    heavy_melee = "Heavy {weapon}",         -- the hatchet's strong attack
    kick = "Kick",
    execution = "Execution",                -- stomp / kick-into-wall on a staggered enemy
    grab_counter = "Grab Counter",          -- hatchet counter that kills the grabber
    hatchet_finisher = "Hatchet Finisher",  -- hatchet strike on a staggered big enemy / boss (incl. the jump slam)
    boss_kill = "Boss Kill",
    finisher = "Finisher",                  -- other scripted kill moves (e.g. chainsaw shove)
    parry = "Parry",
    parry_heavy = "Chainsaw Parry",
    parry_gun = "{weapon} Gun Parry",
    improvised = "Improvised",              -- swinging or throwing a weapon picked up from an enemy
    counter = "{weapon} Counterattack",     -- hitting the enemy that grabbed you
    taunt = "Sharpening",                   -- sharpening the hatchet: a small taunt that keeps a streak alive
    resupply = "Resupply",                  -- picking up ammo or healing items during a fight
    kill_suffix = " Kill",                  -- added when the hit kills
    lucky = "Lucky ",                       -- prefix when the game rolls its own critical hit (IsCritical)
    multikill = { [2] = "Double Kill", [3] = "Triple Kill", [4] = "Quad Kill", more = "Massacre" },
    hurt = "Hit Taken",
    miss = "Missed Shot",
}

local function event_name(hit)
    local k = hit.kind
    local key = k
    if k == "gun" then key = hit.zone == "head" and "gun_head" or "gun_body"
    elseif k == "finisher" then key = hit.sub or "finisher" end
    local name = EVENT_NAMES[key] or k
    local wname = WEAPON_NAMES[hit.weapon or "unknown"] or (hit.weapon or "")
    if hit.weapon == "unknown" and k == "explosive" then wname = "Explosive"
    elseif hit.weapon == "unknown" and k ~= "gun" and k ~= "parry_gun" then wname = "Melee Weapon" end
    name = name:gsub("{weapon}", wname)
    if hit.crit then name = EVENT_NAMES.lucky .. name end
    if hit.killed then name = name .. EVENT_NAMES.kill_suffix end
    return name
end

-- Feed: newest first, at most FEED_MAX lines; each { text, value, kind = "good" | "bad" | "bonus", t }
local FEED_MAX = 5
local function feed(text, value, kind)
    st.feed = st.feed or {}
    table.insert(st.feed, 1, { text = text, value = value, kind = kind or "good", t = now() })
    while #st.feed > FEED_MAX do table.remove(st.feed) end
end

local function variety(key, critical)
    local n = 0
    for _, k in ipairs(st.history) do if k == key then n = n + 1 end end
    local curve = critical and cfg.crit_repeat_mult or cfg.repeat_mult
    return curve[math.min(n + 1, #curve)], n
end

-- Main entry: one hit on an enemy.
--   hit.kind   = "gun" | "explosive" | "melee" | "kick" | "finisher" | "parry"
--   hit.weapon = "pistol" | "shotgun" | "sniper" | "smg" | "handcannon" | "grenade" | "unknown" (guns/explosives)
--   hit.zone   = "body" | "head" (guns)
--   hit.frac   = damage dealt as a share of the enemy's max HP (0..1)
--   hit.killed = the hit killed the enemy
-- Variety is tracked per weapon+zone for guns (pistol/head, handcannon/body, ...) and per kind otherwise.
local function add_action(hit)
    local kind = hit.kind
    local damage_based = kind == "gun" or kind == "explosive"
    local base
    if damage_based then
        local frac = math.max(0, math.min(1, hit.frac or 0))
        base = math.max(cfg.min_hit, cfg.damage_points * frac ^ cfg.damage_curve)
        base = base * (kind == "gun" and (cfg.zone_mult[hit.zone] or 1) or 1) * (cfg.weapon_mult[hit.weapon] or 1)
    else
        base = cfg.fixed[kind] or 10
    end
    -- one key per weapon: pistol headshots and body shots count as the same weapon being repeated
    local key = kind == "gun" and ("gun/" .. hit.weapon)
        or ((kind == "melee" or kind == "heavy_melee") and hit.weapon and ("melee/" .. hit.weapon)) or kind
    local critical = kind == "gun" and hit.zone == "head"
    local mult, repeats = variety(key, critical)
    local variety_mult = mult
    local tags = {}
    local weapon = (damage_based or kind == "melee") and hit.weapon or kind
    if st.last_weapon and weapon ~= st.last_weapon then
        mult = mult * (1 + cfg.switch_bonus)
        tags[#tags + 1] = "switch"
    end
    st.last_weapon = weapon
    local pts = base * mult
    local multi_pts, multi_n = 0, nil
    if hit.crit then
        pts = pts + cfg.crit_bonus
        tags[#tags + 1] = "critical"
    end
    if hit.killed then
        st.session_kills = (st.session_kills or 0) + 1
        pts = pts + (cfg.kill_bonus[kind == "gun" and hit.zone or kind] or 40) * (0.5 + 0.5 * variety_mult)
        local t, n = now(), 1
        for _, k in ipairs(st.kills) do if t - k <= cfg.multikill_window then n = n + 1 end end
        table.insert(st.kills, 1, t)
        while #st.kills > 8 do table.remove(st.kills) end
        if n > 1 then
            multi_pts = cfg.multikill_bonus * (n - 1)
            pts = pts + multi_pts
            tags[#tags + 1] = "multi-kill x" .. n
            multi_n = n
        end
    end
    table.insert(st.history, 1, key)
    while #st.history > cfg.history do table.remove(st.history) end
    -- a taunt repeated until it's worth little (variety < taunt_hold_min) no longer refreshes the hold, so a
    -- streak can't be kept alive forever by sharpening in a corner
    if kind ~= "taunt" or variety_mult >= cfg.taunt_hold_min then
        st.last_action = now()
        st.last_action_real = os.clock()
        st.drain_noted = false
    end
    st.last_gain = now() -- HUD hit pulse
    -- a scoring hit ends a finisher freeze (not the hit that caused the down itself, scored ~0.3 s later)
    if st.finisher_since and os.clock() - st.finisher_since > 1.0 then st.finisher_since = nil end
    st.total = st.total + math.floor(pts * 10)
    st.session_points = (st.session_points or 0) + math.floor(pts * 10)
    feed(event_name(hit), "+" .. math.floor((pts - multi_pts) * 10), hit.kind:find("parry") and "bonus" or "good")
    if multi_n then
        feed(EVENT_NAMES.multikill[multi_n] or EVENT_NAMES.multikill.more, "+" .. math.floor(multi_pts * 10), "bonus")
    end
    if hit.killed and (hit.max_hp or 0) >= cfg.boss_hp then
        st.total = st.total + cfg.boss_kill_bonus * 10
        st.session_points = (st.session_points or 0) + cfg.boss_kill_bonus * 10
        pts = pts + cfg.boss_kill_bonus
        feed(EVENT_NAMES.boss_kill, "+" .. cfg.boss_kill_bonus * 10, "bonus")
    end
    if st.photo then return end -- screenshot mode: the feed and points update, the held rank and gauge don't
    -- from a hidden meter start at D; set_rank below announces only the final rank of this action
    local r = math.max(1, st.rank)
    local g = (st.rank == 0 and 0 or st.gauge) + pts / cfg.rank_size[r]
    while g >= 1 and r < #RANKS do
        g = (g - 1) * cfg.rank_size[r] / cfg.rank_size[r + 1]
        r = r + 1
    end
    if r == #RANKS then g = math.min(g, 1) end
    st.gauge = g
    set_rank(r, 1)
    note(string.format("%s x%d%s%s +%.0f (base %.0f x%.2f%s)", key, repeats, hit.frac and string.format(" %.0f%%", hit.frac * 100) or "",
        hit.killed and " KILL" or "", pts, base, mult, #tags > 0 and (", " .. table.concat(tags, ", ")) or ""))
end

-- Damage taken: fraction of max HP lost
local function take_hit(frac)
    if st.rank == 0 then return end
    -- a new hit (not the continuation of a grab or combo) also costs the flat hit penalty
    local new_hit = now() - (st.last_hurt or -100) > cfg.hit_merge_s
    st.last_hurt = now()
    local lose = frac / 0.5 * cfg.damage_rank_loss + (new_hit and cfg.hit_rank_loss or 0)
    local v = (st.rank - 1) + st.gauge - lose
    local r = math.max(1, math.floor(v) + 1)
    st.gauge = math.max(0, v - (r - 1))
    st.last_action = now() -- the drop itself counts as the change; draining restarts after grace
    st.last_action_real = os.clock()
    st.drain_noted = false
    note(string.format("hit -%.0f%% HP -> -%.2f ranks", frac * 100, lose))
    feed(EVENT_NAMES.hurt, string.format("-%.1f RANK", lose), "bad")
    if st.photo then return end -- screenshot mode: shown in the feed, rank held
    set_rank(r, -1)
end

local function update(dt)
    if st.rank == 0 then return end
    -- Leon busy in an invincible animation (finishers, executions): the hold doesn't run out and nothing drains
    if st.leon_busy then st.last_action = st.last_action + dt end
    -- no enemy actively engaging Leon (the game's battle state is not "Battle": a lull or the fight is over):
    -- nothing drains, the rank waits for the next enemy
    if st.no_enemies then st.last_action = st.last_action + dt end
    local t = now()
    if t - st.last_action > cfg.grace then
        if not st.drain_noted then
            -- proof of the hold: game time (stops while paused) and wall-clock time since the last points/hit
            st.drain_noted = true
            note(string.format("drain starts after %.1f s hold (%.1f s real)", t - st.last_action,
                os.clock() - (st.last_action_real or os.clock())))
        end
        st.gauge = st.gauge - cfg.decay[st.rank] * dt
        if st.gauge < 0 then
            if st.rank > 1 then
                st.gauge = 0.85
                set_rank(st.rank - 1, -1)
            else
                st.gauge = 0
                if t - st.last_action > cfg.grace + cfg.idle_hide then
                    st.rank = 0
                    st.total = 0
                    st.history = {}
                    st.last_weapon = nil
                    st.announced, st.feed = {}, {} -- the meter went away: next climb is announced afresh
                end
            end
        end
    end
end

----------------------------------------------------------------------------------------------------------------
-- Game hooks (found with style_probe / style_probe2, 30 Oct):
--  * app.HitPoint.addDamageHitPoint: real HP lost, for Leon (rank drop) and enemies (damage share, kills).
--  * app.CharacterAttackDamageDriver.onDamageFinal(app.HitController.DamageInfo): runs right after the HP change
--    and says who attacked (AttackOwnerObject), with what (WeaponID, AttackGameObject, AttackData._AttackType),
--    where (DamageUserData._BodyParts), the reaction (DamageAction._ActionName) and flags (parry, die damage).
--    Only hits whose attacker is Leon score; enemies hurting each other (chainsaw swings) or dying on their own don't.

local hp_type = sdk.find_type_definition("app.HitPoint")
local player_hp_addr, player_go, player_go_addr, last_player_check = 0, nil, 0, -10
local player_hp_obj = nil
local hook_status = "not hooked"
local game_events = true
local last_unknown = {} -- weapon IDs seen that aren't in WEAPON_CLASS (shown in the menu)

local function as_go(o)
    if not o then return nil end
    local ok, tf = pcall(o.call, o, "get_Transform")
    if ok and tf then return o end
    local ok2, go = pcall(o.call, o, "get_GameObject")
    return ok2 and go or nil
end

-- The mod is for Leon only. playing_leon() is true while the player character is cp_A000; when the player can't be
-- found (loading) it keeps its last answer.
local playing_as, playing_kind, is_leon_now = "?", "?", true
local function playing_leon() return is_leon_now or not cfg.leon_only end

local function refresh_player()
    pcall(function()
        local cm = sdk.get_managed_singleton("app.CharacterManager")
        local ctx = cm and cm:call("getPlayerContextRef")
        local hp = ctx and ctx:call("get_HitPoint")
        player_hp_addr = hp and hp:get_address() or 0
        player_hp_obj = hp
        local go
        for _, src in ipairs({ { ctx, "get_GameObject" }, { ctx, "get_Owner" }, { ctx, "get_OwnerGameObject" },
                               { ctx, "get_Character" }, { ctx, "get_Body" }, { cm, "getPlayer" },
                               { cm, "get_Player" }, { cm, "getPlayerGameObject" } }) do
            if src[1] and not go then
                local ok, o = pcall(src[1].call, src[1], src[2])
                if ok then go = as_go(o) end
            end
        end
        player_go = go
        player_go_addr = go and go:get_address() or 0
        -- character kind, shown in the menu to double-check the name test (Grace's object may share the name)
        local okk, kind = pcall(ctx.call, ctx, "get_CharacterKindID")
        if okk and kind ~= nil then
            if type(kind) == "number" then
                playing_kind = tostring(kind)
            else
                local okn, nm = pcall(kind.call, kind, "ToString()")
                playing_kind = okn and tostring(nm) or "?"
            end
        end
        if go then
            local ok, n = pcall(go.call, go, "get_Name")
            if ok and n then
                playing_as = tostring(n)
                is_leon_now = playing_as == "cp_A000"
            end
        end
    end)
end

local function read(obj, name)
    local ok, v = pcall(obj.call, obj, name)
    if ok and type(v) == "number" then return v end
    return nil
end

-- Field by name, also as an auto-property backing field
local function fld(obj, name)
    if not obj then return nil end
    local ok, v = pcall(obj.get_field, obj, name)
    if ok and v ~= nil then return v end
    ok, v = pcall(obj.get_field, obj, "<" .. name .. ">k__BackingField")
    if ok then return v end
    return nil
end

local function go_name(go)
    if not go then return nil end
    local ok, n = pcall(go.call, go, "get_Name")
    return ok and n and tostring(n) or nil
end

-- Enum value -> name (cached per enum type)
local enum_cache = {}
local function enum_name(type_name, v)
    if type(v) ~= "number" then return nil end
    local map = enum_cache[type_name]
    if not map then
        map = {}
        local td = sdk.find_type_definition(type_name)
        for _, f in ipairs(td and td:get_fields() or {}) do
            if f:is_static() then
                local ok, fv = pcall(f.get_data, f, nil)
                if ok and type(fv) == "number" and map[fv] == nil then map[fv] = f:get_name() end
            end
        end
        enum_cache[type_name] = map
    end
    return map[v]
end

local flag_cache = {}
local function has_flag(type_name, v, flag)
    if math.type(v) ~= "integer" then return false end
    local key = type_name .. "." .. flag
    local bit = flag_cache[key]
    if bit == nil then
        bit = 0
        pcall(function()
            local f = sdk.find_type_definition(type_name):get_field(flag)
            local b = f:get_data(nil)
            if math.type(b) == "integer" then bit = b end
        end)
        flag_cache[key] = bit
    end
    return bit ~= 0 and (v & bit) == bit
end

-- RE9 weapon IDs (arm####) -> weapon class. Seen in game: arm0007 = Leon's pistol, arm0400 = Requiem,
-- arm0300 = Leon's hatchet, arm3001 = chainsaw picked up from an enemy (arm0304 = the enemies' chainsaw).
-- Unknown guns fall back to the arm number range and still score by real damage.
local WEAPON_CLASS = { arm0007 = "pistol", arm0400 = "handcannon", arm0300 = "hatchet", arm3001 = "chainsaw",
                       arm0100 = "shotgun", -- arm0100: centre slug Arm0100Center + ~10 Arm0100Around pellets
                       arm0200 = "grenade" } -- arm0200: Arm0200Throwing (0-dmg contact) then Arm0200Explosion (4 Nov)
local function weapon_class(id)
    if not id or id == "" or id == "Invalid" then return nil end
    if WEAPON_CLASS[id] then return WEAPON_CLASS[id] end
    last_unknown[id] = true
    if id:match("^arm00") then return "pistol" end
    if id:match("^arm04") then return "handcannon" end
    if id:match("^arm01") then return "shotgun" end
    if id:match("^arm02") then return "grenade" end -- throwables
    if id:match("^arm03") and id ~= "arm0304" then return "hatchet" end -- other hatchet models / upgrades
    return "unknown"
end

local function damage_info_read(di)
    local r = {}
    r.attacker = fld(di, "AttackOwnerObject")
    r.via_go = fld(di, "AttackGameObject")
    r.via = go_name(r.via_go)
    local w = fld(di, "WeaponID")
    if w then
        local id = fld(w, "_Name")
        if type(id) ~= "string" then
            local ok, sv = pcall(w.call, w, "ToString")
            id = ok and sv or nil
        end
        r.weapon_id = type(id) == "string" and id or nil
    end
    local ud = fld(di, "DamageUserData")
    local part = ud and fld(ud, "_BodyParts")
    r.part = enum_name("app.BodyPartsEnum", part) or (part == 1 and "Head") or nil -- Head = 1 in the probe
    r.parry_ud = ud and fld(ud, "_IsParry") == true
    local ad = fld(di, "AttackData")
    local atype = ad and fld(ad, "_AttackType")
    r.type = enum_name("app.AttackTypeEnum", atype) or (atype == 2 and "Shot") or nil -- Shot = 2 in the probe
    local act = fld(di, "DamageAction")
    r.action = act and fld(act, "_ActionName")
    r.flags = fld(di, "AttackDamageFlags")
    r.attack_flag = ad and fld(ad, "_AttackFlag")
    r.victim = fld(di, "DamageGameObject")
    r.damage = fld(di, "Damage")
    r.hp_before = fld(di, "DamageOwnerHitPointBeforeDamaged")
    return r
end

-- What kind of hit was this (attacker already known to be Leon)?
local FLAGS = "app.HitController.DamageInfo.AttackDamageFlagEnum"
-- Improvised weapons: Leon picking up an enemy's dropped weapon ("ground weapon"). Swinging it runs
-- app.PlayerBehaviorTreeAction_UpdateUseGroundWeapon (start .. end); throwing it runs UpdateThrowGroundWeapon and
-- spawns an app.PlayerWeaponThrowShell whose GameObject then does the damage. (Type scan, 2 Nov; not yet seen live.)
local improv = { swing_start = nil, throw_t = -100, thrown = {} }
do
    local function hk(type_name, method, fn)
        local td = sdk.find_type_definition(type_name)
        local m = td and td:get_method(method)
        if m then sdk.hook(m, function(args) pcall(fn, args) end, function(retval) return retval end) end
        return m ~= nil
    end
    hk("app.PlayerBehaviorTreeAction_UpdateUseGroundWeapon", "start", function() improv.swing_start = os.clock() end)
    hk("app.PlayerBehaviorTreeAction_UpdateUseGroundWeapon", "end", function() improv.swing_start = nil end)
    hk("app.PlayerBehaviorTreeAction_UpdateThrowGroundWeapon", "start", function() improv.throw_t = os.clock() end)
    hk("app.PlayerWeaponThrowShell", "applyRequestInfo", function(args)
        local sh = sdk.to_managed_object(args[2])
        local go = sh and sh:call("get_GameObject")
        if go then improv.thrown[go:get_address()] = os.clock() end
    end)
end

local function is_improvised(r)
    local t = os.clock()
    if improv.swing_start and t - improv.swing_start < 15 then return true end -- swinging (15 s safety)
    if r.via_go then
        local thrown_at = improv.thrown[r.via_go:get_address()]
        if thrown_at and t - thrown_at < 10 then return true end
    end
    return t - improv.throw_t < 3 and r.type ~= "Shot" -- fallback: shortly after a throw
end

local function classify(r)
    local hit = {}
    local action = type(r.action) == "string" and r.action or ""
    local self_hit = r.via ~= nil and r.via == go_name(r.attacker) -- Leon's own body, not a bullet or weapon object
    if r.parry_ud or has_flag(FLAGS, r.flags, "Parry") or has_flag(FLAGS, r.flags, "JustParry") then
        hit.kind = "parry"
    elseif is_improvised(r) and weapon_class(r.weapon_id) ~= "chainsaw" then
        -- the chainsaw is picked up and kept, so it stays its own weapon; only grab-and-use pickups are Improvised
        hit.kind, hit.weapon = "improvised", weapon_class(r.weapon_id) or "unknown"
    elseif self_hit and r.type == "Shot" then
        -- Gun parry: a Shot whose attack object is Leon himself instead of a bullet (style_probe2, 30 Oct: Requiem
        -- gun parry = Shot, 1000 damage, head, kill). Other guns may not one-shot, so damage isn't checked.
        hit.kind, hit.weapon = "parry_gun", weapon_class(r.weapon_id) or "unknown"
    elseif action:find("Kick", 1, true) then
        hit.kind = "kick"
    elseif self_hit and (r.type == "Slash" or r.type == "Stab") and type(r.damage) == "number" and r.damage < 200
        and weapon_class(r.weapon_id) == "hatchet" then
        -- struck while grabbed: a normal hatchet hit comes from the hatchet object (via arm0300), the counter from
        -- Leon's own body for ~50 damage (style_probe2, 30 Oct). The 1000-damage counter that kills is a finisher.
        hit.kind, hit.weapon = "counter", "hatchet"
    elseif self_hit and (r.type == "Slash" or r.type == "Stab") and type(r.damage) == "number" and r.damage < 1000
        and weapon_class(r.weapon_id) == "hatchet" then
        -- hatchet strike driven by Leon's body for 500-666 (base) damage: the staggered-boss melee interactions,
        -- including the jump from high ground onto the boss's head (style_probe2, 3 Nov)
        hit.kind, hit.sub = "finisher", "hatchet_finisher"
    elseif self_hit and ((type(r.damage) == "number" and r.damage >= 1000) or r.type == "Blow") then
        -- Leon's own body, not a weapon object: executions on staggered enemies (Blow, 300 or 1000 damage),
        -- grab-counter kills and the chainsaw shove (1000-damage scripted kills). Kicks are caught above.
        hit.kind = "finisher"
        hit.sub = r.type == "Blow" and "execution" or (weapon_class(r.weapon_id) == "hatchet" and "grab_counter")
            or "finisher"
    elseif r.type == "Shot" then
        hit.kind, hit.weapon = "gun", weapon_class(r.weapon_id) or "unknown"
    elseif r.type == "Explosion" then
        hit.kind, hit.weapon = "explosive", r.barrel and "barrel" or (weapon_class(r.weapon_id) or "grenade")
    elseif action:find("GuardAttack", 1, true) then
        hit.kind, hit.weapon = "heavy_melee", weapon_class(r.weapon_id) or "unarmed"
    else
        hit.kind, hit.weapon = "melee", weapon_class(r.weapon_id) or "unarmed"
    end
    hit.zone = r.part == "Head" and "head" or "body"
    hit.crit = has_flag(FLAGS, r.flags, "IsCritical")
    hit.desc = string.format("%s %s %s %s", tostring(r.weapon_id or "-"), tostring(r.type or "-"),
        tostring(r.part or "-"), action)
    return hit
end

-- Parries (style_probe3, 30 Oct): every chainsaw parry ran GrappleJackCp_B000BehaviorTreeAction_ChainsawParry.onStart
-- once; every normal parry ran Cp_B000BehaviorTreeAction_ParryDamageDummy.start and
-- PlayerBehaviorTreeCondition_IsLeftParry.evaluate once, plus the enemy self-hit below. One parry = one action.
local last_parry = -10
local function parry_event(heavy, why)
    if not (cfg.enabled and game_events and playing_leon() and not in_cutscene) then return end
    local t = os.clock()
    if t - last_parry < 0.6 then return end
    last_parry = t
    add_action({ kind = heavy and "parry_heavy" or "parry" })
    note("  parry: " .. why)
end

-- Enemies in the fight with Leon (he damaged them, or they damaged him), from the damage records: address ->
-- { t = last contact (os.clock), max = max HP if known }. The meter only activates for a fight with at least
-- cfg.activate_enemies of them within cfg.engage_window s, or one with boss HP (lone weak enemies don't count).
local function engage(addr, max_hp)
    if not addr or addr == 0 then return end
    st.engaged = st.engaged or {}
    local e = st.engaged[addr] or {}
    e.t = os.clock()
    if max_hp then e.max = max_hp end
    st.engaged[addr] = e
end

local function engaged_status()
    local n, boss, t = 0, false, os.clock()
    for _, e in pairs(st.engaged or {}) do
        if t - e.t <= cfg.engage_window then
            n = n + 1
            if (e.max or 0) >= cfg.boss_hp then boss = true end
        end
    end
    return n, boss
end

-- Recent HP changes on enemies, matched to the DamageInfo that follows them (same target, same HP before)
local recent_hp = {}
-- Hits waiting to be merged (per enemy + weapon) before scoring
local pending_hits = {}

local function queue_hit(target, hit, lost, mx, killed)
    local key = tostring(target) .. "/" .. hit.kind .. "/" .. tostring(hit.weapon)
    local t = os.clock()
    local p = pending_hits[key]
    if p and t - p.t0 <= cfg.merge_window then
        p.lost = p.lost + lost
        p.killed = p.killed or killed
        if hit.zone == "head" then p.hit.zone = "head" end
        return
    end
    pending_hits[key] = { t0 = t, hit = hit, lost = lost, mx = mx, killed = killed }
end

local function flush_hits(force)
    local t = os.clock()
    for key, p in pairs(pending_hits) do
        if force or t - p.t0 > cfg.merge_window then
            pending_hits[key] = nil
            local hit = p.hit
            local ref = p.mx and math.min(p.mx, cfg.damage_ref_hp) or 0
            hit.frac = ref > 0 and math.min(1, p.lost / ref) or 0
            hit.max_hp = p.mx
            hit.killed = p.killed
            add_action(hit)
        end
    end
end

if hp_type then
    local method = hp_type:get_method("addDamageHitPoint")
    if method then
        local pending = {}
        sdk.hook(method,
            function(args)
                local e = { this = sdk.to_int64(args[2]) }
                pcall(function()
                    local obj = sdk.to_managed_object(args[2])
                    e.obj = obj
                    e.before = read(obj, "get_CurrentHitPoint")
                end)
                table.insert(pending, e)
                return sdk.PreHookResult.CALL_ORIGINAL
            end,
            function(retval)
                local e = table.remove(pending)
                if not (e and e.obj and cfg.enabled and game_events and playing_leon() and not in_cutscene) then
                    return retval
                end
                pcall(function()
                    if os.clock() - last_player_check > 1.0 then last_player_check = os.clock(); refresh_player() end
                    local after = read(e.obj, "get_CurrentHitPoint")
                    local mx = read(e.obj, "get_CurrentMaximumHitPoint")
                    if not (e.before and after) then return end
                    local lost = e.before - after
                    if player_hp_addr ~= 0 and e.this == player_hp_addr then
                        if mx and mx > 0 and lost > 0 then take_hit(lost / mx) end
                    else
                        table.insert(recent_hp, 1, { t = os.clock(), target = e.this, before = e.before, after = after,
                                                     lost = lost, max = mx })
                        while #recent_hp > 16 do table.remove(recent_hp) end
                    end
                end)
                return retval
            end)
        hook_status = "HP hook ok"
    else
        hook_status = "app.HitPoint.addDamageHitPoint not found"
    end
else
    hook_status = "app.HitPoint not found"
end

do
    local drv_type = sdk.find_type_definition("app.CharacterAttackDamageDriver")
    local method = drv_type and drv_type:get_method("onDamageFinal")
    if method then
        sdk.hook(method, function(args)
            if not (cfg.enabled and game_events and playing_leon() and not in_cutscene) then return end
            pcall(function()
                local di = sdk.to_managed_object(args[3])
                if not di then return end
                local r = damage_info_read(di)
                if not r.attacker then return end
                -- Leon's GameObject is cp_A000 (probe); the address check covers other player characters
                local an = go_name(r.attacker)
                local is_leon = (player_go_addr ~= 0 and r.attacker:get_address() == player_go_addr)
                    or an == "cp_A000" or (an ~= nil and an == go_name(player_go))
                -- A parried normal attack shows up as the enemy hitting itself (attack flag OwnerHit) for 0 damage,
                -- carrying Leon's melee weapon ID (style_probe2, 30 Oct)
                local parried = not is_leon and r.victim ~= nil
                    and r.attacker:get_address() == r.victim:get_address()
                    and has_flag("app.AttackFlagEnum", r.attack_flag, "OwnerHit")
                    and (r.damage == nil or r.damage == 0)
                -- Explosions set off by a level object (explosive barrels: the attacker is the object, not a
                -- character; all characters are cp_*) are credited to Leon, who is the one shooting barrels.
                -- Unverified: no barrel has been logged yet.
                r.barrel = not is_leon and r.type == "Explosion" and an ~= nil and not an:find("^cp_")
                if not is_leon and an and an:find("^cp_") and r.victim and go_name(r.victim) == "cp_A000" then
                    engage(r.attacker:get_address(), nil) -- an enemy attacking Leon is in the fight
                end
                if not (is_leon or parried or r.barrel) then return end
                -- the HP change this record belongs to: newest unclaimed one with the same "HP before"
                local hp
                for _, h in ipairs(recent_hp) do
                    if not h.used and os.clock() - h.t < 0.25 and (r.hp_before == nil or h.before == r.hp_before) then
                        hp = h
                        break
                    end
                end
                if hp then hp.used = true end
                -- keyed by the enemy's GameObject, the same key as enemies hitting Leon (attacker GameObject)
                if hp and (is_leon or r.barrel) and hp.before > 0 and r.victim then engage(r.victim:get_address(), hp.max) end
                if parried then parry_event(false, "enemy attack turned back"); return end
                if r.type == "Shot" then st.last_gun_hit = os.clock() end -- for the missed-shot check
                local hit = classify(r)
                -- Leon's hit knocked the enemy into a "Down" reaction (Damage.ClimbWallDown, UseMeleeWeaponDown_*):
                -- the opening for a long finisher animation. Every boss finisher on 3 Nov came 6.5-10.7 s after one,
                -- with nothing else logged in between, so the hold is frozen from here until the next scoring hit.
                if type(r.action) == "string" and r.action:find("Down", 1, true) and cfg.freeze_when_busy then
                    if not st.finisher_since then note("enemy down (" .. r.action .. "): hold frozen until your finisher") end
                    st.finisher_since = os.clock()
                end
                if hit.kind ~= "parry" then
                    -- no HP change, or hitting a corpse: nothing to score
                    if not hp or hp.before <= 0 or hp.lost <= 0 then return end
                end
                local killed = hp ~= nil and hp.after <= 0 and hp.before > 0
                queue_hit(hp and hp.target or "parry", hit, hp and hp.lost or 0, hp and hp.max, killed)
                note("  " .. hit.desc)
            end)
        end, function(retval) return retval end)
        hook_status = hook_status .. ", damage-info hook ok"
        local function hook_parry(type_name, method_name, heavy)
            local td = sdk.find_type_definition(type_name)
            local m = td and td:get_method(method_name)
            if m then
                sdk.hook(m, function() parry_event(heavy, method_name) end, function(retval) return retval end)
                hook_status = hook_status .. ", parry"
            end
        end
        hook_parry("app.GrappleJackCp_B000BehaviorTreeAction_ChainsawParry", "onStart", true)
        hook_parry("app.Cp_B000BehaviorTreeAction_ParryDamageDummy", "start", false)
        hook_parry("app.PlayerBehaviorTreeCondition_IsLeftParry", "evaluate", false)
        -- Taunt: sharpening the hatchet is a melee "reload" (app.PlayerBehaviorTreeAction_MeleeReload); execReload
        -- runs when the sharpening takes effect. Only keeps a running meter going; at most one per 2 s.
        local td = sdk.find_type_definition("app.PlayerBehaviorTreeAction_MeleeReload")
        local last_taunt = -10
        local function on_sharpen(which)
            local t = os.clock()
            if t - last_taunt < 2 then return end
            last_taunt = t
            if not (cfg.enabled and game_events and playing_leon() and not in_cutscene) then return end
            if st.rank == 0 then note("sharpen detected (" .. which .. "): meter not running, no points"); return end
            note("sharpen detected (" .. which .. ")")
            add_action({ kind = "taunt" })
        end
        local hooked = {}
        for _, mn in ipairs({ "start", "execReload" }) do
            local m = td and td:get_method(mn)
            if m then
                sdk.hook(m, function() pcall(on_sharpen, mn) end, function(retval) return retval end)
                hooked[#hooked + 1] = mn
            end
        end
        hook_status = hook_status .. (#hooked > 0 and (", taunt(" .. table.concat(hooked, "+") .. ")") or ", taunt NOT found")
        -- Resupply: ammo (it40_) or healing items (it00_) picked up during a fight. app.ItemCore.onPickup fires per
        -- pickup with the item's ID (as used by the open-source RE9 Archipelago client, pickup.lua).
        local ic = sdk.find_type_definition("app.ItemCore")
        local mp = ic and ic:get_method("onPickup")
        if mp then
            local last_pickup = -10
            sdk.hook(mp, function(args)
                pcall(function()
                    if not (cfg.enabled and game_events and playing_leon() and not in_cutscene and st.in_battle) then return end
                    local core = sdk.to_managed_object(args[2])
                    local id = core and tostring(core:call("get_ItemID()"):call("ToString()")) or ""
                    if not (id:find("^it40_") or id:find("^it00_")) then return end
                    local t = os.clock()
                    if t - last_pickup < 0.5 then return end
                    last_pickup = t
                    add_action({ kind = "resupply" })
                end)
            end, function(retval) return retval end)
            hook_status = hook_status .. ", resupply"
        end
        -- Finisher animations: invincibility didn't show (3 Nov: a 10 s boss slam with no flag and no event at all
        -- between the last shot and the hit). Finishers are "finisher attack grapples": the target's
        -- app.FinisherAttackGrappleConditionBlackboardUnit gets requestFinisherAttackGrapple / notifyOccupyResult,
        -- its Core excutedRequest. Any of them starts a freeze that lasts until Leon's next scoring hit (the finisher
        -- lands at the end of the animation) or finisher_freeze_max seconds.
        local fin_hooks = {}
        local function hk_fin(type_name, method)
            local td = sdk.find_type_definition(type_name)
            local m = td and td:get_method(method)
            if m then
                sdk.hook(m, function()
                    if not (cfg.enabled and playing_leon()) or not cfg.freeze_when_busy then return end
                    if not st.finisher_since then note("finisher started (" .. method .. "): hold frozen") end
                    st.finisher_since = os.clock()
                end, function(retval) return retval end)
                fin_hooks[#fin_hooks + 1] = method
            end
        end
        hk_fin("app.FinisherAttackGrappleConditionBlackboardUnit", "requestFinisherAttackGrapple")
        hk_fin("app.FinisherAttackGrappleConditionBlackboardUnit", "notifyOccupyResult")
        hk_fin("app.FinisherAttackGrappleConditionBlackboardUnit.Core", "excutedRequest")
        hook_status = hook_status .. (#fin_hooks > 0 and ", finisher freeze" or ", finisher hooks NOT found")
    else
        hook_status = hook_status .. ", onDamageFinal NOT found (no hit types)"
    end
end

-- Missed shots cost style. Every bullet is an app.PlayerStraightShell (pooled): applyRequestInfo when fired,
-- notifyEnemyHit when it hits an enemy, notifyIgnoreMissShot when the game itself says not to count it as a miss
-- (the game keeps its own miss statistics), releaseComponentSetting when it is finished. A shot = the bullets
-- created within SHOT_GROUP_S of its first one: shotgun pellets, and the follow-on bullet the game spawns when a shot
-- passes through its target (every pistol shot used two bullet objects in style_probe2, 2 Nov; the second flies on
-- and hits nothing). A shot misses only if none of its bullets hit, none were ignored, and no gun hit by Leon shows
-- up in the damage records (st.last_gun_hit) by the time it settles, SETTLE_S after its last bullet finished.
local SHOT_GROUP_S = 0.15
local SETTLE_S = 0.25
local shots = { by_addr = {}, last_group = nil, open = {}, fired = 0, hit = 0, missed = 0, ignored = 0 }

-- Lose rank without it counting as damage (no hurt flash, the hold timer is untouched)
local function lose_style(amount, why)
    if st.rank == 0 or amount <= 0 or st.photo then return end
    local v = (st.rank - 1) + st.gauge - amount
    local r = math.max(1, math.floor(v) + 1)
    st.gauge = math.max(0, v - (r - 1))
    note(string.format("%s -> -%.2f ranks", why, amount))
    if r ~= st.rank then set_rank(r, -1) end
end

local function finish_group(g)
    if g.done then return end
    g.done = true
    if st.last_gun_hit and st.last_gun_hit >= g.t - 0.02 then g.hit = true end -- the damage records saw it hit
    if g.hit then
        shots.hit = shots.hit + 1
    elseif g.ignore then
        shots.ignored = shots.ignored + 1
    else
        shots.missed = shots.missed + 1
        lose_style(cfg.miss_rank_loss, "missed shot")
        feed(EVENT_NAMES.miss, string.format("-%.2f RANK", cfg.miss_rank_loss), "bad")
    end
end

local function shell_of(args)
    local ok, sh = pcall(sdk.to_managed_object, args[2])
    return ok and sh or nil
end

local function hook_shell(method, pre)
    local td = sdk.find_type_definition("app.PlayerStraightShell")
    local m = td and td:get_method(method)
    if not m then return false end
    sdk.hook(m, function(args) pcall(pre, args) end, function(retval) return retval end)
    return true
end

do
    local ok = hook_shell("applyRequestInfo", function(args)
        if not (cfg.enabled and game_events and playing_leon() and not in_cutscene) or st.rank == 0 then return end
        local sh = shell_of(args)
        if not sh then return end
        local t = os.clock()
        local g = shots.last_group
        if g and t - g.t <= SHOT_GROUP_S then
            if g.done or g.settle_at then return end -- follow-on bullet of a shot already decided: not a new shot
        else
            g = { t = t, pending = 0, hit = false, ignore = false, done = false }
            shots.last_group = g
            shots.open[#shots.open + 1] = g
            shots.fired = shots.fired + 1
        end
        g.pending = g.pending + 1
        shots.by_addr[sh:get_address()] = g
    end)
    hook_shell("notifyEnemyHit", function(args)
        local sh = shell_of(args)
        local g = sh and shots.by_addr[sh:get_address()]
        if g then g.hit = true end
    end)
    hook_shell("notifyIgnoreMissShot", function(args)
        local sh = shell_of(args)
        local g = sh and shots.by_addr[sh:get_address()]
        if g then g.ignore = true end
    end)
    hook_shell("releaseComponentSetting", function(args)
        local sh = shell_of(args)
        local addr = sh and sh:get_address()
        local g = addr and shots.by_addr[addr]
        if not g then return end
        shots.by_addr[addr] = nil
        local okh, dh = pcall(sh.call, sh, "get_IsDamageHit") -- second opinion
        if okh and dh then g.hit = true end
        g.pending = g.pending - 1
        if g.pending <= 0 then g.settle_at = os.clock() + SETTLE_S end
    end)
    hook_status = hook_status .. (ok and ", shots" or ", shot hook NOT found")
end

-- Bullets never released (scene change etc.) must not linger: settle anything older than 5 s as unknown
local function sweep_shots()
    local t = os.clock()
    for addr, g in pairs(shots.by_addr) do
        if t - g.t > 5 then
            shots.by_addr[addr] = nil
            g.ignore = true
            g.pending = g.pending - 1
            if g.pending <= 0 then g.settle_at = t end
        end
    end
    -- decide the shots whose bullets are all done and whose settle time has passed
    local keep = {}
    for _, g in ipairs(shots.open) do
        if g.settle_at and t >= g.settle_at then finish_group(g)
        elseif not g.done then keep[#keep + 1] = g end
    end
    shots.open = keep
end

----------------------------------------------------------------------------------------------------------------
-- Drawing

local function smooth(t) t = math.min(1, math.max(0, t)); return t * t * (3 - 2 * t) end

local TINT = { -- gauge colours per rank (from the word art)
    { 0.70, 0.80, 0.85 }, { 0.72, 0.82, 0.88 }, { 0.35, 0.80, 0.95 }, { 0.35, 0.80, 0.95 },
    { 1.00, 0.85, 0.25 }, { 1.00, 0.85, 0.25 }, { 1.00, 0.85, 0.25 },
}
-- glow colours (scripts/fx_assets.py GLOW) and how strongly each rank glows
local GLOW = {
    { 0.47, 0.67, 1.00 }, { 0.47, 0.71, 1.00 }, { 0.16, 0.78, 1.00 }, { 0.12, 0.82, 1.00 },
    { 1.00, 0.70, 0.16 }, { 1.00, 0.59, 0.12 }, { 1.00, 0.43, 0.08 },
}
local GLOW_STRENGTH = { 0.35, 0.42, 0.55, 0.62, 0.75, 0.85, 1.0 }
local FEED_LIFE = 6.0 -- seconds an event line stays before fading

-- Effects state: particles (offsets from the letter centre, in 1080p units), the last events already reacted to
local fx = { parts = {}, last_t = nil, seen_change = nil, ember_acc = 0 }

local function spawn(n, speed, life, size, c, up)
    for _ = 1, n do
        local a = math.random() * math.pi * 2
        local v = speed * (0.4 + math.random() * 0.8)
        fx.parts[#fx.parts + 1] = {
            x = math.cos(a) * 30, y = math.sin(a) * 30, vx = math.cos(a) * v, vy = math.sin(a) * v - (up or 0),
            age = 0, life = life * (0.6 + math.random() * 0.6), size = size * (0.5 + math.random()),
            r = c[1], g = c[2], b = c[3],
        }
    end
end

local function draw_hud()
    if st.rank == 0 or not P or not st.activated then return end
    local sw, sh = P.screen()
    if not sw or sw == 0 then return end
    local s = sh / 1080 * cfg.scale
    local t = now()
    local fdt = fx.last_t and math.max(0, math.min(0.1, t - fx.last_t)) or 0 -- game time: frozen while paused
    fx.last_t = t
    local since = t - st.last_change
    local r = st.rank
    local gc = GLOW[r]
    local A = assets.fx

    -- fade out while idling at empty D
    local idle = t - st.last_action - cfg.grace
    local alpha = (r == 1 and st.gauge <= 0) and (1 - smooth((idle - cfg.idle_hide + 1.0) / 1.0)) or 1

    -- letter motion: punches in on rank-up (big -> normal), shakes on rank-down, bumps on every scoring hit,
    -- sways at S and above
    local size = 230 * s
    local pop, ang, dx = 1, 0, 0
    if st.change_dir > 0 then
        local k = smooth(since / 0.18)
        pop = 1.7 - 0.7 * k
        alpha = alpha * k
        ang = (1 - k) * -0.35
    elseif st.change_dir < 0 and since < 0.35 then
        dx = math.sin(since * 70) * (1 - since / 0.35) * 14 * s
    end
    local gain_k = math.max(0, 1 - (t - (st.last_gain or -10)) / 0.18)
    local hurt_k = math.max(0, 1 - (t - (st.last_hurt or -10)) / 0.45)
    pop = pop * (1 + 0.07 * gain_k)
    if r >= 5 then ang = ang + math.sin(t * 3.1) * 0.03 end
    local cx, cy = sw * cfg.x + dx, sh * cfg.y

    -- new rank-up: burst of sparks
    if fx.seen_change ~= st.last_change then
        fx.seen_change = st.last_change
        if st.change_dir > 0 then spawn(14 + r * 5, 420 + r * 40, 0.7, 10, gc) end
    end
    -- embers rising from S upwards
    if r >= 5 then
        fx.ember_acc = fx.ember_acc + fdt * (r - 4) * 7
        while fx.ember_acc >= 1 do
            fx.ember_acc = fx.ember_acc - 1
            fx.parts[#fx.parts + 1] = {
                x = (math.random() - 0.5) * 200, y = 60 + math.random() * 40, vx = (math.random() - 0.5) * 30,
                vy = -(60 + math.random() * 90), age = 0, life = 1.2 + math.random() * 1.0, size = 5 + math.random() * 7,
                r = gc[1], g = gc[2] * 0.9 + 0.1, b = gc[3],
            }
        end
    end

    P.blend(true) -- additive: glows, flashes, sparks
    local glow = GLOW_STRENGTH[r] * (0.85 + 0.15 * math.sin(t * (r >= 5 and 4.0 or 2.2)))
    glow = glow + 0.5 * gain_k
    if A.glow[r] then
        local gw = size * 1.5 * pop
        P.image(A.glow[r], cx - gw / 2, cy - gw / 2, gw, gw, alpha * math.min(1, glow), ang)
        if r >= 6 then -- a wider, slower second halo at SS/SSS
            local gw2 = gw * (1.25 + 0.05 * math.sin(t * 1.7))
            P.image(A.glow[r], cx - gw2 / 2, cy - gw2 / 2, gw2, gw2, alpha * 0.45, ang)
        end
    end

    -- spectrum arc (S and above): bars around the upper-left of the letter, dancing faster as the music does
    if r >= 5 and A.bar then
        local n = 26
        local radius = size * 0.66 * pop
        local energy = 0.55 + 0.15 * (r - 5) + (st.music_on and 0.25 or 0)
        for i = 0, n - 1 do
            local th = math.rad(150 + i * (200 / (n - 1)))
            local h = (0.25 + energy * math.abs(math.sin(t * (5.3 + i * 0.37) + i * 1.9))
                * (0.6 + 0.4 * math.sin(t * 1.3 + i * 0.5))) * size * 0.32
            local bw = size * 0.035
            local bx = cx + math.cos(th) * (radius + h / 2)
            local by = cy + math.sin(th) * (radius + h / 2)
            P.image(A.bar, bx - bw / 2, by - h / 2, bw, h, alpha * 0.75, th + math.pi / 2, gc[1], gc[2], gc[3])
        end
    end

    -- rank-up: shockwave ring and white flash of the letter
    if st.change_dir > 0 and since < 0.55 and A.ring then
        local k = smooth(since / 0.55)
        local rw = size * (0.7 + 1.5 * k)
        P.image(A.ring, cx - rw / 2, cy - rw / 2, rw, rw, alpha * (1 - k) * 0.9, 0, gc[1], gc[2], gc[3])
    end
    local flash = 0
    if st.change_dir > 0 and since < 0.3 then flash = 1 - since / 0.3 end
    flash = math.max(flash, 0.45 * gain_k)
    if A.flash[r] and (flash > 0 or hurt_k > 0) then
        local fw = size * pop * (1 + 0.15 * (1 - flash))
        if flash > 0 then P.image(A.flash[r], cx - fw / 2, cy - fw / 2, fw, fw, alpha * flash * 0.8, ang) end
        if hurt_k > 0 then P.image(A.flash[r], cx - fw / 2, cy - fw / 2, fw, fw, hurt_k * 0.7, ang, 1, 0.12, 0.08) end
    end

    -- particles
    if A.spark then
        local keep = {}
        for _, p in ipairs(fx.parts) do
            p.age = p.age + fdt
            if p.age < p.life then
                p.x, p.y = p.x + p.vx * fdt, p.y + p.vy * fdt
                p.vx, p.vy = p.vx * (1 - 2.5 * fdt), p.vy * (1 - 2.5 * fdt) - 40 * fdt
                local k = 1 - p.age / p.life
                local ps = p.size * s * (0.6 + 0.4 * k)
                P.image(A.spark, cx + p.x * s - ps / 2, cy + p.y * s - ps / 2, ps, ps, alpha * k, 0, p.r, p.g, p.b)
                keep[#keep + 1] = p
            end
        end
        fx.parts = keep
    end
    P.blend(false)

    -- the letter itself
    local L = assets.letter[r]
    if L and L.id then
        local w = size * pop
        P.image(L.id, cx - w / 2, cy - w / 2, w, w, alpha, ang)
    end

    -- word: slides in from the right after the letter. D-A sit on the letter's foot; the taller S-rank words
    -- are centred lower-right of the letter. Glows from S upwards. The gauge goes under whichever ends lower.
    local W = assets.word[r]
    local bottom = cy + size * 0.5
    if W and W.id then
        local k = smooth((since - 0.08) / 0.22)
        local wh = W.h * s * 0.75 -- native sprite size: the S ranks' words are bigger, as in DMC5
        local ww = W.w / W.h * wh
        local wx = cx + size * (r >= 6 and 0.36 or 0.18) + (1 - k) * 120 * s -- SS/SSS letters are wider
        local wy = (r >= 5) and (cy - wh * 0.25) or (cy + size * 0.12)
        if r >= 5 then
            P.blend(true)
            local gw, gh = ww * 1.06, wh * 1.06
            P.image(W.id, wx - (gw - ww) / 2, wy - (gh - wh) / 2, gw, gh, alpha * k * (0.35 + 0.15 * math.sin(t * 4)),
                0, gc[1], gc[2], gc[3])
            P.blend(false)
        end
        P.image(W.id, wx, wy, ww, wh, alpha * k)
        bottom = math.max(bottom, wy + wh)
    end

    -- gauge: dark frame, rank-coloured fill, DMC5's noise texture scrolling through it, a bright tip
    local gx, gy, gw, gh = cx - size * 0.35, bottom + 6 * s, 300 * s, 7 * s
    local c = TINT[r]
    local fill = math.max(0, math.min(1, st.gauge))
    P.rect(gx - 2 * s, gy - 2 * s, gw + 4 * s, gh + 4 * s, 0, 0, 0, 0.6 * alpha)
    P.rect(gx, gy, gw * fill, gh, c[1], c[2], c[3], 0.95 * alpha)
    if fill > 0 then
        P.blend(true)
        if A.noise then
            local u = (t * 0.12) % 0.5 -- the texture sampler clamps: keep the scrolling window inside 0..1
            P.image(A.noise, gx, gy, gw * fill, gh, alpha * 0.55, 0, 1, 1, 1, u, 0.3, u + 0.5 * fill, 0.36)
        end
        P.rect(gx, gy - 3 * s, gw * fill, gh + 6 * s, gc[1], gc[2], gc[3], 0.18 * alpha)
        if A.spark then
            local tip = 26 * s * (1 + 0.25 * math.sin(t * 9))
            P.image(A.spark, gx + gw * fill - tip / 2, gy + gh / 2 - tip / 2, tip, tip, alpha, 0, 1, 1, 1)
        end
        P.blend(false)
    end

    if cfg.show_points then
        local pr, pg, pb = 1 - 0.35 * (1 - gc[1]), 1 - 0.35 * (1 - gc[2]), 1 - 0.35 * (1 - gc[3])
        P.text(string.format("%d", st.total), gx + gw, gy + gh + 6 * s, 30 * s, pr, pg, pb, 0.95 * alpha, 2)
    end

    -- event feed: newest on top, sliding in; older lines fade as new ones arrive, all fade after FEED_LIFE s
    if cfg.show_feed and st.feed then
        local fy = gy + gh + 44 * s
        for i, e in ipairs(st.feed) do
            local age = t - e.t
            local a = alpha * (1 - (i - 1) * 0.19) * (1 - smooth((age - FEED_LIFE) / 0.8))
            if a > 0.01 then
                local slide = (1 - smooth(age / 0.15)) * 40 * s
                local size_f = (i == 1 and 27 or 23) * s
                local cr, cg, cb = 1, 1, 1
                if e.kind == "bad" then cr, cg, cb = 1, 0.35, 0.3
                elseif e.kind == "bonus" then cr, cg, cb = 1, 0.85, 0.35 end
                P.text(e.text, gx + slide, fy, size_f, cr, cg, cb, a, 0)
                P.text(e.value, gx + gw + slide, fy, size_f, cr, cg, cb, a, 2)
                fy = fy + size_f + 4 * s
            end
        end
    end
end

----------------------------------------------------------------------------------------------------------------
-- Demo/test helpers (menu)

local demo = { on = false, next = 0 }
local DEMO_SEQ = {
    { kind = "gun", weapon = "pistol", zone = "body", frac = 0.15 },
    { kind = "gun", weapon = "pistol", zone = "head", frac = 0.3 },
    { kind = "kick" },
    { kind = "gun", weapon = "handcannon", zone = "body", frac = 1, killed = true },
    { kind = "gun", weapon = "shotgun", zone = "body", frac = 0.5 },
    { kind = "finisher", killed = true },
    { kind = "parry" },
    { kind = "explosive", weapon = "grenade", frac = 1, killed = true },
    { kind = "explosive", weapon = "grenade", frac = 1, killed = true },
    { kind = "gun", weapon = "sniper", zone = "head", frac = 1, killed = true },
}
local WEAPONS = { "pistol", "shotgun", "sniper", "smg", "handcannon", "grenade" }
local test = { weapon = 1, head = false, frac = 0.25, kill = false }
local demo_i = 0

-- Pause detection. RE9's pause type isn't known yet, so this watches the game itself: when the game is paused,
-- Leon's skeleton (and the camera) stop moving entirely, while in play the idle/breathing animation keeps
-- changing them every frame. Frozen for PAUSE_AFTER seconds = paused. F8 also freezes the meter by hand.
local PAUSE_AFTER = 0.15
local KEY_FREEZE = 0x77 -- F8
local pause = { paused = false, manual = false, key_was = false, still = 0, prev = nil, joint = nil, joint_name = nil,
                last_find = -10, src = "none" }

-- A joint of Leon's skeleton (fallback pause detection)
local function find_player_joint()
    pause.joint, pause.joint_name = nil, nil
    pcall(function()
        if not player_go then refresh_player() end
        local tf = player_go and player_go:call("get_Transform")
        if not tf then return end
        for _, n in ipairs({ "Spine_2", "Spine_1", "Head_0", "Neck_0", "Hip" }) do
            local ok, j = pcall(tf.call, tf, "getJointByName", n)
            if ok and j then pause.joint, pause.joint_name = j, n; return end
        end
    end)
end

-- The game's own pause state: app.PauseManager._CurrentPauseSystems is non-zero in the pause menu, inventory,
-- map, etc. (style_probe2). nil if the manager can't be read.
local function game_paused()
    local pm = sdk.get_managed_singleton("app.PauseManager")
    if not pm then return nil end
    local ok, v = pcall(pm.get_field, pm, "_CurrentPauseSystems")
    if not ok or type(v) ~= "number" then return nil end
    return v ~= 0
end

-- Cutscenes don't stop the game systems (pause systems stay 0) but set pause *types* in
-- app.PauseManager._CurrentPauseTypeBits. app.PauseTypeBits lists the types in bit order (Loading = 1, StopUpdate =
-- 2 (pause menu), Movie = 4, Cutscene = 8, CutsceneMenu = 16, ...), matching style_probe2's log: 8 during cutscenes,
-- 24 when pausing one, 2 in the pause menu. The mask is built from those names (bit = declaration index, unless the
-- static object carries its own value).
local CUTSCENE_TYPES = { Loading = true, Movie = true, Cutscene = true, CutsceneMenu = true, LevelStartWait = true,
                         ScenarioJump = true, WaitLoad = true }
local cutscene_mask = nil
local function build_cutscene_mask()
    local td = sdk.find_type_definition("app.PauseTypeBits")
    if not td then return 0 end
    local mask, idx = 0, 0
    for _, f in ipairs(td:get_fields() or {}) do
        local name = f:get_name()
        local ft = f:get_type()
        if f:is_static() and ft and ft:get_full_name() == "app.PauseTypeBits" and name ~= "None" then
            local bit = 1 << idx
            local okv, obj = pcall(f.get_data, f, nil)
            if okv and obj then
                for _, vf in ipairs({ "_Value", "Value", "<Value>k__BackingField", "_Bits" }) do
                    local okb, b = pcall(obj.get_field, obj, vf)
                    if okb and math.type(b) == "integer" and b > 0 then bit = b; break end
                end
            end
            if CUTSCENE_TYPES[name] then mask = mask | bit end
            idx = idx + 1
        end
    end
    return mask
end

local function cutscene_now()
    local pm = sdk.get_managed_singleton("app.PauseManager")
    if not pm then return false end
    cutscene_mask = cutscene_mask or build_cutscene_mask()
    local ok, bits = pcall(pm.get_field, pm, "_CurrentPauseTypeBits")
    if not ok or math.type(bits) ~= "integer" then return false end
    pause.type_bits = bits
    return (bits & cutscene_mask) ~= 0
end

local function push3(out, v) if v then out[#out + 1] = v.x; out[#out + 1] = v.y; out[#out + 1] = v.z end end
local function push4(out, q) if q then push3(out, q); out[#out + 1] = q.w end end

-- Numbers that change every frame while the game runs
local function pause_signature()
    local sig, src = {}, {}
    if pause.joint then
        local ok = pcall(function()
            push3(sig, pause.joint:call("get_Position"))
            push4(sig, pause.joint:call("get_LocalRotation"))
        end)
        if ok then src[#src + 1] = "Leon " .. pause.joint_name else pause.joint = nil end
    end
    pcall(function()
        local cam = sdk.get_primary_camera()
        local tf = cam and cam:call("get_GameObject"):call("get_Transform")
        if tf then
            push3(sig, tf:call("get_Position"))
            push4(sig, tf:call("get_Rotation"))
            src[#src + 1] = "camera"
        end
    end)
    return sig, table.concat(src, " + ")
end

local function update_pause(rdt, real)
    local down = reframework:is_key_down(KEY_FREEZE)
    if down and not pause.key_was then pause.manual = not pause.manual end
    pause.key_was = down
    local gp = game_paused()
    in_cutscene = cfg.pause_detect and cutscene_now() or false
    if gp ~= nil then
        pause.src = "game pause flag"
        pause.paused = pause.manual or (cfg.pause_detect and (gp or in_cutscene))
        pause.menu = pause.manual or (cfg.pause_detect and gp) -- the real pause menu only (cutscenes keep running)
        return
    end
    if not pause.joint and real - pause.last_find > 2.0 then pause.last_find = real; find_player_joint() end
    local sig, src = pause_signature()
    pause.src = src ~= "" and src or "none"
    local same = pause.prev ~= nil and #sig > 0 and #sig == #pause.prev
    if same then
        for i = 1, #sig do
            if math.abs(sig[i] - pause.prev[i]) > 1e-7 then same = false; break end
        end
    end
    pause.prev = sig
    pause.still = same and pause.still + rdt or 0
    -- Camera alone is a weak signal (it can sit still in play), so it needs longer
    local after = pause.joint and PAUSE_AFTER or 1.0
    pause.paused = pause.manual or (cfg.pause_detect and pause.still >= after)
    pause.menu = pause.paused
end

----------------------------------------------------------------------------------------------------------------
-- Combat music: DMC5's Devil Trigger, driven by the game's battle state and the style rank.
-- Battle state: app.PlayerBattleStateDriver.CurrentBattleState (app.PlayerDefine.BattleState: NonBattle, Battle,
-- BattleInterval), read after updateBattleState. Music: two pre-rendered loops from DMC5's own playlists
-- (scripts/render_dt.py): calm (verses) and intense (chorus), 4 channels each = quad (front + rear, both carry the
-- vocals), folded down to stereo. Battle starts -> calm. Rank >= intense_rank -> crossfade to the intense loop
-- (from its intro), as DMC5 switches on style; back to calm after the rank stays <= calm_rank for calm_after s.
-- Battle over (NonBattle) -> fade out. Paused game -> music paused.

local MUSIC = {
    calm = { slot = 1, file = "snd/dt_calm" },
    intense = { slot = 2, file = "snd/dt_intense" },
}
local battle = { state = nil, name = "unknown", forced = false }
local music = { on = false, part = nil, level = {}, target = {}, fade = {}, low_since = nil, paused = false,
                err = nil, loaded = false, pending = nil, switch_at = 0 }

do
    local td = sdk.find_type_definition("app.PlayerBattleStateDriver")
    local m = td and td:get_method("updateBattleState")
    if m then
        sdk.hook(m, function(args)
            local drv = sdk.to_managed_object(args[2])
            if not drv then return end
            local ok, v = pcall(drv.call, drv, "get_CurrentBattleState")
            if ok and type(v) == "number" and v ~= battle.state then
                battle.state = v
                battle.name = enum_name("app.PlayerDefine.BattleState", v) or tostring(v)
                note("battle state: " .. battle.name)
            end
        end, function(retval) return retval end)
    else
        battle.name = "app.PlayerBattleStateDriver.updateBattleState not found"
    end
end

local function in_battle()
    if not playing_leon() then return false end
    return battle.forced or battle.name == "Battle" or battle.name == "BattleInterval"
end

local function load_music()
    if music.loaded or not P or not P.music_play then return end
    music.loaded = true
    for _, part in pairs(MUSIC) do
        local id = P.load_sound(part.file .. ".wav")
        local ok, loop = pcall(json.load_file, "dmc_style/" .. part.file .. ".json")
        if not id then music.err = "not installed (optional: import it from your own DMC5)" end
        part.id = id
        part.loop = ok and type(loop) == "table" and loop or {}
    end
    for _, part in pairs(MUSIC) do P.music_stop(part.slot) end -- voices left over from a script reset
end

local function start_part(name, fade_in)
    local part = MUSIC[name]
    if part.id and P.music_play(part.slot, part.id, part.loop.loop_begin or 0, part.loop.loop_length or 0) then
        music.level[name] = 0
        music.target[name] = 1
        music.fade[name] = fade_in or 1.0
    end
end

-- Devil Trigger runs at 160 BPM: one bar = 1.5 s, and every segment cue in the bank sits on that grid. Both renders
-- start on a downbeat and their loop lengths are whole bars, so the bar phase of a playing part is its loop-mapped
-- position modulo one bar. Returns seconds until that part's next bar line (nil if unknown).
local BAR_S = 1.5
local function secs_to_next_bar(name)
    local part = MUSIC[name]
    local pos = P.music_pos and P.music_pos(part.slot)
    if not pos then return nil end
    local rate = part.loop.rate or 48000
    local lb, ll = part.loop.loop_begin or 0, part.loop.loop_length or 0
    if ll > 0 and pos >= lb + ll then pos = lb + (pos - lb) % ll end
    local bar = BAR_S * rate
    local wait = (bar - pos % bar) / rate
    if wait < 0.08 then wait = wait + BAR_S end -- too close to schedule reliably: take the next one
    return wait
end

-- Switch parts on the next bar of the playing part: the old part fades out over 2.5 s, the new one starts from its
-- intro (on the downbeat) and fades in over 0.3 s
local function switch_to(name)
    if music.pending == name then return end
    music.pending = name
    music.switch_at = now() + (secs_to_next_bar(music.part) or 0)
end

local function do_pending_switch()
    if not music.pending or now() < music.switch_at then return end
    local from, to = music.part, music.pending
    music.pending, music.part = nil, to
    music.target[from] = 0
    music.fade[from] = 2.5
    start_part(to, 0.3)
end

local function stop_all_music()
    for name, part in pairs(MUSIC) do
        P.music_stop(part.slot)
        music.level[name] = nil
        music.target[name] = nil
    end
    music.on, music.part, music.pending = false, nil, nil
end

local function approach(v, target, rate, dt)
    if v < target then return math.min(target, v + rate * dt) end
    return math.max(target, v - rate * dt)
end

-- music only plays for a fight that activated the meter
local function music_battle() return in_battle() and st.activated end

local function update_music(rdt)
    if not (P and P.music_play) then return end
    load_music()
    if not cfg.music or music.err then
        if music.on then stop_all_music() end
        return
    end
    -- pause with the game
    if pause.paused ~= music.paused then
        music.paused = pause.paused
        for name, part in pairs(MUSIC) do if music.level[name] then P.music_pause(part.slot, music.paused) end end
    end
    if music.paused then return end

    if music_battle() then
        if not music.on then
            music.on = true
            music.part = "calm"
            start_part("calm")
        end
        local r = st.rank
        if music.part == "calm" and r >= cfg.intense_rank then
            switch_to("intense")
        elseif music.part == "intense" then
            if r <= cfg.calm_rank then
                music.low_since = music.low_since or now()
                if now() - music.low_since > cfg.calm_after then switch_to("calm") end
            else
                music.low_since = nil
            end
        end
        do_pending_switch()
        local cur = music.part and MUSIC[music.part]
        local alive = cur and music.level[music.part] ~= nil and (not P.music_pos or P.music_pos(cur.slot) ~= nil)
        if cur and not alive and now() - (music.retry_at or -10) > 2.0 then
            music.retry_at = now()
            music.level[music.part] = nil
            start_part(music.part, 1.0)
        end
    elseif music.on then
        music.pending = nil
        for name in pairs(music.level) do
            music.target[name] = 0
            music.fade[name] = 3.0
        end
    end

    local any = false
    for name, part in pairs(MUSIC) do
        local lv = music.level[name]
        if lv then
            local fade = 1 / math.max(0.05, music.fade[name] or 1.0)
            lv = approach(lv, music.target[name], fade, rdt)
            music.level[name] = lv
            if lv <= 0 and music.target[name] <= 0 then
                P.music_stop(part.slot)
                music.level[name] = nil
            else
                any = true
                local v = cfg.music_volume * lv -- front and rear pairs are summed into L/R (renders normalised for that)
                P.music_mix(part.slot, v, v)
            end
        end
    end
    if music.on and not any and not music_battle() then music.on, music.part = false, nil end
    st.music_on = music.on -- the HUD's spectrum arc dances harder with the music
end

-- A loaded save (or any scene change) replaces Leon's character: his HitPoint object changes. Reset the meter and
-- the music then, so neither carries over into the loaded save.
local seen_player, last_player_poll = nil, -10
local function reset_meter(why)
    st.rank, st.gauge, st.total = 0, 0, 0
    st.history, st.kills, st.last_weapon = {}, {}, nil
    st.feed, st.announced = {}, {}
    pending_hits, recent_hp = {}, {}
    if P and P.music_play then stop_all_music() end
    battle.state, battle.name = nil, "unknown"
    st.session_cancel = true -- a loaded save also drops the fight in progress (no card for it)
    st.activated, st.engaged = false, {}
    note("meter reset: " .. why)
end

local busy_since = nil
local function update_busy()
    local inv = false
    if player_hp_obj then
        local ok, v = pcall(player_hp_obj.call, player_hp_obj, "get_Invincible")
        inv = ok and v == true
    end
    if inv and not busy_since then busy_since = os.clock()
    elseif not inv and busy_since then
        local d = os.clock() - busy_since
        if d > 0.5 and st.rank > 0 then note(string.format("Leon busy (invincible) %.1f s: hold frozen", d)) end
        busy_since = nil
    end
    if st.finisher_since and os.clock() - st.finisher_since > cfg.finisher_freeze_max then
        note("finisher freeze ended (no hit within " .. cfg.finisher_freeze_max .. " s)")
        st.finisher_since = nil
    end
    st.leon_busy = (inv or st.finisher_since ~= nil) and cfg.freeze_when_busy
end

local function watch_player()
    if os.clock() - last_player_poll < 0.5 then return end
    last_player_poll = os.clock()
    refresh_player()
    if seen_player ~= nil and player_hp_addr ~= seen_player then reset_meter("save loaded / scene changed") end
    seen_player = player_hp_addr
end

----------------------------------------------------------------------------------------------------------------
-- Combat sessions and the FINAL RANK card. A session runs while the game reports battle (in_battle()). The rank is
-- integrated over game time (pauses and cutscenes don't count), but only after the opening climb: averaging starts
-- the first time the rank goes down (damage, miss or drain). A fight with no drop at all ("flawless climb") scores
-- the highest rank reached, so a short perfect fight can still end on SSS.
-- When the player has been out of battle for cfg.session_end_s, the card shows the time-weighted average rank,
-- the highest rank, style points, kills and duration, and the meter is cleared so the next fight starts at zero.
-- Battle returning within cfg.session_end_s continues the same session.

local session = { active = false, secs = 0, rank_sum = 0, best = 0, out_since = nil, climbing = true, prev = 0 }
local final = nil -- the card being shown: { rank, avg, best, points, kills, secs, t0 }
local session_last_t = nil

local function clear_meter()
    st.rank, st.gauge, st.total = 0, 0, 0
    st.history, st.kills, st.last_weapon = {}, {}, nil
    st.feed, st.announced = {}, {}
    st.activated, st.engaged = false, {}
end

-- The fight tracking and the card run on their own clock: it keeps going through cutscenes (fights often end in
-- one, and the card should still appear) and stops only in the pause menu. Cutscene time is not averaged.
local session_clock = 0
local function update_session()
    local t = session_clock
    local dt = session_last_t and math.max(0, math.min(0.1, t - session_last_t)) or 0
    session_last_t = t
    if st.session_cancel then
        st.session_cancel = nil
        session.active, session.out_since, final = false, nil, nil
    end
    if not cfg.final_rank then return end
    if in_battle() then
        session.out_since = nil
        if not session.active then
            session.active, session.secs, session.rank_sum, session.best = true, 0, 0, 0
            session.climbing, session.prev, session.started = true, 0, t
            st.session_points, st.session_kills = 0, 0
            st.announced = {}
            if final then final.closing = final.closing or t end -- a new fight dismisses the old card
        end
        if session.climbing and st.rank < session.prev then session.climbing = false end -- first drop
        session.prev = st.rank
        session.best = math.max(session.best, st.rank)
        if not session.climbing and not in_cutscene then
            session.secs = session.secs + dt
            session.rank_sum = session.rank_sum + math.max(1, st.rank) * dt
        end
    elseif session.active then
        session.out_since = session.out_since or t
        if t - session.out_since >= cfg.session_end_s then
            session.active = false
            -- only fights where something happened get a card
            if (st.session_points or 0) > 0 and session.best > 0 and st.activated then
                -- no drop (or barely any time after one): the climb itself is the result
                local flawless = session.climbing or session.secs < 2
                local avg = flawless and session.best or session.rank_sum / session.secs
                local fr = math.max(1, math.min(#RANKS, math.floor(avg + 0.5)))
                final = { rank = fr, avg = avg, best = math.max(1, session.best), points = st.session_points or 0,
                          kills = st.session_kills or 0, secs = session.out_since - session.started, flawless = flawless, t0 = t }
                local takes = assets.voice[fr] -- DMC5 calls the result out
                if P and cfg.announcer and takes and #takes > 0 then P.play(takes[1], cfg.volume) end
                note(string.format("final rank %s (%s)", RANKS[fr], flawless and "flawless climb"
                    or string.format("average %.2f over %.0f s after the climb", avg, session.secs)))
            end
            clear_meter()
        end
    end
end

local FINAL_SHOW_S = 7.0
local function draw_final()
    if not final or not P then return end
    local t = session_clock
    local age = t - final.t0
    local life = final.closing and (final.closing - final.t0 + 0.4) or FINAL_SHOW_S
    if age > life then final = nil; return end
    local sw, sh = P.screen()
    if not sw or sw == 0 then return end
    local s = sh / 1080 * cfg.scale
    local r = final.rank
    local gc = GLOW[r]
    local A = assets.fx
    local alpha = smooth(age / 0.35) * (1 - smooth((age - (life - 0.6)) / 0.6))
    local cx, cy = sw * cfg.x, sh * cfg.y + 30 * s
    local size = 270 * s
    local k = smooth(age / 0.3)
    local pop = 1.8 - 0.8 * k

    -- backing panel
    P.rect(cx - 250 * s, cy - size * 0.75, 560 * s, size * 1.75, 0, 0, 0, 0.45 * alpha)
    P.text("FINAL RANK", cx + 30 * s, cy - size * 0.72, 40 * s, 1, 0.92, 0.75, alpha, 1)

    P.blend(true)
    if A.glow[r] then
        local gw = size * 1.5 * pop
        P.image(A.glow[r], cx - gw / 2, cy - gw / 2, gw, gw, alpha * GLOW_STRENGTH[r] * (0.9 + 0.1 * math.sin(t * 3)))
    end
    if A.ring and age < 0.6 then
        local rk = smooth(age / 0.6)
        local rw = size * (0.7 + 1.6 * rk)
        P.image(A.ring, cx - rw / 2, cy - rw / 2, rw, rw, (1 - rk) * 0.9, 0, gc[1], gc[2], gc[3])
    end
    if A.flash[r] and age < 0.35 then
        local fw = size * pop
        P.image(A.flash[r], cx - fw / 2, cy - fw / 2, fw, fw, (1 - age / 0.35) * 0.9)
    end
    P.blend(false)
    local L = assets.letter[r]
    if L and L.id then
        local w = size * pop
        P.image(L.id, cx - w / 2, cy - w / 2, w, w, alpha * k)
    end
    local W = assets.word[r]
    if W and W.id then
        local wk = smooth((age - 0.15) / 0.3)
        local wh = W.h * s * 0.75
        local ww = W.w / W.h * wh
        P.image(W.id, cx + size * 0.4 + (1 - wk) * 100 * s, cy - wh * 0.5, ww, wh, alpha * wk)
    end

    -- stats
    local m = math.floor(final.secs / 60)
    local lines = {
        final.flawless and "FLAWLESS CLIMB" or string.format("AVERAGE  %s   (%.1f)", RANKS[r], final.avg),
        string.format("HIGHEST  %s", RANKS[final.best]),
        string.format("STYLE  %d     KILLS  %d     TIME  %d:%02d", final.points, final.kills, m, math.floor(final.secs - m * 60)),
    }
    local sk = smooth((age - 0.35) / 0.4)
    for i, line in ipairs(lines) do
        P.text(line, cx + 30 * s, cy + size * 0.58 + (i - 1) * 34 * s, 28 * s, 1, 1, 1, alpha * sk * 0.95, 1)
    end
end


-- Screenshot mode: holds a chosen rank with a random-looking gauge until switched off, so each rank can be captured
-- in the middle of real combat. Real hits don't move the rank or gauge and nothing drains, but they still show in
-- the event feed and add to the points, so the HUD matches what Leon is doing.
local photo = { on = false, rank = 7, gauge = 0.6, points = nil }
local function photo_shuffle()
    photo.gauge = 0.25 + math.random() * 0.65
    photo.points = math.floor((photo.rank * 1800 + math.random(0, 1500)) / 10) * 10 -- applied once, then real hits add
end
local function photo_apply()
    st.photo = photo.on
    if not photo.on then return end
    if st.rank ~= photo.rank then
        st.announced = st.announced or {}
        st.announced[photo.rank] = true -- no announcer while posing
        st.rank, st.change_dir, st.last_change = photo.rank, 1, now() -- plays the rank-up entrance
    end
    st.gauge, st.activated = photo.gauge, true
    if photo.points then st.total, photo.points = photo.points, nil end
    st.last_action = now()
end

local real0 = os.clock()
local last_real = 0
re.on_frame(function()
    local real = os.clock() - real0
    local rdt = math.min(0.1, real - last_real)
    last_real = real
    update_pause(rdt, real)
    local dt = pause.paused and 0 or rdt
    game_t = game_t + dt
    local t = now()
    P = P or dmc_style
    if not P then return end
    load_assets()
    if demo.on and t >= demo.next then
        demo_i = demo_i % #DEMO_SEQ + 1
        local h = {}
        for k, v in pairs(DEMO_SEQ[demo_i]) do h[k] = v end
        add_action(h)
        demo.next = t + 0.45
        if st.rank == #RANKS and st.gauge >= 1 then demo.on = false end
    end
    if not pause.paused then flush_hits(false) end
    watch_player()
    update_busy()
    sweep_shots()
    if cfg.enabled then update(dt) end
    photo_apply()
    update_music(rdt)
    st.in_battle = in_battle() -- for hooks defined before in_battle (resupply)
    st.no_enemies = cfg.freeze_without_enemies and not battle.forced and battle.name ~= "Battle"
    if st.in_battle then
        st.out_battle_since = nil
        if not st.activated then
            local n, boss = engaged_status()
            if battle.forced or n >= cfg.activate_enemies or boss then
                st.activated = true
                note(battle.forced and "meter activated (forced battle)" or boss and "meter activated: boss"
                    or string.format("meter activated: %d enemies", n))
            end
        end
    elseif st.activated then
        st.out_battle_since = st.out_battle_since or os.clock()
        if os.clock() - st.out_battle_since > cfg.session_end_s + 1 then st.activated = false end
    elseif st.rank > 0 and not st.in_battle then
        -- a lone weak enemy: its silent points are dropped when the fight is over
        st.out_battle_since = st.out_battle_since or os.clock()
        if os.clock() - st.out_battle_since > cfg.session_end_s then
            st.rank, st.gauge, st.total, st.feed, st.engaged = 0, 0, 0, {}, {}
        end
    end
    if not pause.menu then session_clock = session_clock + rdt end
    if cfg.enabled and playing_leon() and not pause.menu then update_session() end
    P.begin_frame()
    if cfg.enabled and playing_leon() then
        if not in_cutscene then draw_hud() end
        draw_final() -- the FINAL RANK card shows during cutscenes too
    end
    P.end_frame()
end)

re.on_draw_ui(function()
    if not imgui.tree_node("DMC Style") then return end
    if not P then
        imgui.text("dmc_style plugin NOT loaded: put dmc_style.dll in reframework\\plugins\\")
    elseif assets.err then
        imgui.text("Assets: " .. assets.err)
    end
    local changed, v
    changed, v = imgui.checkbox("Enabled", cfg.enabled); if changed then cfg.enabled = v; save_cfg() end
    changed, v = imgui.checkbox("Announcer", cfg.announcer); if changed then cfg.announcer = v; save_cfg() end
    changed, v = imgui.checkbox("Count game hits (experimental)", game_events); if changed then game_events = v end
    changed, v = imgui.checkbox("Show points", cfg.show_points); if changed then cfg.show_points = v; save_cfg() end
    imgui.same_line()
    changed, v = imgui.checkbox("Show event names", cfg.show_feed); if changed then cfg.show_feed = v; save_cfg() end
    changed, v = imgui.checkbox("Leon only", cfg.leon_only); if changed then cfg.leon_only = v; save_cfg() end
    imgui.same_line()
    imgui.text("playing as: " .. playing_as .. " / " .. playing_kind .. (playing_as == "cp_A000" and " (Leon)" or "")
        .. (playing_leon() and "" or "  -> mod idle"))
    changed, v = imgui.checkbox("No drain while no enemy is engaging", cfg.freeze_without_enemies)
    if changed then cfg.freeze_without_enemies = v; save_cfg() end
    changed, v = imgui.checkbox("Final Rank card after each fight", cfg.final_rank)
    if changed then cfg.final_rank = v; save_cfg() end
    imgui.same_line()
    imgui.text(not session.active and "no fight" or session.climbing and "fight: climbing (not averaged yet)"
        or string.format("fight: averaging %.0f s, average %.2f", session.secs,
            session.secs > 0 and session.rank_sum / session.secs or 0))
    changed, v = imgui.checkbox("Combat music (Devil Trigger)", cfg.music); if changed then cfg.music = v; save_cfg() end
    imgui.same_line()
    changed, v = imgui.checkbox("Force battle (test)", battle.forced); if changed then battle.forced = v end
    changed, v = imgui.slider_float("Music volume", cfg.music_volume, 0, 2); if changed then cfg.music_volume = v; save_cfg() end
    imgui.text(string.format("Battle state: %s   music: %s%s", battle.name, music.on and (music.part or "fading") or "off",
        music.err and ("  (" .. music.err .. ")") or ((P and not P.music_play) and "  (plugin too old: needs v0.2)" or "")))
    changed, v = imgui.checkbox("Freeze meter while the game is paused", cfg.pause_detect)
    if changed then cfg.pause_detect = v; save_cfg() end
    imgui.text(string.format("Paused: %s%s%s  (watching: %s, pause types %s, cutscene mask %s)",
        pause.paused and "YES" or "no", in_cutscene and " [cutscene]" or "", pause.manual and " [F8 freeze on]" or "",
        pause.src, tostring(pause.type_bits), tostring(cutscene_mask)))
    changed, v = imgui.slider_float("Volume", cfg.volume, 0, 1); if changed then cfg.volume = v; save_cfg() end
    changed, v = imgui.slider_float("HUD scale", cfg.scale, 0.4, 2.0); if changed then cfg.scale = v; save_cfg() end
    changed, v = imgui.slider_float("HUD x", cfg.x, 0, 1); if changed then cfg.x = v; save_cfg() end
    changed, v = imgui.slider_float("HUD y", cfg.y, 0, 1); if changed then cfg.y = v; save_cfg() end
    changed, v = imgui.slider_float("Ranks lost at 50% HP", cfg.damage_rank_loss, 0, 5)
    if changed then cfg.damage_rank_loss = v; save_cfg() end

    imgui.separator()
    imgui.text(string.format("Rank: %s  gauge %.2f  points %d", st.rank > 0 and RANKS[st.rank] or "-", st.gauge, st.total))
    imgui.text("Hook: " .. hook_status)
    do
        local n, boss = engaged_status()
        imgui.text(string.format("Fight: %d enemies engaged%s, meter %s", n, boss and " (boss)" or "",
            st.activated and "ACTIVE" or "not active yet"))
    end
    imgui.text("Leon busy: " .. (st.finisher_since and "FINISHER (hold frozen)" or busy_since and "invincible (hold frozen)"
        or st.no_enemies and "no enemy engaging (hold frozen)" or "no"))
    imgui.text(string.format("Shots: %d fired, %d hit, %d missed, %d not counted", shots.fired, shots.hit, shots.missed,
        shots.ignored))
    local unk = {}
    for id in pairs(last_unknown) do unk[#unk + 1] = id end
    if #unk > 0 then imgui.text("Unrecognised weapon IDs (scored as generic weapons): " .. table.concat(unk, ", ")) end
    imgui.text("Player HitPoint: " .. (player_hp_addr ~= 0 and string.format("0x%X", player_hp_addr) or "not found"))

    imgui.separator()
    imgui.text("Test (fake events):")
    changed, v = imgui.combo("Test weapon", test.weapon, WEAPONS); if changed then test.weapon = v end
    changed, v = imgui.slider_float("Test damage (% of enemy HP)", test.frac * 100, 1, 100)
    if changed then test.frac = v / 100 end
    changed, v = imgui.checkbox("Headshot", test.head); if changed then test.head = v end
    imgui.same_line()
    changed, v = imgui.checkbox("Kills", test.kill); if changed then test.kill = v end
    if imgui.button("Fire test hit") then
        local w = WEAPONS[test.weapon]
        add_action({ kind = w == "grenade" and "explosive" or "gun", weapon = w, zone = test.head and "head" or "body",
                     frac = test.frac, killed = test.kill })
    end
    for _, k in ipairs({ "melee", "kick", "finisher", "parry" }) do
        imgui.same_line()
        if imgui.button(k) then add_action({ kind = k, killed = test.kill }) end
    end
    if imgui.button("Get hit 10%") then take_hit(0.10) end
    imgui.same_line()
    if imgui.button("Get hit 25%") then take_hit(0.25) end
    imgui.same_line()
    if imgui.button("Get hit 50%") then take_hit(0.50) end
    imgui.same_line()
    if imgui.button(demo.on and "Stop demo" or "Demo: climb to SSS") then demo.on = not demo.on end

    imgui.separator()
    imgui.text("Screenshot mode")
    changed, v = imgui.checkbox("Hold this rank", photo.on)
    if changed then
        photo.on = v
        if v then photo_shuffle() end
    end
    imgui.same_line()
    changed, v = imgui.combo("##photo_rank", photo.rank, RANKS)
    if changed then photo.rank = v; photo_shuffle() end
    imgui.same_line()
    if imgui.button("New random gauge") then photo_shuffle() end
    imgui.text("(the event lines show what you actually do while posing)")
    if imgui.button("Reset meter") then st.rank = 0; st.gauge = 0; st.total = 0; st.history = {} end
    for _, line in ipairs(st.log) do imgui.text(line) end
    imgui.tree_pop()
end)
