-- Amp Align: everything that talks to REAPER.
--   * pick clones and references from the track selection
--   * render a track (with its FX, after its fader) to a temporary stem, read it, delete the stem
--   * measure, set the clone's playback offset and polarity, check again
-- Everything the script changes besides the clone's offset and polarity is put back afterwards.

local A = require("align")
local X = require("xcorr")

local S = {}

local EXT = "PhaseAlign"
local RECORD = "P_EXT:PhaseAlign_record" -- each aligned copy's results (see Records)
local STEM_ACTION = "Track: Render selected area of tracks to stereo post-fader stem tracks (and mute originals)"
S.ANALYSIS_SECONDS = 8
S.MAX_PASSES = 4

-- ---------------------------------------------------------------------------------------------------------------
-- Tracks

function S.track_number(tr) return math.floor(reaper.GetMediaTrackInfo_Value(tr, "IP_TRACKNUMBER")) end

function S.track_label(tr)
  if not tr or not reaper.ValidatePtr(tr, "MediaTrack*") then return "(track gone)" end
  local _, name = reaper.GetTrackName(tr)
  local n = S.track_number(tr)
  if name == "Track " .. n then return "Track " .. n end
  return string.format("Track %d \"%s\"", n, name)
end

function S.track_by_guid(guid)
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    if reaper.GetTrackGUID(tr) == guid then return tr end
  end
end

local function root_source(src)
  local parent = reaper.GetMediaSourceParent(src)
  while parent do
    src = parent
    parent = reaper.GetMediaSourceParent(src)
  end
  return src
end

