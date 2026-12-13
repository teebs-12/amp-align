-- @description Phase Align: line up a cloned guitar track with its original (timing and polarity), automatically
-- @version 0.1.0
-- @author teebs-12
-- @about
--   Duplicate a track, put a different amp or plugin on the copy, select the copy and run Phase Align.
--   It renders both tracks with their FX in the background, works out how far the copy is early or late and
--   whether its polarity is flipped, and fixes that with the copy's track playback offset and polarity button.
--   Then press play and listen. Use the A/B button to compare with how it was.
--   Requires REAPER 6.20+ and ReaImGui 0.10+ (ReaPack: ReaTeam Extensions).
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
  undo_name = nil,
}

local function set_status(s, col)
  st.status, st.status_col = s, col or DIM_COL
end

local function queue(jobs)
  st.pending, st.wait = jobs, 2
  set_status("Rendering and measuring… (REAPER may show a render window)", WARN_COL)
end

local function queue_selection()
  local jobs, refs, nsel = S.selection_jobs()
  if nsel == 0 then
    set_status("Select the cloned track(s), then click Align.", WARN_COL)
    return
  end
  if #jobs == 0 then
    set_status("No track to compare with: select the copy, not the original (or select both).", WARN_COL)
    return
  end
  queue(jobs)
  st.refs_only = refs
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
  -- Re-aligning a clone replaces its earlier row; other rows stay.
  for _, r in ipairs(results) do
    local placed = false
    for i, old in ipairs(st.results) do
      if old.clone_guid == r.clone_guid then
        st.results[i] = r
        placed = true
      end
    end
    if not placed then st.results[#st.results + 1] = r end
  end
  st.undo_name, st.hearing = undo_name, "fixed"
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

local function set_hearing(which)
  for _, r in ipairs(st.results) do
    if r.orig and r.fixed then
      S.write_fix(S.track_by_guid(r.clone_guid), which == "orig" and r.orig or r.fixed)
    end
  end
  st.hearing = which
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
end

local function undo()
  local top = reaper.Undo_CanUndo2(0)
  if st.undo_name and top == st.undo_name then
    if st.hearing ~= "fixed" then set_hearing("fixed") end
    reaper.Undo_DoUndo2(0)
    st.results, st.undo_name = {}, nil
    set_status("Undone: the tracks are back as they were.", OK_COL)
  else
    set_status("Nothing to undo here: other changes came after Phase Align (use REAPER's undo).", WARN_COL)
  end
end

local function ref_combo(i, r)
  ImGui.SetNextItemWidth(ctx, 260)
  if ImGui.BeginCombo(ctx, "##ref" .. i, r.ref_label, ImGui.ComboFlags_HeightLarge) then
    local clone = S.track_by_guid(r.clone_guid)
    for t = 0, reaper.CountTracks(0) - 1 do
      local tr = reaper.GetTrack(0, t)
      if tr ~= clone then
        local g = reaper.GetTrackGUID(tr)
        if ImGui.Selectable(ctx, S.track_label(tr) .. "##" .. g, g == r.ref_guid) and g ~= r.ref_guid and clone then
          queue({ { clone = clone, ref = tr, why = "chosen by you" } })
        end
      end
    end
    ImGui.EndCombo(ctx)
  end
end

local function result_row(i, r)
  ImGui.PushID(ctx, i)
  ImGui.Text(ctx, r.clone_label)
  ImGui.SameLine(ctx)
  ImGui.TextColored(ctx, DIM_COL, "lined up to")
  ImGui.SameLine(ctx)
  ref_combo(i, r)
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Reference: " .. (r.why or "")) end

  if r.status == "done" or r.status == "weak" then
    local line = A.describe(r.change_s, r.flipped, r.srate)
    line = line:sub(1, 1):upper() .. line:sub(2)
    ImGui.TextColored(ctx, OK_COL, string.format("  %s. Match %d %%.", line, math.floor((r.measure and r.measure.match or 0) * 100 + 0.5)))
    if r.status == "weak" then
      ImGui.TextColored(ctx, WARN_COL, "  The two tones differ a lot, so this is the best single delay and polarity, not a perfect null.")
    end
  else
    ImGui.TextColored(ctx, ERR_COL, "  Not changed: " .. (r.message or r.status))
  end
  for _, n in ipairs(r.notes or {}) do ImGui.TextColored(ctx, WARN_COL, "  Note: " .. n) end
  if r.range then ImGui.TextColored(ctx, DIM_COL, "  Analysed " .. r.range) end
  ImGui.PopID(ctx)
end

local function frame()
  ImGui.SetNextWindowSize(ctx, 560, 0, ImGui.Cond_FirstUseEver)
  local visible, open = ImGui.Begin(ctx, SCRIPT_NAME, true, ImGui.WindowFlags_AlwaysAutoResize)
  if visible then
    ImGui.BeginDisabled(ctx, st.pending ~= nil)
    if ImGui.Button(ctx, "Align selected tracks") then queue_selection() end
    ImGui.EndDisabled(ctx)
    ImGui.SameLine(ctx)
    ImGui.TextColored(ctx, st.status_col, st.status)

    if st.refs_only and #st.refs_only > 0 then
      local names = {}
      for _, tr in ipairs(st.refs_only) do names[#names + 1] = S.track_label(tr) end
      ImGui.TextColored(ctx, DIM_COL, "Used as the original (left as it is): " .. table.concat(names, ", "))
    end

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
          if c and f then jobs[#jobs + 1] = { clone = c, ref = f, why = r.why } end
        end
        if st.hearing ~= "fixed" then set_hearing("fixed") end
        if #jobs > 0 then queue(jobs) end
      end
      if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Measure again, e.g. after changing the tone") end
      ImGui.SameLine(ctx)
      if ImGui.Button(ctx, "Undo") then undo() end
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
  local good, open = pcall(frame)
  if not good then
    reaper.ShowConsoleMsg("Phase Align error: " .. tostring(open) .. "\n")
    return
  end
  if open then reaper.defer(loop) end
end

queue_selection()
reaper.defer(loop)
