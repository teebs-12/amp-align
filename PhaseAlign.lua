-- @description Phase Align: line up a duplicated track (e.g. a re-amped guitar) with its master: timing, polarity, phase
-- @version 0.6.1
-- @author teebs-12
-- @link https://github.com/teebs-12/phase-align
-- @changelog
--   Reset button (next to Align, for the track in the menu): a clean slate to start again after changing amps,
--   plugins or pedals. Playback offset off, polarity normal, REAPER's Phase Rotator removed, saved result
--   forgotten. Works on any track, also one aligned by an older version. Undo brings it back.
--   Undo now says that it goes back one step only.
--
--   0.5.0: results are saved in the project, on each aligned track.
--   Results are saved in the project, on each aligned track.
--   - Reopening Phase Align from the master shows its earlier results again, and A/B still compares with how
--     the track was before it was first aligned (also after closing and reopening the project).
--   - Follows REAPER's undo / redo: the window reads the tracks again when they change outside it.
--   - Says so when a track's offset or polarity was changed by hand since it was aligned.
--   - A failed Re-align keeps the earlier result.
-- @about
--   Duplicate a track and put a different amp or plugin on the copy. Select the original (the master) and run
--   Phase Align, then pick the track to line up to it (the one under the master is offered first). It renders
--   both tracks with their FX in the background, works out how far the copy is early or late and whether its
--   polarity is flipped, and fixes that with the copy's track playback offset and polarity button. A phase
--   rotation slider shows the match live while you drag. Then press play and listen; the A/B button compares
--   with how it was. Requires REAPER 6.20+ and ReaImGui 0.10+ (ReaPack: ReaTeam Extensions).
-- @provides
--   [nomain] lib/*.lua

local SCRIPT_NAME = "Phase Align"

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

local ctx = ImGui.CreateContext(SCRIPT_NAME)
local st = {
  results = {},      -- one per aligned clone
  status = "",
  status_col = DIM_COL,
  pending = nil,     -- jobs waiting to run (run one frame later, so the window can say so first)
  wait = 0,
  hearing = "fixed", -- or "orig" (A/B)
  undo_stack = {},   -- this window's own undo points, oldest first: { name = "...", kind = "run" | "rot" }
  sig = nil,         -- fingerprint of the records saved on the tracks (see watch_records)
  next_watch = 0,
}

-- After each of the window's own changes: note the undo point, and that the saved records are now ours.
local function pushed(name, kind)
  if name and reaper.Undo_CanUndo2(0) == name then st.undo_stack[#st.undo_stack + 1] = { name = name, kind = kind } end
  st.sig = S.records_sig()
end

local function set_status(s, col)
  st.status, st.status_col = s, col or DIM_COL
end

local function valid(tr) return tr and reaper.ValidatePtr(tr, "MediaTrack*") end

-- Measuring data kept in memory only: carried over when a row is read again from its record, if the record still
-- comes from the same run.
local CARRY = { "an", "ref_audio", "t0", "t1", "off_an", "change_an", "rot0", "measure", "first", "rot_error",
  "curve", "curve_key" }

-- Rebuild the rows from the records saved on the tracks (on launch, after undo / redo).
local function load_rows()
  local old = {}
  for _, r in ipairs(st.results) do old[r.clone_guid] = r end
  local rows = valid(st.master) and S.load_records(st.master) or {}
  local in_rows = {}
  for _, r in ipairs(rows) do
    in_rows[r.clone_guid] = true
    local o = old[r.clone_guid]
    if o and o.an and o.run == r.run then
      for _, k in ipairs(CARRY) do r[k] = o[k] end
      r.loaded = nil
      S.sync(r)
    end
  end
  -- Rows whose alignment failed this time (nothing saved for them) stay until the window closes.
  for _, o in ipairs(st.results) do
    if o.status ~= "done" and o.status ~= "weak" and not in_rows[o.clone_guid] and o.ref_guid ==
        (valid(st.master) and reaper.GetTrackGUID(st.master)) then
      rows[#rows + 1] = o
    end
  end
  st.results = rows
  st.sig = S.records_sig()
  local any_fixed, any = false, false
  for _, r in ipairs(rows) do
    if r.orig and r.fixed then
      any = true
      if not r.hearing_orig then any_fixed = true end
    end
  end
  st.hearing = (any and not any_fixed) and "orig" or "fixed"
end

-- REAPER's undo / redo (or anything else) changed a saved record: show the tracks as they are now.
local function watch_records()
  local now = reaper.time_precise()
  if st.pending or now < st.next_watch then return end
  st.next_watch = now + 0.5
  if S.records_sig() ~= st.sig then
    load_rows()
    set_status("The tracks changed outside this window (undo / redo?): read again.", WARN_COL)
  end
end

local function queue(jobs)
  st.pending, st.wait = jobs, 2
  set_status("Rendering and measuring… (REAPER may show a render window)", WARN_COL)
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
    local tag = same[reaper.GetTrackGUID(tr)] and "   (same audio)" or ""
    st.cands[#st.cands + 1] = { tr = tr, label = S.track_label(tr) .. tag }
  end
  if below then add(below) end
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    if tr ~= st.master and tr ~= below then add(tr) end
  end
end

-- The master is the track Phase Align was launched from (the selected one); "Use selected track" re-reads it.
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
  if #st.results > 0 then
    set_status(string.format("Showing %s saved in this project. Re-align to measure again.",
      #st.results == 1 and "the earlier result" or (#st.results .. " earlier results")), DIM_COL)
  elseif st.target then
    set_status("Pick the track to line up from the menu, or click Align for the one shown.", DIM_COL)
  else
    set_status("There is no other track to line up.", WARN_COL)
  end
end

local function row_for(tr)
  local g = reaper.GetTrackGUID(tr)
  for _, r in ipairs(st.results) do
    if r.clone_guid == g then return r end
  end
end

local function set_hearing(which)
  for _, r in ipairs(st.results) do S.hear(r, which) end
  st.hearing = which
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
end

local function align_target()
  if valid(st.master) and valid(st.target) and st.target ~= st.master then
    if st.hearing ~= "fixed" then set_hearing("fixed") end
    queue({ { clone = st.target, ref = st.master, why = "chosen by you", prev = row_for(st.target) } })
  end
end

local function run_pending()
  local jobs = st.pending
  st.pending = nil
  local good, results, undo_name = pcall(S.run, jobs)
  if not good then
    set_status("Error: " .. tostring(results), ERR_COL)
    reaper.ShowConsoleMsg("Phase Align error: " .. tostring(results) .. "\n")
    return
  end
  -- Re-aligning a clone replaces its earlier row; other rows stay. If it failed this time, the earlier result
  -- (still saved on the track) stays, with what went wrong.
  for _, r in ipairs(results) do
    local good_now = r.status == "done" or r.status == "weak"
    local placed = false
    for i, old in ipairs(st.results) do
      if old.clone_guid == r.clone_guid then
        if good_now or not (old.status == "done" or old.status == "weak") then
          st.results[i] = r
        else
          old.last_error = r.message or r.status
        end
        placed = true
      end
    end
    if not placed then st.results[#st.results + 1] = r end
  end
  pushed(undo_name, "run")
  st.hearing = "fixed"
  local any_bad = false
  for _, r in ipairs(results) do
    if r.status ~= "done" and r.status ~= "weak" then any_bad = true end
  end
  if any_bad then
    set_status("Finished, but not every track could be aligned: see below.", WARN_COL)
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
    set_status("Undone (one step): " .. last.name:gsub("^Phase Align: ", "") ..
      ". For a clean slate, use Reset.", OK_COL)
  else
    set_status("Nothing to undo here: other changes came after Phase Align (use REAPER's undo).", WARN_COL)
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
  local g = reaper.GetTrackGUID(st.target)
  for i = #st.results, 1, -1 do
    if st.results[i].clone_guid == g then table.remove(st.results, i) end
  end
  set_status("Reset " .. label .. ": offset off, polarity normal, Phase Rotator removed. Click Align to start again.",
    OK_COL)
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
  pushed("Phase Align: add Phase Rotator", "rot")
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

local function result_row(i, r)
  ImGui.PushID(ctx, i)
  ImGui.Text(ctx, r.clone_label)
  ImGui.SameLine(ctx)
  ImGui.TextColored(ctx, DIM_COL, "lined up to master " .. r.ref_label)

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
  if r.drifted then
    ImGui.TextColored(ctx, WARN_COL, "  Its offset or polarity was changed by hand since. Re-align to check it.")
  end
  if r.last_error then ImGui.TextColored(ctx, ERR_COL, "  Re-align failed: " .. r.last_error) end
  if r.status == "done" or r.status == "weak" then rotation_row(r) end
  if r.range then ImGui.TextColored(ctx, DIM_COL, "  Analysed " .. r.range) end
  ImGui.PopID(ctx)
end

local function frame()
  ImGui.SetNextWindowSize(ctx, 560, 0, ImGui.Cond_FirstUseEver)
  local visible, open = ImGui.Begin(ctx, SCRIPT_NAME, true, ImGui.WindowFlags_AlwaysAutoResize)
  if visible then
    ImGui.BeginDisabled(ctx, st.pending ~= nil)
    ImGui.AlignTextToFramePadding(ctx)
    if valid(st.master) then
      ImGui.Text(ctx, "Master: " .. S.track_label(st.master))
      if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "The track Phase Align was launched from. It is never changed.") end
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
    ImGui.SameLine(ctx)
    ImGui.BeginDisabled(ctx, not (valid(st.master) and st.target))
    if ImGui.Button(ctx, "Align") then align_target() end
    ImGui.SameLine(ctx)
    if ImGui.Button(ctx, "Reset") then reset() end
    ImGui.EndDisabled(ctx)
    if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
      ImGui.SetTooltip(ctx, "Clean slate for " .. (st.target and S.track_label(st.target) or "the track in the menu") ..
        ":\nplayback offset off, polarity normal, REAPER's Phase Rotator removed, saved result forgotten.\n" ..
        "Use it to start again after changing amps, plugins or pedals. Undo brings it back.")
    end
    ImGui.SameLine(ctx)
    if ImGui.Button(ctx, "Use selected track") then pick_master() end
    if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Make the track selected in REAPER the master") end
    ImGui.EndDisabled(ctx)
    ImGui.TextColored(ctx, st.status_col, st.status)

    if #st.results > 0 then
      ImGui.Separator(ctx)
      for i, r in ipairs(st.results) do
        if i > 1 then ImGui.Spacing(ctx) end
        result_row(i, r)
      end
      ImGui.Separator(ctx)
      ImGui.BeginDisabled(ctx, st.pending ~= nil)
      local label = st.hearing == "fixed" and "Hearing: corrected  (click for original)###ab"
        or "Hearing: ORIGINAL  (click for corrected)###ab"
      if ImGui.Button(ctx, label) then set_hearing(st.hearing == "fixed" and "orig" or "fixed") end
      ImGui.SameLine(ctx)
      if ImGui.Button(ctx, "Re-align") then
        local jobs = {}
        for _, r in ipairs(st.results) do
          local c, f = S.track_by_guid(r.clone_guid), S.track_by_guid(r.ref_guid)
          if c and f then jobs[#jobs + 1] = { clone = c, ref = f, why = r.why, prev = r } end
        end
        if st.hearing ~= "fixed" then set_hearing("fixed") end
        if #jobs > 0 then queue(jobs) end
      end
      if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Measure again, e.g. after changing the tone") end

      ImGui.SameLine(ctx)
      if ImGui.Button(ctx, "Undo") then undo() end
      if ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, "Undo Phase Align's last change (one step). For a clean slate, use Reset.")
      end
      ImGui.SameLine(ctx)
      if ImGui.Button(ctx, "Close") then open = false end
      ImGui.EndDisabled(ctx)
      ImGui.TextColored(ctx, DIM_COL, "Whatever you hear when you close the window is what stays.")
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
  local wgood, werr = pcall(watch_records)
  if not wgood and not st.watch_failed then
    st.watch_failed = true
    reaper.ShowConsoleMsg("Phase Align error: " .. tostring(werr) .. "\n")
  end
  local good, open = pcall(frame)
  if not good then
    reaper.ShowConsoleMsg("Phase Align error: " .. tostring(open) .. "\n")
    return
  end
  if open then reaper.defer(loop) end
end

pick_master()
reaper.defer(loop)