-- Every track with its audio items, in the shape align.plan wants.
function S.describe_tracks()
  local out = {}
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    local items = {}
    for j = 0, reaper.CountTrackMediaItems(tr) - 1 do
      local it = reaper.GetTrackMediaItem(tr, j)
      local take = reaper.GetActiveTake(it)
      if take and not reaper.TakeIsMIDI(take) then
        local src = root_source(reaper.GetMediaItemTake_Source(take))
        items[#items + 1] = {
          file = reaper.GetMediaSourceFileName(src),
          pos = reaper.GetMediaItemInfo_Value(it, "D_POSITION"),
          len = reaper.GetMediaItemInfo_Value(it, "D_LENGTH"),
          offs = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS"),
        }
      end
    end
    out[#out + 1] = { index = i + 1, items = items }
  end
  return out
end

-- GUIDs of the tracks that play the same audio as `master` (same file, overlapping in time).
function S.same_audio_set(master)
  local tracks = S.describe_tracks()
  local mi = S.track_number(master)
  local m, set = tracks[mi], {}
  if not m then return set end
  for _, t in ipairs(tracks) do
    if t.index ~= mi and A.score(t, m) > 0 then set[reaper.GetTrackGUID(reaper.GetTrack(0, t.index - 1))] = true end
  end
  return set
end

-- ---------------------------------------------------------------------------------------------------------------
-- Which part of the song to analyse

-- The time selection if there is one; otherwise the stretch of the clone's own audio with the most playing in
-- it (read straight from its items at a low rate, which is quick).
function S.analysis_range(track)
  local ts, te = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
  if te - ts >= 1 then return ts, math.min(te, ts + 30), "time selection" end

  local RATE, BLOCK = 2000, 500 -- 0.25 s blocks
  local want = math.floor(S.ANALYSIS_SECONDS * RATE / BLOCK)
  local best_start, best_score
  local blocks_all = {}
  for j = 0, reaper.CountTrackMediaItems(track) - 1 do
    local it = reaper.GetTrackMediaItem(track, j)
    local take = reaper.GetActiveTake(it)
    if take and not reaper.TakeIsMIDI(take) then
      local pos = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
      local len = math.min(reaper.GetMediaItemInfo_Value(it, "D_LENGTH"), 900)
      local nch = math.max(1, reaper.GetMediaSourceNumChannels(reaper.GetMediaItemTake_Source(take)))
      local acc = reaper.CreateTakeAudioAccessor(take)
      local nblocks = math.floor(len * RATE / BLOCK)
      local CH = 40
      local buf = reaper.new_array(CH * BLOCK * nch)
      local rms = {}
      for b0 = 0, nblocks - 1, CH do
        local nb = math.min(CH, nblocks - b0)
        buf.clear()
        reaper.GetAudioAccessorSamples(acc, RATE, nch, b0 * BLOCK / RATE, nb * BLOCK, buf)
        local t = buf.table(1, nb * BLOCK * nch)
        for b = 0, nb - 1 do
          local e = 0
          for i = b * BLOCK * nch + 1, (b + 1) * BLOCK * nch do e = e + t[i] * t[i] end
          rms[b0 + b + 1] = math.sqrt(e / (BLOCK * nch))
        end
      end
      reaper.DestroyAudioAccessor(acc)
      blocks_all[#blocks_all + 1] = { pos = pos, rms = rms }
    end
  end
  local loudest = 0
  for _, it in ipairs(blocks_all) do
    for _, r in ipairs(it.rms) do if r > loudest then loudest = r end end
  end
  if loudest <= 0 then return nil end
  for _, it in ipairs(blocks_all) do
    local active = {}
    for i, r in ipairs(it.rms) do active[i] = r > loudest * 0.1 and 1 or 0 end
    local n = #active
    local w = math.min(want, n)
    local s = 0
    for i = 1, w do s = s + active[i] end
    local function consider(first, sc)
      if not best_score or sc > best_score then best_score, best_start = sc, it.pos + (first - 1) * BLOCK / RATE end
    end
    consider(1, s)
    for i = w + 1, n do
      s = s + active[i] - active[i - w]
      consider(i - w + 1, s)
    end
  end
  if not best_start then return nil end
  return best_start, best_start + S.ANALYSIS_SECONDS, "busiest " .. S.ANALYSIS_SECONDS .. " s of the clone"
end

-- ---------------------------------------------------------------------------------------------------------------
-- Rendering

-- REAPER's "View: Show FX browser window" (40271), opened if it isn't. Returns false if the action isn't found.
local BROWSER_ACTION = "View: Show FX browser window"
function S.show_fx_browser()
  local sec = reaper.SectionFromUniqueID(0)
  local ok, name = pcall(reaper.kbd_getTextFromCmd, 40271, sec)
  if not ok or name ~= BROWSER_ACTION then return false end
  if reaper.GetToggleCommandStateEx(0, 40271) ~= 1 then reaper.Main_OnCommand(40271, 0) end
  return true
end

-- Selected tracks (GUIDs), and putting them back.
function S.selected_tracks()
  local out = {}
  for i = 0, reaper.CountSelectedTracks(0) - 1 do out[#out + 1] = reaper.GetTrackGUID(reaper.GetSelectedTrack(0, i)) end
  return out
end

function S.select_tracks(guids)
  local want = {}
  for _, g in ipairs(guids) do want[g] = true end
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    reaper.SetTrackSelected(tr, want[reaper.GetTrackGUID(tr)] == true)
  end
end

function S.stem_command()
  if S._stem_cmd then return S._stem_cmd end
  local sec = reaper.SectionFromUniqueID(0)
  local function name(id)
    local ok, s = pcall(reaper.kbd_getTextFromCmd, id, sec)
    return ok and s or ""
  end
  local cached = tonumber(reaper.GetExtState(EXT, "stem_cmd"))
  if cached and name(cached) == STEM_ACTION then
    S._stem_cmd = cached
    return cached
  end
  for id = 40000, 50000 do
    if name(id) == STEM_ACTION then
      reaper.SetExtState(EXT, "stem_cmd", tostring(id), true)
      S._stem_cmd = id
      return id
    end
  end
end

local function all_guids()
  local set = {}
  for i = 0, reaper.CountTracks(0) - 1 do set[reaper.GetTrackGUID(reaper.GetTrack(0, i))] = true end
  return set
end

local function files_in_use()
  local set = {}
  for i = 0, reaper.CountMediaItems(0) - 1 do
    local it = reaper.GetMediaItem(0, i)
    for k = 0, reaper.CountTakes(it) - 1 do
      local take = reaper.GetTake(it, k)
      if take then
        local src = reaper.GetMediaItemTake_Source(take)
        if src then set[reaper.GetMediaSourceFileName(root_source(src))] = true end
      end
    end
  end
  return set
end

local function read_mono(take, srate, nch, len)
  local acc = reaper.CreateTakeAudioAccessor(take)
  local total = math.floor(len * srate)
  local out = {}
  local CH = 32768
  local buf = reaper.new_array(CH * nch)
  local pos = 0
  while pos < total do
    local n = math.min(CH, total - pos)
    buf.clear()
    reaper.GetAudioAccessorSamples(acc, srate, nch, pos / srate, n, buf)
    local t = buf.table(1, n * nch)
    for i = 0, n - 1 do
      local s = 0
      for c = 1, nch do s = s + t[i * nch + c] end
      out[pos + i + 1] = s / nch
    end
    pos = pos + n
  end
  reaper.DestroyAudioAccessor(acc)
  return out
end

-- Render one track (FX and fader included) between t0 and t1 and return its audio as mono samples and the
-- sample rate. The temporary stem track and its file are removed again; the caller restores mutes/selection.
function S.render(track, t0, t1)
  local cmd = S.stem_command()
  if not cmd then return nil, "REAPER's \"" .. STEM_ACTION .. "\" action was not found." end
  reaper.SetMediaTrackInfo_Value(track, "B_MUTE", 0)
  local before = all_guids()
  reaper.SetOnlyTrackSelected(track)
  reaper.GetSet_LoopTimeRange(true, false, t0, t1, false)
  reaper.Main_OnCommand(cmd, 0)

  local new = {}
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    if not before[reaper.GetTrackGUID(tr)] then new[#new + 1] = tr end
  end
  if #new == 0 then return nil, "the render made no stem (cancelled?)" end

  local samples, srate
  local files = {}
  for _, tr in ipairs(new) do
    for j = 0, reaper.CountTrackMediaItems(tr) - 1 do
      local it = reaper.GetTrackMediaItem(tr, j)
      local take = reaper.GetActiveTake(it)
      if take then
        local src = reaper.GetMediaItemTake_Source(take)
        files[#files + 1] = reaper.GetMediaSourceFileName(src)
        if not samples then
          srate = reaper.GetMediaSourceSampleRate(src)
          local nch = math.max(1, reaper.GetMediaSourceNumChannels(src))
          samples = read_mono(take, srate, nch, reaper.GetMediaItemInfo_Value(it, "D_LENGTH"))
        end
      end
    end
  end
  for _, tr in ipairs(new) do reaper.DeleteTrack(tr) end
  -- Delete the stem files, but never a file anything left in the project still plays.
  local used = files_in_use()
  for _, f in ipairs(files) do
    if f ~= "" and not used[f] then
      os.remove(f)
      os.remove(f .. ".reapeaks")
    end
  end
  if not samples then return nil, "the stem had no audio" end
  return samples, srate
end

-- ---------------------------------------------------------------------------------------------------------------
-- State that is put back after the renders

local function save_state()
  local st = { tracks = {}, items = {} }
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    st.tracks[#st.tracks + 1] = {
      tr = tr,
      sel = reaper.GetMediaTrackInfo_Value(tr, "I_SELECTED"),
      mute = reaper.GetMediaTrackInfo_Value(tr, "B_MUTE"),
      solo = reaper.GetMediaTrackInfo_Value(tr, "I_SOLO"),
    }
  end
  for i = 0, reaper.CountMediaItems(0) - 1 do
    local it = reaper.GetMediaItem(0, i)
    st.items[#st.items + 1] = { it = it, sel = reaper.IsMediaItemSelected(it) }
  end
  st.ts, st.te = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
  st.cursor = reaper.GetCursorPosition()
  st.view0, st.view1 = reaper.GetSet_ArrangeView2(0, false, 0, 0, 0, 0)
  return st
end

local function unsolo_all(st)
  for _, t in ipairs(st.tracks) do
    if t.solo ~= 0 then reaper.SetMediaTrackInfo_Value(t.tr, "I_SOLO", 0) end
  end
end

local function restore_state(st)
  for _, t in ipairs(st.tracks) do
    if reaper.ValidatePtr(t.tr, "MediaTrack*") then
      reaper.SetMediaTrackInfo_Value(t.tr, "I_SELECTED", t.sel)
      reaper.SetMediaTrackInfo_Value(t.tr, "B_MUTE", t.mute)
      reaper.SetMediaTrackInfo_Value(t.tr, "I_SOLO", t.solo)
    end
  end
  for _, i in ipairs(st.items) do
    if reaper.ValidatePtr(i.it, "MediaItem*") then reaper.SetMediaItemSelected(i.it, i.sel) end
  end
  reaper.GetSet_LoopTimeRange(true, false, st.ts, st.te, false)
  reaper.SetEditCurPos(st.cursor, false, false)
  reaper.GetSet_ArrangeView2(0, true, 0, 0, st.view0, st.view1)
end

-- ---------------------------------------------------------------------------------------------------------------
-- Offset and polarity

function S.read_fix(tr)
  return {
    offset = reaper.GetMediaTrackInfo_Value(tr, "D_PLAY_OFFSET"),
    flag = reaper.GetMediaTrackInfo_Value(tr, "I_PLAY_OFFSET_FLAG"),
    phase = reaper.GetMediaTrackInfo_Value(tr, "B_PHASE"),
  }
end

function S.write_fix(tr, f)
  if not reaper.ValidatePtr(tr, "MediaTrack*") then return end
  reaper.SetMediaTrackInfo_Value(tr, "D_PLAY_OFFSET", f.offset)
  reaper.SetMediaTrackInfo_Value(tr, "I_PLAY_OFFSET_FLAG", f.flag)
  reaper.SetMediaTrackInfo_Value(tr, "B_PHASE", f.phase)
end

-- ---------------------------------------------------------------------------------------------------------------
-- REAPER's stock Phase Rotator (JS: utility/phase_adjust) on the clone

function S.find_rotator(tr)
  for i = 0, reaper.TrackFX_GetCount(tr) - 1 do
    local ok, ident = reaper.TrackFX_GetNamedConfigParm(tr, i, "fx_ident")
    if ok and ident:find("phase_adjust", 1, true) then return i end
    local _, name = reaper.TrackFX_GetFXName(tr, i, "")
    if name:find("Phase Rotator", 1, true) then return i end
  end
end

-- The rotation in effect (slider degrees; 0 when there is none or it is bypassed), the FX index, enabled.
function S.rotator_state(tr)
  local fx = S.find_rotator(tr)
  if not fx then return 0, nil, false end
  local on = reaper.TrackFX_GetEnabled(tr, fx)
  local v = reaper.TrackFX_GetParam(tr, fx, 0)
  return on and v or 0, fx, on, v
end

local function add_rotator(tr)
  for _, name in ipairs({ "JS:utility/phase_adjust", "JS: Phase Rotator" }) do
    local fx = reaper.TrackFX_AddByName(tr, name, false, -1)
    if fx and fx >= 0 then
      reaper.TrackFX_SetParam(tr, fx, 0, 0)
      return fx
    end
  end
end

-- +1 or -1: which way the Phase Rotator's slider turns the phase, in the terms of xcorr's model. nil = unknown.
function S.rotator_sign()
  local v = tonumber(reaper.GetExtState(EXT, "rot_sign"))
  if v == 1 or v == -1 then return v end
end

-- Find the Phase Rotator's direction once: render the clone with it turned 90 degrees further and see which
-- way the correlation turned. Leaves the rotator on the clone (it is about to be used). Returns true or nil, why.
function S.calibrate(r)
  local clone = S.track_by_guid(r.clone_guid)
  if not clone then return nil, "the track is gone" end
  local st = save_state()
  reaper.Undo_BeginBlock2(0)
  reaper.PreventUIRefresh(1)
  unsolo_all(st)
  local ok, res, why = pcall(function()
    local fx = S.find_rotator(clone)
    if not fx then
      fx = add_rotator(clone)
      if not fx then return nil, "REAPER's Phase Rotator (JS: utility/phase_adjust) could not be added" end
      r.rot_added = true
    end
    reaper.TrackFX_SetEnabled(clone, fx, true)
    local cur = reaper.TrackFX_GetParam(clone, fx, 0)
    local test = cur + 90
    if test > 180 then test = test - 360 end
    reaper.TrackFX_SetParam(clone, fx, 0, test)
    local audio, err = S.render(clone, r.t0, r.t1)
    reaper.TrackFX_SetParam(clone, fx, 0, cur)
    if not audio then return nil, "render failed: " .. tostring(err) end
    local m = X.measure(r.ref_audio, audio, r.srate)
    if not m then return nil, "the test render was silent" end
    local an1 = X.analytic(m.spectrum, r.an.K)
    local l = X.envelope_peak(r.an, r.shift, 24)
    local d = (X.angle(an1, l) - X.angle(r.an, l) + 540) % 360 - 180
    if math.abs(math.abs(d) - 90) > 45 then
      return nil, string.format("the Phase Rotator turned the phase by %.0f degrees instead of 90 " ..
        "(is its latency compensated?)", d)
    end
    reaper.SetExtState(EXT, "rot_sign", d > 0 and "1" or "-1", true)
    return true
  end)
  S.save_record(r)
  restore_state(st)
  reaper.PreventUIRefresh(-1)
  reaper.Undo_EndBlock2(0, "Amp Align: add Phase Rotator", -1)
  if not ok then return nil, tostring(res) end
  return res, why
end

-- Turn the clone's Phase Rotator to v degrees (adds it if needed). No undo point: see commit_rotation.
function S.set_rotation(r, v)
  local clone = S.track_by_guid(r.clone_guid)
  if not clone then return end
  local fx = S.find_rotator(clone)
  if not fx then
    fx = add_rotator(clone)
    if not fx then return end
    r.rot_added = true
  end
  reaper.TrackFX_SetEnabled(clone, fx, true)
  reaper.TrackFX_SetParam(clone, fx, 0, v)
  r.rot = v
  r.rot_touched = true
end

function S.commit_rotation(r)
  local name = string.format("Amp Align: Phase Rotator on %s at %d°", r.clone_label, math.floor(r.rot + 0.5))
  S.save_record(r)
  reaper.Undo_OnStateChangeEx2(0, name, -1, -1)
  return name
end

-- The rotation (slider degrees) and timing that match best; applies both. Returns the undo name.
function S.best_rotation(r, sign)
  local clone = S.track_by_guid(r.clone_guid)
  if not clone then return end
  local phi, l = X.best_rotation(r.an, r.shift, math.floor(0.0005 * r.srate + 0.5))
  local v = r.rot0 + phi / sign
  while v > 180 do v = v - 360 end
  while v < -180 do v = v + 360 end
  reaper.Undo_BeginBlock2(0)
  S.set_rotation(r, v)
  local f = S.read_fix(clone)
  local cur = A.effective_offset(f.offset, f.flag, r.srate)
  reaper.SetMediaTrackInfo_Value(clone, "D_PLAY_OFFSET", A.new_offset(cur, l - r.shift, r.srate))
  reaper.SetMediaTrackInfo_Value(clone, "I_PLAY_OFFSET_FLAG", A.active_flag(f.flag))
  r.change_s = (r.change_s or 0) - (l - r.shift) / r.srate
  r.shift = l
  r.fixed = S.read_fix(clone)
  S.save_record(r)
  local name = string.format("Amp Align: best phase rotation on %s (%d°)", r.clone_label, math.floor(v + 0.5))
  reaper.Undo_EndBlock2(0, name, -1)
  reaper.TrackList_AdjustWindows(false)
  return name
end

-- A row read again from its record (after undo / redo, or a change in the window) keeps its measuring data: work
-- out where the saved timing sits relative to the measurement.
function S.sync(r)
  if not (r.an and r.fixed) then return end
  r.shift = (r.off_an - A.effective_offset(r.fixed.offset, r.fixed.flag, r.srate)) * r.srate
end

-- Predicted match (-1..1) with the rotator at v degrees, or nil while the direction is unknown.
function S.predicted(r, v, sign)
  if not (r.an and sign) then return nil end
  return X.rotated(r.an, sign * (v - r.rot0), r.shift)
end

-- The Phase Rotator as r should have it: the amp's own angle if it was turned for that amp, otherwise as it was
-- before Amp Align (switched off again if Amp Align added it).
local function rotator_for(clone, r, which)
  local fx = S.find_rotator(clone)
  if not fx then return end
  if which == "fixed" and r.fixed and r.rot_touched then
    reaper.TrackFX_SetEnabled(clone, fx, true)
    reaper.TrackFX_SetParam(clone, fx, 0, r.rot)
  elseif r.rot_added then
    reaper.TrackFX_SetEnabled(clone, fx, false)
  elseif r.rot_start then
    reaper.TrackFX_SetEnabled(clone, fx, r.rot_start.on)
    reaper.TrackFX_SetParam(clone, fx, 0, r.rot_start.v)
  end
end

-- A/B: "orig" = as before Amp Align, "fixed" = with its corrections (a row with no result yet: as before).
-- level: with Level match on, the amp is brought up to the loudest amp's level (the same in A and B, so A/B
-- compares only the alignment).
function S.hear(r, which, level)
  local clone = S.track_by_guid(r.clone_guid)
  if not (clone and r.orig) then return end
  S.write_fix(clone, (which == "orig" or not r.fixed) and r.orig or r.fixed)
  rotator_for(clone, r, which)
  if (r.amp_id or "") ~= "" then S.set_gain(clone, level and r.fixed and r.gain_db or nil) end
end

-- How the track is set now, for row r: "fixed", "orig" or "other" (changed by hand, or another amp's settings).
function S.state_of(r)
  local clone = S.track_by_guid(r.clone_guid)
  if not (clone and r.fixed) then return "other" end
  local now = S.read_fix(clone)
  if A.same_fix(now, r.fixed, r.srate) then return "fixed" end
  if A.same_fix(now, r.orig, r.srate) then return "orig" end
  return "other"
end

-- ---------------------------------------------------------------------------------------------------------------
-- Amps: every top-level container in the copy's FX chain is one amp choice (REAPER 7.06+), and plugins outside
-- containers can be chosen as amps too ("Amps..." in the window). Only the chosen amp is on; everything else in
-- the chain (pedals in front, a shared cab) stays as it is.

-- "+{guid}" = plugin chosen as an amp, "-{guid}" = container left out, "@{container}{amp}" = the amp plugin inside a
-- container Amp Align made (pedals go in front of it, and the button is named after it).
local CHOICES = "P_EXT:PhaseAlign_amps"
local GAIN_NAME = "Amp Align level match"
local OLD_GAIN_NAME = "Phase Align level match" -- its name before the script was renamed (0.8.0)
local function is_gain_name(n) return n == GAIN_NAME or n == OLD_GAIN_NAME end

local PREFIXES = { "VST3i", "VST3", "VSTi", "VST2", "VST", "AUi", "AU", "JSFX", "JS", "CLAPi", "CLAP", "LV2i", "LV2",
  "DXi", "DX" }

-- "VST3: Ampknob - Trivium Rhythm (Bogren Digital)" -> "Ampknob - Trivium Rhythm"
function S.short_name(name)
  for _, p in ipairs(PREFIXES) do
    if name:sub(1, #p + 1) == p .. ":" then
      name = name:sub(#p + 2)
      break
    end
  end
  name = name:gsub("^%s+", ""):gsub("%s*%b()$", "")
  return name
end

local function cfg(tr, fx, key)
  local ok, v = reaper.TrackFX_GetNamedConfigParm(tr, fx, key)
  return ok and v or ""
end

-- Guitar Rig names its parameters after the components in its rack ("Citrus On/Off", "Citrus Bass", ...). An amp
-- is a component that is on and has both Bass and Treble controls (cabinets and effects don't). Read again at most
-- every 2 s per plugin, so changing the amp inside Guitar Rig shows up on the button.
local model_cache = {}
function S.rack_amps(tr, fx)
  local key = reaper.TrackFX_GetFXGUID(tr, fx) or tostring(fx)
  local now = reaper.time_precise()
  local c = model_cache[key]
  if c and now - c.t < 2 then return c.text end
  local comps, order, state = {}, {}, {}
  local unused = 0
  for p = 0, math.min(reaper.TrackFX_GetNumParams(tr, fx), 2000) - 1 do
    local _, pn = reaper.TrackFX_GetParamName(tr, fx, p, "")
    if pn:match("^P%d+$") then -- unassigned slots come after the rack's components
      unused = unused + 1
      if unused > 40 then break end
    else
      unused = 0
      local comp = pn:match("^(.-) On/Off$")
      if comp then
        if not comps[comp] then comps[comp], order[#order + 1] = {}, comp end
        local _, v = reaper.TrackFX_GetFormattedParamValue(tr, fx, p, "")
        state[comp] = v
      else
        local c2, ctl = pn:match("^(.-) (%a+)$")
        if c2 and (ctl == "Bass" or ctl == "Treble") then
          comps[c2] = comps[c2] or {}
          comps[c2][ctl] = true
        end
      end
    end
  end
  local amps = {}
  for _, comp in ipairs(order) do
    if comps[comp].Bass and comps[comp].Treble and state[comp] ~= "Off" then amps[#amps + 1] = comp end
  end
  local text = table.concat(amps, " + ")
  model_cache[key] = { t = now, text = text }
  return text
end

-- A plugin's name as shown on its amp button: your own name if you renamed it in REAPER; otherwise its name, plus
-- the amp loaded in it for Guitar Rig ("Guitar Rig 7 – Citrus").
local function fx_name(tr, fx)
  local _, n = reaper.TrackFX_GetFXName(tr, fx, "")
  local name = S.short_name(n)
  if cfg(tr, fx, "renamed_name") == "" and name:find("Guitar Rig", 1, true) then
    local amp = S.rack_amps(tr, fx)
    if amp ~= "" then name = name .. " – " .. amp end
  end
  return name
end

local function is_container(tr, fx)
  return cfg(tr, fx, "fx_type"):lower() == "container" or cfg(tr, fx, "fx_name"):lower() == "container"
end

local function is_ours(tr, fx)
  return is_gain_name(cfg(tr, fx, "renamed_name")) or cfg(tr, fx, "fx_ident"):find("phase_adjust", 1, true) ~= nil
end

-- The plugins inside a top-level container: { { addr, id, name, on } } in chain order.
local function children(tr, fx)
  local out = {}
  for j = 0, (tonumber(cfg(tr, fx, "container_count")) or 0) - 1 do
    local addr = tonumber(cfg(tr, fx, "container_item." .. j))
    if addr then
      out[#out + 1] = { addr = addr, id = reaper.TrackFX_GetFXGUID(tr, addr), name = fx_name(tr, addr),
        on = reaper.TrackFX_GetEnabled(tr, addr) }
    end
  end
  return out
end

-- A container is named after the plugins in it (or its own name, if you renamed it). When Amp Align made it
-- around an amp, the amp comes first and the pedals follow: "Guitar Rig 7 – Citrus (+ Fuzz)".
-- auto: the name Amp Align gave it in REAPER (not yours, so the live name is shown instead).
local function container_label(tr, fx, core, auto)
  local own = cfg(tr, fx, "renamed_name")
  if own ~= "" and own ~= auto then return own, own end
  local kids = children(tr, fx)
  local names, amp, pedals = {}, nil, {}
  for _, k in ipairs(kids) do
    names[#names + 1] = k.name
    if core and k.id == core then amp = k.name else pedals[#pedals + 1] = k.name end
  end
  if #names == 0 then return "(empty container)", "" end
  local full = table.concat(names, "\n")
  if amp then
    return amp .. (#pedals > 0 and (" (+ " .. table.concat(pedals, ", ") .. ")") or ""), full
  end
  return table.concat(names, " + "), full
end

local function read_choices(tr)
  local _, txt = reaper.GetSetMediaTrackInfo_String(tr, CHOICES, "", false)
  local set, cores = {}, {}
  for sign, g in txt:gmatch("([+-])(%b{})") do set[g] = sign end
  for c, a in txt:gmatch("@(%b{})(%b{})") do cores[c] = a end
  return set, cores
end

-- The names Amp Align gave the containers it made ("{guid}=name" lines). A container whose REAPER name is still
-- that name is Amp Align's to keep up to date; one you renamed yourself keeps your name.
local AUTONAMES = "P_EXT:PhaseAlign_names"

local function read_autonames(tr)
  local _, txt = reaper.GetSetMediaTrackInfo_String(tr, AUTONAMES, "", false)
  local t = {}
  for g, n in txt:gmatch("(%b{})=([^\n]*)") do t[g] = n end
  return t
end

local function write_autonames(tr, t)
  local parts = {}
  for g, n in pairs(t) do parts[#parts + 1] = g .. "=" .. n end
  table.sort(parts)
  reaper.GetSetMediaTrackInfo_String(tr, AUTONAMES, table.concat(parts, "\n"), true)
end

local function write_choices(tr, set, cores)
  local parts = {}
  for g, sign in pairs(set) do parts[#parts + 1] = sign .. g end
  for c, a in pairs(cores) do parts[#parts + 1] = "@" .. c .. a end
  table.sort(parts)
  reaper.GetSetMediaTrackInfo_String(tr, CHOICES, table.concat(parts, " "), true)
end

-- Every top-level plugin and container except Amp Align's own: { id, fx, label, full, container, chosen, on }.
function S.chain(tr)
  local set, cores = read_choices(tr)
  local autos = read_autonames(tr)
  local out = {}
  for i = 0, reaper.TrackFX_GetCount(tr) - 1 do
    if not is_ours(tr, i) then
      local e = { id = reaper.TrackFX_GetFXGUID(tr, i), fx = i, on = reaper.TrackFX_GetEnabled(tr, i) }
      e.container = is_container(tr, i)
      if e.container then
        e.label, e.full = container_label(tr, i, cores[e.id], autos[e.id])
        e.sig = S.amp_chain(tr, e.id)
        e.chosen = set[e.id] ~= "-"
      else
        e.label = fx_name(tr, i)
        e.full = e.label
        e.sig = e.id
        e.chosen = set[e.id] == "+"
      end
      out[#out + 1] = e
    end
  end
  return out
end

-- The amp choices, in chain order.
function S.amps(tr)
  local out = {}
  for _, e in ipairs(S.chain(tr)) do
    if e.chosen then out[#out + 1] = e end
  end
  return out
end

-- The amp ids in list order (the order of the FX chain).
function S.amp_order(tr)
  local ids = {}
  for _, a in ipairs(S.amps(tr)) do ids[#ids + 1] = a.id end
  return ids
end

-- The amp that is on (the first, if several are), and how many are on.
function S.active_amp(amps)
  local first, n = nil, 0
  for _, a in ipairs(amps) do
    if a.on then
      n = n + 1
      first = first or a
    end
  end
  return first, n
end

-- Turn amp `id` on and the other amps off.
function S.select_amp(tr, id)
  for _, a in ipairs(S.amps(tr)) do
    if a.on ~= (a.id == id) then reaper.TrackFX_SetEnabled(tr, a.fx, a.id == id) end
  end
end

-- What an amp's sound depends on besides its own settings: the plugins in its container and whether each is on
-- (just the plugin itself for a plain plugin). Saved with its result, so the window can say when a pedal was
-- added, removed or switched since the amp was aligned.
function S.amp_chain(tr, amp_id)
  for i = 0, reaper.TrackFX_GetCount(tr) - 1 do
    if reaper.TrackFX_GetFXGUID(tr, i) == amp_id then
      if not is_container(tr, i) then return amp_id end
      local parts = {}
      for _, k in ipairs(children(tr, i)) do parts[#parts + 1] = k.id .. (k.on and "" or "~") end
      return table.concat(parts, ",")
    end
  end
  return ""
end

local function top_index(tr, id)
  for i = 0, reaper.TrackFX_GetCount(tr) - 1 do
    if reaper.TrackFX_GetFXGUID(tr, i) == id then return i end
  end
end

-- REAPER's address of slot `pos` (0-based) inside the top-level container at index c.
local function slot(tr, c, pos)
  return 0x2000000 + (pos + 1) * (reaper.TrackFX_GetCount(tr) + 1) + (c + 1)
end

-- The top-level plugins and containers (GUIDs) now on the track: to spot the pedal the FX browser adds.
function S.top_ids(tr)
  local set = {}
  for i = 0, reaper.TrackFX_GetCount(tr) - 1 do set[reaper.TrackFX_GetFXGUID(tr, i)] = true end
  return set
end

-- A plugin on the track that wasn't there before (not Amp Align's own): its GUID and name.
function S.new_plugin(tr, before)
  for i = 0, reaper.TrackFX_GetCount(tr) - 1 do
    local id = reaper.TrackFX_GetFXGUID(tr, i)
    if not before[id] and not is_ours(tr, i) then return id, fx_name(tr, i) end
  end
end

-- Put the plugin `pedal_id` (top level) into amp `amp_id`'s container, right in front of the amp. A plain amp
-- plugin is first wrapped in a new container of its own, at its place in the chain; its results and choices move
-- to the container. On / off states stay as they were. One undo point; returns its name and the amp's new id.
function S.add_pedal(tr, amp_id, pedal_id)
  local ai, pi = top_index(tr, amp_id), top_index(tr, pedal_id)
  if not (ai and pi) then return nil, "the amp or the pedal is no longer on the track" end
  local _, pedal_raw = reaper.TrackFX_GetFXName(tr, pi, "")
  local pedal_name = S.short_name(pedal_raw)
  reaper.Undo_BeginBlock2(0)
  reaper.PreventUIRefresh(1)
  local set, cores = read_choices(tr)
  local cont_id, err = amp_id, nil
  if not is_container(tr, ai) then
    -- Wrap the amp: a new container at its place, the amp moved inside (switched on), the container takes over its
    -- on / off state, its choice and its results.
    local was_on = reaper.TrackFX_GetEnabled(tr, ai)
    local c = reaper.TrackFX_AddByName(tr, "Container", false, -1000 - ai)
    if not c or c < 0 then
      err = "REAPER could not add a container (containers need REAPER 7.06 or newer)"
    else
      reaper.TrackFX_CopyToTrack(tr, c + 1, tr, slot(tr, c, 0), true)
      local kids = children(tr, c)
      if #kids ~= 1 or kids[1].id ~= amp_id then
        err = "moving the amp into its container did not work"
      else
        reaper.TrackFX_SetEnabled(tr, kids[1].addr, true)
        reaper.TrackFX_SetEnabled(tr, c, was_on)
        cont_id = reaper.TrackFX_GetFXGUID(tr, c)
        set[amp_id] = nil
        cores[cont_id] = amp_id
        -- its saved results now belong to the container
        local _, txt = reaper.GetSetMediaTrackInfo_String(tr, RECORD, "", false)
        local t = txt ~= "" and A.decode_track(txt) or nil
        if t then
          for _, r in ipairs(t.amps) do
            if r.amp_id == amp_id then r.amp_id = cont_id end
          end
          reaper.GetSetMediaTrackInfo_String(tr, RECORD, A.encode_track(t), true)
        end
      end
    end
  end
  if not err then
    -- The pedal goes in front of the amp inside the container (at the start, if the amp isn't known).
    local ci = top_index(tr, cont_id)
    pi = top_index(tr, pedal_id)
    if pi < ci then -- move it after the container first, so the container keeps its index
      reaper.TrackFX_CopyToTrack(tr, pi, tr, reaper.TrackFX_GetCount(tr) - 1, true)
      ci, pi = top_index(tr, cont_id), top_index(tr, pedal_id)
    end
    local pos = 0
    for j, k in ipairs(children(tr, ci)) do
      if k.id == cores[cont_id] then pos = j - 1 end
    end
    reaper.TrackFX_CopyToTrack(tr, pi, tr, slot(tr, ci, pos), true)
    if top_index(tr, pedal_id) then err = "moving the pedal into the container did not work" end
  end
  write_choices(tr, set, cores)
  S.name_containers(tr)
  reaper.PreventUIRefresh(-1)
  local name = "Amp Align: add " .. pedal_name .. " in front of an amp on track " .. S.track_number(tr)
  reaper.Undo_EndBlock2(0, name, -1)
  reaper.TrackList_AdjustWindows(false)
  if err then return nil, err end
  return name, cont_id
end

-- Name the containers Amp Align made after the amp in them ("Guitar Rig 7 – Citrus"), in REAPER's FX chain too,
-- and keep that name up to date (e.g. another amp chosen inside Guitar Rig). Containers you renamed yourself are
-- left alone. Returns true if a name changed.
function S.name_containers(tr)
  local _, cores = read_choices(tr)
  if next(cores) == nil then return false end
  local autos = read_autonames(tr)
  local changed = false
  for i = 0, reaper.TrackFX_GetCount(tr) - 1 do
    local id = reaper.TrackFX_GetFXGUID(tr, i)
    if cores[id] and is_container(tr, i) then
      local want
      for _, k in ipairs(children(tr, i)) do
        if k.id == cores[id] then want = k.name end
      end
      local cur = cfg(tr, i, "renamed_name")
      if want and (cur == "" or cur == autos[id]) and (cur ~= want or autos[id] ~= want) then
        reaper.TrackFX_SetNamedConfigParm(tr, i, "renamed_name", want)
        autos[id] = want
        changed = true
      end
    end
  end
  if changed then write_autonames(tr, autos) end
  return changed
end

-- Choose or leave out one plugin / container as an amp. One undo point; returns its name.
function S.set_choice(tr, e, chosen)
  local set, cores = read_choices(tr)
  if e.container then set[e.id] = (not chosen) and "-" or nil else set[e.id] = chosen and "+" or nil end
  reaper.Undo_BeginBlock2(0)
  write_choices(tr, set, cores)
  local name = "Amp Align: amp choices on track " .. S.track_number(tr)
  reaper.Undo_EndBlock2(0, name, -1)
  return name
end

-- Level match: REAPER's stock Volume Adjustment at the end of the chain, renamed "Amp Align level match".
function S.find_gain(tr)
  for i = 0, reaper.TrackFX_GetCount(tr) - 1 do
    if is_gain_name(cfg(tr, i, "renamed_name")) then return i end
  end
end

-- dB now applied by it (0 when off or not there).
function S.gain_db(tr)
  local fx = S.find_gain(tr)
  if not fx or not reaper.TrackFX_GetEnabled(tr, fx) then return 0 end
  return (reaper.TrackFX_GetParam(tr, fx, 0))
end

-- Set it to db (nil or about 0: switched off; it is added the first time it is needed).
function S.set_gain(tr, db)
  local fx = S.find_gain(tr)
  if not db or math.abs(db) < 0.05 then
    if fx then reaper.TrackFX_SetEnabled(tr, fx, false) end
    return
  end
  if not fx then
    fx = reaper.TrackFX_AddByName(tr, "JS:utility/volume", false, -1)
    if not fx or fx < 0 then return end
    reaper.TrackFX_SetNamedConfigParm(tr, fx, "renamed_name", GAIN_NAME)
    reaper.TrackFX_SetParam(tr, fx, 1, 150) -- its "Max Volume" would otherwise clip at 0 dB
  elseif cfg(tr, fx, "renamed_name") == OLD_GAIN_NAME then
    reaper.TrackFX_SetNamedConfigParm(tr, fx, "renamed_name", GAIN_NAME) -- one from before the rename
  end
  reaper.TrackFX_SetEnabled(tr, fx, true)
  reaper.TrackFX_SetParam(tr, fx, 0, db)
end

-- ---------------------------------------------------------------------------------------------------------------
-- Records: each aligned copy keeps its result on its own track (P_EXT, saved with the project and part of REAPER's
-- undo history), so the window shows it again after being closed and follows REAPER's undo / redo.


function S.new_run_id() return string.format("%x-%06x", os.time(), math.random(0, 0xffffff)) end

-- Write r's result onto its copy track (next to the results of its other amps).
function S.save_record(r)
  local clone = S.track_by_guid(r.clone_guid)
  if not (clone and r.orig and r.fixed) then return end
  local _, txt = reaper.GetSetMediaTrackInfo_String(clone, RECORD, "", false)
  local t = A.track_put(A.decode_track(txt), r)
  reaper.GetSetMediaTrackInfo_String(clone, RECORD, A.encode_track(t), true)
end

-- One track's saved results (one row per amp, with Level match gains worked out), or {}.
function S.track_rows(tr)
  local _, txt = reaper.GetSetMediaTrackInfo_String(tr, RECORD, "", false)
  local t = txt ~= "" and A.decode_track(txt) or nil
  if not t then return {} end
  local rows = A.track_rows(t, S.amp_order(tr))
  for _, r in ipairs(rows) do r.clone_guid = reaper.GetTrackGUID(tr) end
  return rows
end

-- The saved results of every track aligned to `master` (one row per amp), in track order. The measuring data
-- behind the live rotation readout is not saved (Re-align brings it back).
function S.load_records(master)
  local mg = reaper.GetTrackGUID(master)
  local out = {}
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    local _, txt = reaper.GetSetMediaTrackInfo_String(tr, RECORD, "", false)
    local t = txt ~= "" and tr ~= master and A.decode_track(txt) or nil
    if t and t.master == mg then
      for _, r in ipairs(A.track_rows(t, S.amp_order(tr))) do
        r.clone_guid, r.clone_label, r.ref_label = reaper.GetTrackGUID(tr), S.track_label(tr), S.track_label(master)
        r.loaded = true
        out[#out + 1] = r
      end
    end
  end
  return out
end

-- Reset: a clean slate for one track, whatever was done to it before (also by older versions that saved no
-- record): playback offset off, polarity normal, REAPER's Phase Rotator removed, Amp Align's saved result
-- forgotten. One undo point. Returns its name, or nil when the track was already clean.
function S.is_clean(tr)
  local f = S.read_fix(tr)
  local _, rec = reaper.GetSetMediaTrackInfo_String(tr, RECORD, "", false)
  return A.effective_offset(f.offset, f.flag, 48000) == 0 and f.phase == 0 and not S.find_rotator(tr)
    and not S.find_gain(tr) and rec == ""
end

function S.reset(tr)
  if not reaper.ValidatePtr(tr, "MediaTrack*") or S.is_clean(tr) then return nil end
  reaper.Undo_BeginBlock2(0)
  reaper.PreventUIRefresh(1)
  reaper.SetMediaTrackInfo_Value(tr, "D_PLAY_OFFSET", 0)
  local flag = math.floor(reaper.GetMediaTrackInfo_Value(tr, "I_PLAY_OFFSET_FLAG"))
  reaper.SetMediaTrackInfo_Value(tr, "I_PLAY_OFFSET_FLAG", (flag & ~2) | 1) -- REAPER's default: 0, switched off
  reaper.SetMediaTrackInfo_Value(tr, "B_PHASE", 0)
  for _ = 1, 16 do
    local fx = S.find_rotator(tr) or S.find_gain(tr)
    if not fx then break end
    reaper.TrackFX_Delete(tr, fx)
  end
  reaper.GetSetMediaTrackInfo_String(tr, RECORD, "", true)
  reaper.PreventUIRefresh(-1)
  local name = "Amp Align: reset track " .. S.track_number(tr)
  reaper.Undo_EndBlock2(0, name, -1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  return name
end

-- A fingerprint of every record in the project: it changes when REAPER's undo / redo puts back an earlier state.
function S.records_sig()
  local parts = {}
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    local _, txt = reaper.GetSetMediaTrackInfo_String(tr, RECORD, "", false)
    local _, ch = reaper.GetSetMediaTrackInfo_String(tr, CHOICES, "", false)
    if txt ~= "" or ch ~= "" then
      local order = txt ~= "" and table.concat(S.amp_order(tr), " ") or ""
      parts[#parts + 1] = reaper.GetTrackGUID(tr) .. "\n" .. ch .. "\n" .. order .. "\n" .. txt
    end
  end
  return table.concat(parts, "\n--\n")
end

-- ---------------------------------------------------------------------------------------------------------------
-- Aligning

local function rms_db(buf)
  local sum = 0
  for i = 1, #buf do sum = sum + buf[i] * buf[i] end
  if #buf == 0 or sum <= 0 then return nil end
  return 10 * math.log(sum / #buf, 10)
end

local function align_one(job, cache)
  local clone, ref = job.clone, job.ref
  local r = {
    clone_guid = reaper.GetTrackGUID(clone), ref_guid = reaper.GetTrackGUID(ref),
    clone_label = S.track_label(clone), ref_label = S.track_label(ref), why = job.why,
    amp_id = job.amp_id or "", amp_label = job.amp_label,
    notes = {},
  }
  if r.amp_id ~= "" then r.chain = S.amp_chain(clone, r.amp_id) end
  local t0, t1, range_why = S.analysis_range(clone)
  if not t0 then
    r.status, r.message = "error", "the clone has no audio to analyse"
    return r
  end
  r.range = string.format("%.1f–%.1f s (%s)", t0, t1, range_why)

  local key = r.ref_guid .. "@" .. t0 .. "-" .. t1
  local ref_audio, srate = cache[key], cache[key .. "#sr"]
  if not ref_audio then
    local err
    ref_audio, err = S.render(ref, t0, t1)
    if not ref_audio then
      r.status, r.message = "error", "rendering the reference failed: " .. tostring(err)
      return r
    end
    srate = err
    cache[key], cache[key .. "#sr"] = ref_audio, srate
  end
  r.srate = srate

  r.orig = S.read_fix(clone)
  local orig_s = A.effective_offset(r.orig.offset, r.orig.flag, srate)
  local cur = orig_s
  local flipped, prev_lag, last_audio = false, nil, nil
  for pass = 1, S.MAX_PASSES do
    local audio, err = S.render(clone, t0, t1)
    last_audio = audio
    if not audio then
      r.status, r.message = "error", "rendering the clone failed: " .. tostring(err)
      break
    end
    local m, why = X.measure(ref_audio, audio, srate)
    local v = A.verdict(m)
    r.measure = m
    if pass == 1 then r.first = m end
    if v == "no_signal" or v == "unclear" then
      if pass == 1 then
        r.status = v
        r.message = v == "no_signal"
          and ("one of the tracks is silent in the analysed range (" .. tostring(why) .. ")")
          or "the two tracks don't line up clearly anywhere within ±50 ms, so nothing was changed"
      else
        r.notes[#r.notes + 1] = "the check after correcting was unclear"
      end
      break
    end
    local tol = pass == 1 and A.LAG_TOLERANCE or 0.5
    local time_ok = math.abs(m.lag) <= tol
    if time_ok and m.polarity > 0 then break end
    if pass == S.MAX_PASSES then
      r.notes[#r.notes + 1] = string.format("still %.2f samples off after %d tries", m.lag, pass)
      break
    end
    if m.polarity < 0 then
      if flipped then
        r.notes[#r.notes + 1] = "after flipping the polarity the render still came out inverted"
        break
      end
      reaper.SetMediaTrackInfo_Value(clone, "B_PHASE", 1 - reaper.GetMediaTrackInfo_Value(clone, "B_PHASE"))
      flipped = true
    end
    if not time_ok then
      if prev_lag and math.abs(prev_lag) > 1 and math.abs(m.lag - prev_lag) < 0.5 then
        r.notes[#r.notes + 1] = "the render did not pick up the playback offset"
        break
      end
      cur = A.new_offset(cur, m.lag, srate)
      reaper.SetMediaTrackInfo_Value(clone, "D_PLAY_OFFSET", cur)
      reaper.SetMediaTrackInfo_Value(clone, "I_PLAY_OFFSET_FLAG", A.active_flag(r.orig.flag))
    end
    prev_lag = m.lag
  end
  -- The clone's sound changed: a later job that uses it as reference must render it again.
  for k in pairs(cache) do
    if k:sub(1, #r.clone_guid) == r.clone_guid then cache[k] = nil end
  end
  r.fixed = S.read_fix(clone)
  -- Aligned to this master before (this amp or another): A/B's "original" stays the settings from before the first
  -- alignment, and the Phase Rotator stays as it was found.
  local base, prev = job.base or job.prev, job.prev
  if base and base.ref_guid == r.ref_guid and base.orig then
    r.orig, r.rot_added, r.rot_start = base.orig, base.rot_added, base.rot_start
    orig_s = A.effective_offset(r.orig.offset, r.orig.flag, srate)
  end
  if prev and prev.ref_guid == r.ref_guid and (prev.amp_id or "") == r.amp_id then r.rot_touched = prev.rot_touched end
  -- Loudness of the copy before its fader (and before the level match), compared with the master as heard.
  local c_db, m_db = last_audio and rms_db(last_audio), rms_db(ref_audio)
  local vol = reaper.GetMediaTrackInfo_Value(clone, "D_VOL")
  if c_db and m_db and vol > 0 then
    r.level_db = c_db - 20 * math.log(vol, 10) - S.gain_db(clone) - m_db
  end
  r.change_s = A.effective_offset(r.fixed.offset, r.fixed.flag, srate) - orig_s
  r.flipped = (r.fixed.phase ~= 0) ~= (r.orig.phase ~= 0)
  r.match = r.measure and r.measure.match
  -- What the phase-rotation slider needs: the last measurement (made with the corrections in place).
  if r.measure and r.measure.spectrum and not r.status then
    r.an = X.analytic(r.measure.spectrum, math.floor(0.002 * srate + 0.5))
    r.ref_audio, r.t0, r.t1, r.shift = ref_audio, t0, t1, 0
    r.off_an, r.change_an = A.effective_offset(r.fixed.offset, r.fixed.flag, srate), r.change_s
    local in_effect, fx, on, v = S.rotator_state(clone)
    r.rot0, r.rot = in_effect, in_effect
    if fx and not r.rot_start then r.rot_start = { on = on, v = v } end
  end
  if not r.status then
    r.status = A.verdict(r.first) == "weak" and "weak" or "done"
  end
  return r
end

-- Align every job. Returns the results (one per job) and the undo point's name.
-- Before measuring an amp: only that amp on, its own earlier result in place (or the track as it was before Phase
-- Align, for an amp not aligned yet), level match off so the loudness reading is the amp's own.
local function prepare_amp(job)
  if (job.amp_id or "") == "" then return end
  S.select_amp(job.clone, job.amp_id)
  if job.prev and job.prev.fixed then
    S.hear(job.prev, "fixed", false)
  elseif job.base then
    S.hear({ clone_guid = job.base.clone_guid, amp_id = job.amp_id, orig = job.base.orig,
      rot_added = job.base.rot_added, rot_start = job.base.rot_start }, "orig", false)
  end
  S.set_gain(job.clone, nil)
end

-- finish(results), if given, runs at the end inside the same undo point (e.g. to switch back to the amp you had on).
function S.run(jobs, finish)
  if reaper.GetPlayState() & 1 ~= 0 then reaper.OnStopButton() end
  local st = save_state()
  reaper.Undo_BeginBlock2(0)
  reaper.PreventUIRefresh(1)
  unsolo_all(st)
  local cache, results = {}, {}
  local run = S.new_run_id()
  local bases = {} -- per track: the first result of this run, for amps that track had no result for before
  local ok, err = pcall(function()
    for _, job in ipairs(jobs) do
      if reaper.ValidatePtr(job.clone, "MediaTrack*") and reaper.ValidatePtr(job.ref, "MediaTrack*") then
        local g = reaper.GetTrackGUID(job.clone)
        job.base = job.base or bases[g] -- every amp starts from the track as it was before Amp Align
        prepare_amp(job)
        local r = align_one(job, cache)
        r.run = run
        if r.status == "done" or r.status == "weak" then
          S.save_record(r)
          bases[g] = bases[g] or r
        end
        results[#results + 1] = r
      end
    end
    if finish then finish(results) end
  end)
  restore_state(st)
  reaper.PreventUIRefresh(-1)
  local parts = {}
  for _, r in ipairs(results) do
    if r.change_s and (math.abs(r.change_s * (r.srate or 48000)) >= A.LAG_TOLERANCE or r.flipped) then
      parts[#parts + 1] = string.format("track %s%s %+.2f ms%s", r.clone_label:match("^Track (%d+)") or "?",
        r.amp_label and (" (" .. r.amp_label .. ")") or "", r.change_s * 1000, r.flipped and " polarity flipped" or "")
    end
  end
  local undo_name = "Amp Align: " .. (#parts > 0 and table.concat(parts, ", ") or "no change")
  reaper.Undo_EndBlock2(0, undo_name, -1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  if not ok then error(err, 0) end
  return results, undo_name
end

return S
