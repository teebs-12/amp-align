-- @description Amp Align: blend guitar amp tones in phase: line up a duplicated guitar track's timing, polarity and phase with the original, and compare amps
-- @version 0.8.0
-- @author teebs-12
-- @link https://github.com/teebs-12/amp-align
-- @changelog
--   Phase Align is now Amp Align, a script for blending guitar amp tones. It works as before.
--   - Projects aligned with Phase Align keep their results, and its level match plugin is taken over.
--   - If you had Phase Align from this repository: uninstall it, and run "Script: AmpAlign.lua" from now on.
--
--   Compare amps on the copy track, each one lined up with the master.
--   - Each amp choice lives in its own container with its own pedals, so you can shape every tone to taste first,
--     then blend it with the master in phase. Containers are amp choices by themselves; Amps... also picks single
--     plugins.
--   - One lit button per amp (named after the plugins in it; Guitar Rig shows the amp loaded in its rack). Click it,
--     or press 1-9 / 0, to switch while playing: each amp's own timing, polarity and phase rotation go in.
--   - Align (the amp that is on), Align all amps, and an Align button on any amp marked "changed since aligned"
--     (a pedal in its container was added, removed or switched).
--   - Right-click an amp button to add a pedal in front of it: pick it in REAPER's FX browser and Amp Align puts
--     it in that amp's container (a plain amp plugin is wrapped in a container named after it).
--   - Level match (green on / red off): every amp plays as loud as the amp at the top of the list, so the louder
--     one doesn't win the comparison. The copy's fader still sets the blend.
--   Also new since 0.4.0:
--   - Results are saved in the project and shown again when you reopen Amp Align; REAPER's undo / redo is followed.
--   - Reset: a clean slate for the copy (offset off, polarity normal, Phase Rotator and level match removed).
--   - Undo goes back one step and says so.
-- @about
--   For guitarists who blend two amp tones from one performance.
--
--   Record a guitar, duplicate the track and put a different amp sim, cab IR or re-amp chain on the copy. The copy
--   now comes out a little early or late (latency a plugin doesn't report, a cab IR with pre-delay), and sometimes
--   with its polarity flipped. Blended with the original, the guitars thin out, lose low end and comb-filter.
--
--   Select the original guitar (the master) and run Amp Align, then pick the copy (the track under the master is
--   offered first). It renders both tracks with their FX in the background, works out how far the copy is early
--   or late and whether its polarity is flipped, and fixes that with the copy's track playback offset and polarity
--   button. A phase rotation slider shows the match live while you drag. Then press play and listen; the A/B
--   button compares with how it was.
--
--   Compare amps on the copy: each amp lives in its own container with its own pedals in front, so you can mould
--   every tone to taste first, then blend it with the master in phase. Amp Align lines up each amp's timing,
--   polarity and phase rotation, gives each a lit button (keys 1-9 / 0) to switch while playing, and Level match
--   keeps the comparison fair.
--
--   Formerly Phase Align.
--
--   Requires REAPER 6.20+ and ReaImGui 0.10+ (ReaPack: ReaTeam Extensions); containers need REAPER 7.06+.
-- @provides
--   [nomain] lib/*.lua

local SCRIPT_NAME = "Amp Align"

local function fail(msg) reaper.ShowMessageBox(msg, SCRIPT_NAME, 0) end

if not reaper.ImGui_GetBuiltinPath then
  fail(SCRIPT_NAME .. " needs the ReaImGui extension.\n\n" ..
    "Install it: Extensions → ReaPack → Browse packages → search “ReaImGui” → right-click → Install → Apply,\n" ..
    "then restart REAPER.")
  return
end
local script_dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])") or "./"
package.path = script_dir .. "lib/?.lua;" .. reaper.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local ok, ImGui = pcall(function() return require("imgui")("0.10") end)
if not ok then
  fail(SCRIPT_NAME .. " needs ReaImGui 0.10 or newer (update it with Extensions → ReaPack → Synchronize packages).\n\n" ..
    tostring(ImGui))
  return
end

-- Re-running the action closes the window; the action shows as on while the window is open (REAPER 7.03+).
if reaper.set_action_options then reaper.set_action_options(1 | 4) end
reaper.atexit(function()
  if reaper.set_action_options then reaper.set_action_options(8) end
end)

local A = require("align")
local S = require("session")

local OK_COL, WARN_COL, ERR_COL, DIM_COL = 0x7FD17FFF, 0xE8B04BFF, 0xE06C6CFF, 0x9A9A9AFF
local AMP_ON, AMP_ON_HOV = 0x2F7D3AFF, 0x3A9447FF     -- green: the amp that is playing
local LEVEL_ON, LEVEL_ON_HOV = 0x2F7D3AFF, 0x3A9447FF   -- Level match button: green when on,
local LEVEL_OFF, LEVEL_OFF_HOV = 0x8E2F2FFF, 0xA83A3AFF -- red when off
local AMP_KEYS = { ImGui.Key_1, ImGui.Key_2, ImGui.Key_3, ImGui.Key_4, ImGui.Key_5, ImGui.Key_6, ImGui.Key_7,
  ImGui.Key_8, ImGui.Key_9, ImGui.Key_0 }

local ctx = ImGui.CreateContext(SCRIPT_NAME)
local st = {
  results = {},      -- one row per aligned amp (amp_id "" = the whole track, when it has no amps)
  status = "",
  status_col = DIM_COL,
  pending = nil,     -- { jobs, finish } waiting to run (one frame later, so the window can say so first)
  wait = 0,
  hearing = "fixed", -- or "orig" (A/B)
  undo_stack = {},   -- this window's own undo points, oldest first: { name = "...", kind = "..." }
  sig = nil,         -- fingerprint of the records saved on the tracks (see watch_records)
  next_watch = 0,
  level = reaper.GetExtState("PhaseAlign", "level_match") ~= "0",
  amp_cache = {},    -- track GUID -> { t, list }
  pedal = nil,       -- waiting for a pedal from the FX browser: { tr, amp_id, amp_label, before, sel }
}

local function set_status(s, col)
  st.status, st.status_col = s, col or DIM_COL
end

local function valid(tr) return tr and reaper.ValidatePtr(tr, "MediaTrack*") end
local function guid(tr) return reaper.GetTrackGUID(tr) end

-- The amp choices on a track (read again at most every 0.3 s, and after the window's own changes).
local function amps_of(tr)
  local g = guid(tr)
  local c = st.amp_cache[g]
  local now = reaper.time_precise()
  if not c or now - c.t > 0.3 then
    pcall(S.name_containers, tr) -- keep the names of Amp Align's containers up to date in REAPER
    c = { t = now, list = S.amps(tr) }
    st.amp_cache[g] = c
  end
  return c.list
end

local function forget_amps() st.amp_cache = {} end

local function row_for(g, amp_id)
  for _, r in ipairs(st.results) do
    if r.clone_guid == g and (r.amp_id or "") == (amp_id or "") then return r end
  end
end

-- Any saved result on the track: they all share its "before Amp Align" settings.
local function base_for(g)
  for _, r in ipairs(st.results) do
    if r.clone_guid == g and r.orig and r.fixed then return r end
  end
end

-- The row for what the track plays now: its amp that is on (or the whole track, without amps).
local function current_row(tr)
  local amps = amps_of(tr)
  if #amps == 0 then return row_for(guid(tr), ""), nil, amps end
  local active = S.active_amp(amps)
  return active and row_for(guid(tr), active.id), active, amps
end

-- Tracks shown in the window: those with results, plus the track in the menu (so Amps... is always there).
local function shown_tracks()
  local out = {}
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    local g = guid(tr)
    local has = false
    for _, r in ipairs(st.results) do
      if r.clone_guid == g then has = true break end
    end
    if has or (tr == st.target and tr ~= st.master) then
      out[#out + 1] = tr
    end
  end
  return out
end

-- Measuring data kept in memory only: carried over when a row is read again from its record, if the record still
-- comes from the same run.
local CARRY = { "an", "ref_audio", "t0", "t1", "off_an", "change_an", "rot0", "measure", "first", "rot_error",
  "curve", "curve_key", "last_error" }

-- Rebuild the rows from the records saved on the tracks (on launch, after each change, after undo / redo).
local function load_rows()
  local old = {}
  for _, r in ipairs(st.results) do old[r.clone_guid .. "|" .. (r.amp_id or "")] = r end
  local rows = valid(st.master) and S.load_records(st.master) or {}
  local in_rows = {}
  for _, r in ipairs(rows) do
    local key = r.clone_guid .. "|" .. (r.amp_id or "")
    in_rows[key] = true
    local o = old[key]
    if o and o.run == r.run then
      for _, k in ipairs(CARRY) do r[k] = o[k] end
      if r.an then r.loaded = nil end
      S.sync(r)
    end
  end
  -- Rows whose alignment failed this time (nothing saved for them) stay until the window closes.
  local mg = valid(st.master) and guid(st.master)
  for _, o in ipairs(st.results) do
    if o.status ~= "done" and o.status ~= "weak" and not in_rows[o.clone_guid .. "|" .. (o.amp_id or "")]
        and o.ref_guid == mg then
      rows[#rows + 1] = o
    end
  end
  st.results = rows
  st.sig = S.records_sig()
  forget_amps()
  -- A/B shows "original" when every track shown plays its original settings.
  local any, any_fixed = false, false
  for _, tr in ipairs(shown_tracks()) do
    local r = current_row(tr)
    if r and r.fixed then
      any = true
      if S.state_of(r) ~= "orig" then any_fixed = true end
    end
  end
  st.hearing = (any and not any_fixed) and "orig" or "fixed"
end

-- After each of the window's own changes: note the undo point and read the records again.
local function pushed(name, kind)
  if name and reaper.Undo_CanUndo2(0) == name then st.undo_stack[#st.undo_stack + 1] = { name = name, kind = kind } end
  load_rows()
end

-- REAPER's undo / redo (or anything else) changed a saved record: show the tracks as they are now.
local function watch_records()
  local now = reaper.time_precise()
  if st.pending or now < st.next_watch then return end
  st.next_watch = now + 0.5
  if S.records_sig() ~= st.sig then
    load_rows()
    set_status("The tracks changed outside this window (undo / redo, or the FX chain): read again.", WARN_COL)
  end
end

local function queue(jobs, finish)
  st.pending, st.wait = { jobs = jobs, finish = finish }, 2
  set_status(#jobs > 1 and string.format("Rendering and measuring %d amps / tracks… this takes a little while " ..
    "(REAPER may show render windows)", #jobs) or "Rendering and measuring… (REAPER may show a render window)",
    WARN_COL)
end

-- The track directly under the master (or, for the last track, the one above it).
local function track_below(master)
  local n = S.track_number(master)
  return reaper.GetTrack(0, n) or (n > 1 and reaper.GetTrack(0, n - 2)) or nil
end

-- Menu entries: the track under the master first, then every other track in order.
local function refresh_candidates()
  st.cands = {}
  if not valid(st.master) then return end
  local same = S.same_audio_set(st.master)
  local below = track_below(st.master)
  local function add(tr)
    local tag = same[guid(tr)] and "   (same audio)" or ""
    st.cands[#st.cands + 1] = { tr = tr, label = S.track_label(tr) .. tag }
  end
  if below then add(below) end
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    if tr ~= st.master and tr ~= below then add(tr) end
  end
end

-- The master is the track Amp Align was launched from (the selected one); "Use selected track" re-reads it.
local function pick_master()
  local tr = reaper.GetSelectedTrack(0, 0)
  if not tr then
    st.master, st.target = nil, nil
    set_status("Select the master track in REAPER, then click \"Use selected track\".", WARN_COL)
    return
  end
  st.master, st.target = tr, track_below(tr)
  refresh_candidates()
  st.results, st.undo_stack = {}, {}
  load_rows()
  local n = #st.results
  if n > 0 then
    set_status(string.format("Showing %s saved in this project. Re-align to measure again.",
      n == 1 and "the earlier result" or (n .. " earlier results")), DIM_COL)
  elseif st.target then
    set_status("Pick the track to line up from the menu, or click Align for the one shown.", DIM_COL)
  else
    set_status("There is no other track to line up.", WARN_COL)
  end
end

local function redraw()
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
end

local function set_hearing(which)
  for _, tr in ipairs(shown_tracks()) do
    local r = current_row(tr)
    if r then S.hear(r, which, st.level) end
  end
  st.hearing = which
  redraw()
end

-- What an amp with no result yet plays: the track as it was before Amp Align.
local function unaligned(g, amp_id, base)
  return { clone_guid = g, amp_id = amp_id, orig = base.orig, rot_added = base.rot_added, rot_start = base.rot_start }
end

-- Switch the track to one amp and put that amp's alignment (and level) in place. No undo point, like A/B.
local function choose_amp(tr, amp)
  S.select_amp(tr, amp.id)
  local g = guid(tr)
  local r, base = row_for(g, amp.id), base_for(g)
  if r and r.fixed then
    S.hear(r, st.hearing, st.level)
    set_status("Playing " .. amp.label .. ".", OK_COL)
  else
    if base then S.hear(unaligned(g, amp.id, base), "orig", false) end
    set_status("Playing " .. amp.label .. ": not aligned yet. Click Align.", WARN_COL)
  end
  forget_amps()
  redraw()
end

-- Runs inside the alignment's undo point: switch each track to the amp it should end on, with its alignment.
local function finisher(targets)
  return function(results)
    for _, t in ipairs(targets) do
      if valid(t.tr) and t.amp_id ~= "" then
        local g = guid(t.tr)
        -- The saved results (this run's included) carry each amp's Level match gain.
        local saved = S.track_rows(t.tr)
        local r, base = nil, saved[1] or base_for(g)
        for _, x in ipairs(saved) do
          if x.amp_id == t.amp_id then r = x end
        end
        S.select_amp(t.tr, t.amp_id)
        if r then
          S.hear(r, "fixed", st.level)
        elseif base then
          S.hear(unaligned(g, t.amp_id, base), "orig", false)
        end
      end
    end
  end
end

local function job_for(tr, amp, why)
  local g = guid(tr)
  local id = amp and amp.id or ""
  return { clone = tr, ref = st.master, why = why, amp_id = id, amp_label = amp and amp.label,
    prev = row_for(g, id), base = base_for(g) }
end

-- Align the track in the menu: the amp that is on (the first amp, if none is), or the whole track.
local function align_target()
  if not (valid(st.master) and valid(st.target) and st.target ~= st.master) then return end
  if st.hearing ~= "fixed" then set_hearing("fixed") end
  local amps = amps_of(st.target)
  if #amps == 0 then
    queue({ job_for(st.target, nil, "chosen by you") })
    return
  end
  local amp = S.active_amp(amps) or amps[1]
  queue({ job_for(st.target, amp, "chosen by you") }, finisher({ { tr = st.target, amp_id = amp.id } }))
end

-- Align one amp of a track (it needn't be the one playing), then go back to the amp that was on.
local function align_amp(tr, amp)
  if not (valid(st.master) and valid(tr)) then return end
  if st.hearing ~= "fixed" then set_hearing("fixed") end
  local back = S.active_amp(amps_of(tr)) or amp
  queue({ job_for(tr, amp, "chosen by you") }, finisher({ { tr = tr, amp_id = back.id } }))
  set_status("Rendering and measuring " .. amp.label .. "… (REAPER may show a render window)", WARN_COL)
end

-- Align every amp of the track in the menu, then go back to the amp that was on.
local function align_all()
  if not (valid(st.master) and valid(st.target)) then return end
  if st.hearing ~= "fixed" then set_hearing("fixed") end
  local amps = amps_of(st.target)
  if #amps == 0 then return end
  local back = S.active_amp(amps) or amps[1]
  local jobs = {}
  for _, a in ipairs(amps) do jobs[#jobs + 1] = job_for(st.target, a, "chosen by you") end
  queue(jobs, finisher({ { tr = st.target, amp_id = back.id } }))
end

local function realign()
  local jobs, targets = {}, {}
  for _, tr in ipairs(shown_tracks()) do
    local r, active, amps = current_row(tr)
    local f = r and S.track_by_guid(r.ref_guid) or st.master
    if valid(f) and (#amps == 0 and r or active) then
      local j = job_for(tr, active, r and r.why or "chosen by you")
      j.ref = f
      jobs[#jobs + 1] = j
      if active then targets[#targets + 1] = { tr = tr, amp_id = active.id } end
    end
  end
  if st.hearing ~= "fixed" then set_hearing("fixed") end
  if #jobs > 0 then queue(jobs, finisher(targets)) end
end

local function run_pending()
  local p = st.pending
  st.pending = nil
  local good, results, undo_name = pcall(S.run, p.jobs, p.finish)
  if not good then
    set_status("Error: " .. tostring(results), ERR_COL)
    reaper.ShowConsoleMsg("Amp Align error: " .. tostring(results) .. "\n")
    load_rows()
    return
  end
  -- New results replace the earlier row of the same amp. If it failed this time, the earlier result (still saved
  -- on the track) stays, with what went wrong.
  for _, r in ipairs(results) do
    local good_now = r.status == "done" or r.status == "weak"
    local old = row_for(r.clone_guid, r.amp_id)
    if old and not good_now and (old.status == "done" or old.status == "weak") then
      old.last_error = r.message or r.status
    elseif old then
      for i, x in ipairs(st.results) do
        if x == old then st.results[i] = r end
      end
    else
      st.results[#st.results + 1] = r
    end
  end
  pushed(undo_name, "run")
  st.hearing = "fixed"
  local bad = 0
  for _, r in ipairs(results) do
    if r.status ~= "done" and r.status ~= "weak" then bad = bad + 1 end
  end
  if bad > 0 then
    set_status("Finished, but not everything could be aligned: see below.", WARN_COL)
  else
    set_status("Done. Press play and listen.", OK_COL)
  end
end

local function undo()
  local top = reaper.Undo_CanUndo2(0)
  local last = st.undo_stack[#st.undo_stack]
  if last and top == last.name then
    if st.hearing ~= "fixed" then set_hearing("fixed") end
    reaper.Undo_DoUndo2(0)
    table.remove(st.undo_stack)
    load_rows()
    set_status("Undone (one step): " .. last.name:gsub("^Amp Align: ", "") ..
      ". For a clean slate, use Reset.", OK_COL)
  else
    set_status("Nothing to undo here: other changes came after Amp Align (use REAPER's undo).", WARN_COL)
  end
end

local function reset()
  if not valid(st.target) then return end
  local label = S.track_label(st.target)
  local name = S.reset(st.target)
  if not name then
    set_status(label .. " is already a clean slate.", DIM_COL)
    return
  end
  pushed(name, "reset")
  set_status("Reset " .. label .. ": offset off, polarity normal, Phase Rotator and level match removed. " ..
    "Click Align to start again.", OK_COL)
end

local function toggle_level()
  st.level = not st.level
  reaper.SetExtState("PhaseAlign", "level_match", st.level and "1" or "0", true)
  reaper.Undo_BeginBlock2(0)
  for _, tr in ipairs(shown_tracks()) do
    local r, active = current_row(tr)
    if r and active then S.hear(r, st.hearing, st.level) end
  end
  local name = "Amp Align: level match " .. (st.level and "on" or "off")
  reaper.Undo_EndBlock2(0, name, -1)
  pushed(name, "level")
  redraw()
  set_status(st.level and "Level match on: every amp plays as loud as the amp at the top of the list." or
    "Level match off: each amp plays at its own level.", OK_COL)
end

local function pct(v) return string.format("%d %%", math.floor(v * 100 + 0.5)) end

-- Match vs. slider angle, for the little graph (recomputed only when something it depends on changes).
local function curve(r, sign)
  local key = table.concat({ sign, r.rot0, r.shift }, "|")
  if r.curve_key ~= key then
    local arr = reaper.new_array(181)
    for k = 0, 180 do arr[k + 1] = S.predicted(r, -180 + 2 * k, sign) * 100 end
    r.curve, r.curve_key = arr, key
  end
  return r.curve
end

local function ensure_direction(r)
  local sign = S.rotator_sign()
  if sign then return sign end
  set_status("Checking which way the Phase Rotator turns (one time only)…", WARN_COL)
  local good, err = S.calibrate(r)
  pushed("Amp Align: add Phase Rotator", "rot")
  if not good then
    set_status("Phase rotation unavailable: " .. tostring(err), ERR_COL)
    r.rot_error = err
    return nil
  end
  set_status("Phase Rotator checked. Move the slider and listen.", OK_COL)
  return S.rotator_sign()
end

local function rotation_row(r)
  if r.rot_error then return end
  local live = r.an ~= nil
  local sign = live and S.rotator_sign() or nil
  ImGui.AlignTextToFramePadding(ctx)
  ImGui.Text(ctx, "  Phase rotation")
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, 200)
  local changed, v = ImGui.SliderInt(ctx, "##rot", math.floor(r.rot + 0.5), -180, 180, "%d°")
  if changed then
    if live then sign = ensure_direction(r) end
    if sign or not live then
      if st.hearing ~= "fixed" then set_hearing("fixed") end
      S.set_rotation(r, v)
    end
  end
  if ImGui.IsItemDeactivatedAfterEdit(ctx) and r.rot_touched then pushed(S.commit_rotation(r), "rot") end
  if ImGui.IsItemHovered(ctx) then
    ImGui.SetTooltip(ctx, "Turns the phase of every frequency of this track by the same angle, using REAPER's " ..
      "Phase Rotator (added to the end of its FX chain).\nCtrl+click to type a value.")
  end
  ImGui.SameLine(ctx)
  if not live then
    ImGui.TextColored(ctx, DIM_COL, "(live match after Re-align)")
    if ImGui.IsItemHovered(ctx) then
      ImGui.SetTooltip(ctx, "This result was read back from the project. The slider works; Re-align measures " ..
        "again so the match shows live while you drag.")
    end
  elseif sign then
    local now = S.predicted(r, r.rot, sign)
    local was = S.predicted(r, r.rot0, sign)
    ImGui.TextColored(ctx, now >= was - 0.005 and OK_COL or WARN_COL,
      string.format("Match %s", pct(now)))
    ImGui.SameLine(ctx)
    ImGui.TextColored(ctx, DIM_COL, string.format("(aligned: %s)", pct(was)))
  else
    ImGui.TextColored(ctx, DIM_COL, "move it to start")
  end
  ImGui.SameLine(ctx)
  ImGui.BeginDisabled(ctx, not live)
  if ImGui.Button(ctx, "Best") then
    sign = ensure_direction(r)
    if sign then
      pushed(S.best_rotation(r, sign), "rot")
      st.hearing = "fixed"
      set_status(string.format("Best: %d° (match %s). Press play and listen.", math.floor(r.rot + 0.5),
        pct(S.predicted(r, r.rot, sign))), OK_COL)
    end
  end
  ImGui.EndDisabled(ctx)
  if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
    ImGui.SetTooltip(ctx, live and "Set the rotation (and a fine timing touch-up, within 0.5 ms) that matches best"
      or "Re-align first: Best needs a fresh measurement")
  end
  if sign then
    ImGui.Text(ctx, "  ")
    ImGui.SameLine(ctx)
    ImGui.PlotLines(ctx, "##curve", curve(r, sign), 0, "match from -180° to +180°", -100, 100, 470, 46)
  end
end

-- Pedals: right-click an amp button, pick a plugin in REAPER's FX browser (double-click adds it to the selected
-- track, so the copy is selected meanwhile), and it goes into that amp's container in front of the amp.
local function end_pedal()
  if st.pedal then S.select_tracks(st.pedal.sel) end
  st.pedal = nil
end

local function start_pedal(tr, amp)
  end_pedal()
  st.pedal = { tr = tr, amp_id = amp.id, amp_label = amp.label, before = S.top_ids(tr), sel = S.selected_tracks() }
  reaper.SetOnlyTrackSelected(tr)
  if S.show_fx_browser() then
    set_status("Pedal for " .. amp.label .. ": double-click a plugin in REAPER's FX browser.", WARN_COL)
  else
    set_status("Pedal for " .. amp.label .. ": open REAPER's FX browser (View → FX browser) and double-click a plugin.",
      WARN_COL)
  end
end

local function place_pedal(pedal_id, pedal_name)
  local p = st.pedal
  local name, res = S.add_pedal(p.tr, p.amp_id, pedal_id)
  end_pedal()
  if not name then
    set_status("Couldn't put " .. pedal_name .. " in front of the amp: " .. tostring(res) ..
      ". It is at the end of the track's FX chain.", ERR_COL)
    forget_amps()
    return
  end
  pushed(name, "pedal")
  set_status("Added " .. pedal_name .. " in front of " .. p.amp_label .. ". Align this amp again to measure it with " ..
    "the pedal.", OK_COL)
end

-- Each frame while waiting: has a plugin arrived on the track?
local function watch_pedal()
  local p = st.pedal
  if not p then return end
  if not valid(p.tr) then
    end_pedal()
    return
  end
  local id, name = S.new_plugin(p.tr, p.before)
  if id then place_pedal(id, name) end
end

-- "Add the selected one": what is selected in the FX browser, if a double-click went elsewhere.
local function add_selected_pedal()
  local p = st.pedal
  if not p then return end
  local fx = reaper.TrackFX_AddByName(p.tr, "FXADD:1", false, -1)
  if not fx or fx < 0 then
    set_status("Nothing is selected in the FX browser: click a plugin there first.", WARN_COL)
    return
  end
  watch_pedal()
end

local function pedal_banner()
  local p = st.pedal
  if not p then return end
  ImGui.TextColored(ctx, WARN_COL, "Waiting for a pedal for " .. p.amp_label .. " (double-click it in the FX browser).")
  ImGui.SameLine(ctx)
  if ImGui.SmallButton(ctx, "Add the selected one") then add_selected_pedal() end
  if ImGui.IsItemHovered(ctx) then
    ImGui.SetTooltip(ctx, "Adds the plugin selected in REAPER's FX browser, in case the double-click went elsewhere")
  end
  ImGui.SameLine(ctx)
  if ImGui.SmallButton(ctx, "Cancel##pedal") then
    end_pedal()
    set_status("No pedal added.", DIM_COL)
  end
end

local function lit_button(label, on, col, hov, w)
  if w then ImGui.PushStyleVar(ctx, ImGui.StyleVar_ButtonTextAlign, 0, 0.5) end -- long names: read from the left
  if on then
    ImGui.PushStyleColor(ctx, ImGui.Col_Button, col)
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, hov)
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive, hov)
  end
  local clicked = ImGui.Button(ctx, label, w or 0, 0)
  if on then ImGui.PopStyleColor(ctx, 3) end
  if w then ImGui.PopStyleVar(ctx) end
  return clicked
end

local function level_text(r)
  if not r.vs_ref then return "" end
  if r.is_ref then return "level reference" end
  return string.format("%+.1f dB", r.vs_ref)
end

local LEVEL_TIP = "How loud this amp is compared with the level reference: the first aligned amp at the top of " ..
  "this list.\nLevel match turns every other amp up or down to the reference's level, so you compare tones, not " ..
  "volume.\nThe reference stays as it is, and adding a louder amp later changes nothing. To pick another " ..
  "reference, move that amp\nto the top of the track's FX chain. The track's fader still sets the blend with the master."

-- The details of one result: what was done, notes, rotation, range.
local function details(r)
  if r.status == "done" or r.status == "weak" then
    local line = A.describe(r.change_s, r.flipped, r.srate)
    line = line:sub(1, 1):upper() .. line:sub(2)
    local match = r.match and string.format(" Match %s.", pct(r.match)) or ""
    ImGui.TextColored(ctx, OK_COL, string.format("  %s.%s", line, match))
    if r.status == "weak" then
      ImGui.TextColored(ctx, WARN_COL, "  The two tones differ a lot, so this is the best single delay and polarity, not a perfect null.")
    end
  else
    ImGui.TextColored(ctx, ERR_COL, "  Not changed: " .. (r.message or r.status))
  end
  for _, n in ipairs(r.notes or {}) do ImGui.TextColored(ctx, WARN_COL, "  Note: " .. n) end
  if r.fixed and S.state_of(r) == "other" then
    ImGui.TextColored(ctx, WARN_COL, "  The track's offset or polarity doesn't match this result (changed by hand, or " ..
      "the amp was switched in REAPER).")
    ImGui.TextColored(ctx, WARN_COL, "  Click the amp (or A/B) to put it back, or Re-align.")
  end
  if r.last_error then ImGui.TextColored(ctx, ERR_COL, "  Re-align failed: " .. r.last_error) end
  if r.status == "done" or r.status == "weak" then rotation_row(r) end
  if r.range then ImGui.TextColored(ctx, DIM_COL, "  Analysed " .. r.range) end
end

local function amps_popup(tr)
  if not ImGui.BeginPopup(ctx, "amps") then return end
  ImGui.TextColored(ctx, DIM_COL, "Which plugins are amp choices on " .. S.track_label(tr) .. "?")
  ImGui.TextColored(ctx, DIM_COL, "Click to choose or leave out. Only one amp plays at a time; the rest of the chain " ..
    "(pedals in front, a shared cab) stays on.")
  ImGui.TextColored(ctx, DIM_COL, "Tip: put each amp, with its own pedals or cab, in its own container (select its " ..
    "plugins in the FX chain,\nright-click, and move them to a container). Containers are amp choices by themselves.")
  ImGui.Separator(ctx)
  local chain = S.chain(tr)
  if #chain == 0 then ImGui.TextColored(ctx, WARN_COL, "This track has no plugins.") end
  for i, e in ipairs(chain) do
    local tag = e.container and "[container]  " or ""
    if ImGui.Selectable(ctx, tag .. e.label .. "##fx" .. i, e.chosen, ImGui.SelectableFlags_NoAutoClosePopups) then
      pushed(S.set_choice(tr, e, not e.chosen), "choice")
      forget_amps()
    end
    if ImGui.IsItemHovered(ctx) and e.full ~= e.label then ImGui.SetTooltip(ctx, e.full) end
  end
  ImGui.EndPopup(ctx)
end

-- One copy track: its amps (lit buttons) and the result of the amp that plays, or its single result.
local function track_block(tr, keys_here)
  local g = guid(tr)
  ImGui.PushID(ctx, g)
  local any = base_for(g)
  ImGui.AlignTextToFramePadding(ctx)
  ImGui.Text(ctx, S.track_label(tr))
  ImGui.SameLine(ctx)
  ImGui.TextColored(ctx, DIM_COL, any and ("lined up to master " .. any.ref_label) or "not aligned yet")
  ImGui.SameLine(ctx)
  if ImGui.SmallButton(ctx, "Amps…") then ImGui.OpenPopup(ctx, "amps") end
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Choose which containers or plugins are amps to compare") end
  amps_popup(tr)

  local amps = amps_of(tr)
  if #amps == 0 then
    local r = row_for(g, "")
    if r then details(r) end
    ImGui.TextColored(ctx, DIM_COL, "  To compare amps on this track, click Amps… and choose them.")
    ImGui.PopID(ctx)
    return
  end

  ImGui.SameLine(ctx)
  if lit_button(st.level and "Level match: on###level" or "Level match: off###level", true,
      st.level and LEVEL_ON or LEVEL_OFF, st.level and LEVEL_ON_HOV or LEVEL_OFF_HOV) then
    toggle_level()
  end
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, LEVEL_TIP) end
  if #amps == 1 then
    local others = {}
    for _, e in ipairs(S.chain(tr)) do
      if not e.chosen then others[#others + 1] = e.label end
    end
    ImGui.TextColored(ctx, WARN_COL, "  Only one amp is chosen. To compare, click Amps… and choose another" ..
      (#others > 0 and (" (" .. table.concat(others, ", ") .. ").") or "."))
  end
  local active, n_on = S.active_amp(amps)
  if n_on > 1 then ImGui.TextColored(ctx, WARN_COL, "  More than one amp is on: click one to hear it alone.") end
  if n_on == 0 then ImGui.TextColored(ctx, WARN_COL, "  No amp is on: click one.") end

  for k, a in ipairs(amps) do
    local key = k <= 10 and tostring(k % 10) or " "
    if lit_button(string.format("%s   %s###amp%d", key, a.label, k), a.on, AMP_ON, AMP_ON_HOV, 300) then
      choose_amp(tr, a)
    end
    if ImGui.IsItemClicked(ctx, ImGui.MouseButton_Right) then start_pedal(tr, a) end
    if ImGui.IsItemHovered(ctx) then
      ImGui.SetTooltip(ctx, a.full .. (k <= 10 and ("\n\nKey " .. key .. " switches to it") or "") ..
        "\nRight-click: add a pedal in front of this amp")
    end
    if keys_here and k <= 10 and ImGui.IsKeyPressed(ctx, AMP_KEYS[k], false) then choose_amp(tr, a) end
    ImGui.SameLine(ctx)
    local r = row_for(g, a.id)
    if r and (r.status == "done" or r.status == "weak") then
      local text = A.fmt_ms(r.change_s) .. (r.flipped and ", polarity flipped" or "")
      if r.rot_touched and math.abs(r.rot) >= 0.5 then text = text .. string.format(", rotation %d°", math.floor(r.rot + 0.5)) end
      if r.match then text = text .. "   match " .. pct(r.match) end
      ImGui.TextColored(ctx, r.status == "weak" and WARN_COL or OK_COL, text)
      if r.chain and a.sig and r.chain ~= a.sig then
        ImGui.SameLine(ctx)
        ImGui.TextColored(ctx, WARN_COL, "   changed since aligned")
        if ImGui.IsItemHovered(ctx) then
          ImGui.SetTooltip(ctx, "A pedal in this amp's container was added, removed or switched on / off since it " ..
            "was aligned.")
        end
        ImGui.SameLine(ctx)
        if ImGui.SmallButton(ctx, "Align###one" .. k) then align_amp(tr, a) end
        if ImGui.IsItemHovered(ctx) then
          ImGui.SetTooltip(ctx, "Measure only this amp again, then go back to the amp you are listening to.\n" ..
            "The other amps keep their results.")
        end
      end
      if r.vs_ref then
        ImGui.SameLine(ctx)
        ImGui.TextColored(ctx, DIM_COL, "   " .. level_text(r))
        if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, LEVEL_TIP) end
      end
    elseif r then
      ImGui.TextColored(ctx, ERR_COL, "not aligned: " .. (r.message or r.status))
    else
      ImGui.TextColored(ctx, DIM_COL, "not aligned yet")
      ImGui.SameLine(ctx)
      if ImGui.SmallButton(ctx, "Align###one" .. k) then align_amp(tr, a) end
      if ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, "Measure only this amp, then go back to the amp you are listening to")
      end
    end
  end

  local r = active and row_for(g, active.id)
  if r then
    ImGui.Spacing(ctx)
    ImGui.TextColored(ctx, DIM_COL, "  " .. active.label .. ":")
    details(r)
  end
  ImGui.PopID(ctx)
end

local function frame()
  ImGui.SetNextWindowSize(ctx, 560, 0, ImGui.Cond_FirstUseEver)
  local visible, open = ImGui.Begin(ctx, SCRIPT_NAME, true, ImGui.WindowFlags_AlwaysAutoResize)
  if visible then
    local keys_ok = st.pending == nil and ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows)
      and not ImGui.IsAnyItemActive(ctx)
    ImGui.BeginDisabled(ctx, st.pending ~= nil)
    ImGui.AlignTextToFramePadding(ctx)
    if valid(st.master) then
      ImGui.Text(ctx, "Master: " .. S.track_label(st.master))
      if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "The track Amp Align was launched from. It is never changed.") end
    else
      ImGui.TextColored(ctx, WARN_COL, "Master: none")
    end
    ImGui.SameLine(ctx)
    ImGui.TextColored(ctx, DIM_COL, "  line up:")
    ImGui.SameLine(ctx)
    ImGui.SetNextItemWidth(ctx, 300)
    if not valid(st.target) then st.target = nil end
    if ImGui.BeginCombo(ctx, "##target", st.target and S.track_label(st.target) or "choose a track",
        ImGui.ComboFlags_HeightLarge) then
      if ImGui.IsWindowAppearing(ctx) then refresh_candidates() end
      for i, c in ipairs(st.cands or {}) do
        if valid(c.tr) and ImGui.Selectable(ctx, c.label .. "##" .. i, c.tr == st.target) then
          st.target = c.tr
          align_target()
        end
      end
      ImGui.EndCombo(ctx)
    end
    local target_amps = (valid(st.target) and st.target ~= st.master) and amps_of(st.target) or {}
    ImGui.SameLine(ctx)
    ImGui.BeginDisabled(ctx, not (valid(st.master) and st.target))
    if ImGui.Button(ctx, "Align") then align_target() end
    if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
      ImGui.SetTooltip(ctx, #target_amps > 0 and "Align the amp that is on" or "Align the track in the menu")
    end
    ImGui.SameLine(ctx)
    ImGui.BeginDisabled(ctx, #target_amps < 2)
    if ImGui.Button(ctx, "Align all amps") then align_all() end
    ImGui.EndDisabled(ctx)
    if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
      ImGui.SetTooltip(ctx, #target_amps >= 2 and string.format("Align each of the %d amps in turn (a few seconds " ..
        "each), then go back to the one that is on", #target_amps) or
        ("Needs two or more amps on the track in the menu (it has " .. #target_amps .. ").\n" ..
          "Choose them with Amps… next to the track, or put each amp in its own container."))
    end
    ImGui.SameLine(ctx)
    if ImGui.Button(ctx, "Reset") then reset() end
    ImGui.EndDisabled(ctx)
    if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
      ImGui.SetTooltip(ctx, "Clean slate for " .. (st.target and S.track_label(st.target) or "the track in the menu") ..
        ":\nplayback offset off, polarity normal, REAPER's Phase Rotator and the level match removed,\n" ..
        "saved results forgotten (for every amp). Your amps and their containers stay. Undo brings it back.")
    end
    ImGui.SameLine(ctx)
    if ImGui.Button(ctx, "Use selected track") then pick_master() end
    if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Make the track selected in REAPER the master") end
    ImGui.EndDisabled(ctx)
    ImGui.TextColored(ctx, st.status_col, st.status)
    pedal_banner()

    local tracks = shown_tracks()
    if #tracks > 0 then
      -- Number keys switch the amps of the track in the menu (or of the first track shown with amps).
      local key_track
      for _, tr in ipairs(tracks) do
        if #amps_of(tr) > 0 and (not key_track or tr == st.target) then key_track = tr end
      end
      ImGui.Separator(ctx)
      ImGui.BeginDisabled(ctx, st.pending ~= nil)
      for i, tr in ipairs(tracks) do
        if i > 1 then ImGui.Spacing(ctx) end
        track_block(tr, keys_ok and tr == key_track)
      end
      ImGui.EndDisabled(ctx)
      if #st.results > 0 then
        ImGui.Separator(ctx)
        ImGui.BeginDisabled(ctx, st.pending ~= nil)
        local label = st.hearing == "fixed" and "Hearing: corrected  (click for original)###ab"
          or "Hearing: ORIGINAL  (click for corrected)###ab"
        if ImGui.Button(ctx, label) then set_hearing(st.hearing == "fixed" and "orig" or "fixed") end
        ImGui.SameLine(ctx)
        if ImGui.Button(ctx, "Re-align") then realign() end
        if ImGui.IsItemHovered(ctx) then
          ImGui.SetTooltip(ctx, "Measure again only the amp that is playing (one per track), e.g. after changing the " ..
            "tone.\nOther amps keep their results. If it is the level reference (top of the list), the other amps' " ..
            "Level match follows its new level.")
        end
        ImGui.SameLine(ctx)
        if ImGui.Button(ctx, "Undo") then undo() end
        if ImGui.IsItemHovered(ctx) then
          ImGui.SetTooltip(ctx, "Undo Amp Align's last change (one step). For a clean slate, use Reset.")
        end
        ImGui.SameLine(ctx)
        if ImGui.Button(ctx, "Close") then open = false end
        ImGui.EndDisabled(ctx)
        ImGui.TextColored(ctx, DIM_COL, "Whatever you hear when you close the window is what stays.")
      end
    end
    ImGui.End(ctx)
  end

  if st.pending then
    st.wait = st.wait - 1
    if st.wait <= 0 then run_pending() end
  end
  return open
end

local function loop()
  local pgood, perr = pcall(watch_pedal)
  if not pgood then
    st.pedal = nil
    set_status("Error while adding the pedal: " .. tostring(perr), ERR_COL)
  end
  local wgood, werr = pcall(watch_records)
  if not wgood and not st.watch_failed then
    st.watch_failed = true
    reaper.ShowConsoleMsg("Amp Align error: " .. tostring(werr) .. "\n")
  end
  local good, open = pcall(frame)
  if not good then
    reaper.ShowConsoleMsg("Amp Align error: " .. tostring(open) .. "\n")
    return
  end
  if open then reaper.defer(loop) end
end

reaper.atexit(function() pcall(end_pedal) end)

pick_master()
reaper.defer(loop)
