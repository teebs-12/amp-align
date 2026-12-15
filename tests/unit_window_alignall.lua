-- Align all amps on a stand-in REAPER with synthetic amps of known delay, polarity and loudness.
-- Stand-in REAPER + ImGui: runs PhaseAlign.lua's window code on a copy track with two amp containers.
local LIB = "./"
local function T(n, name, fx) return { guid = "{T" .. n .. "}", name = name, fx = fx or {}, ext = {},
  info = { D_PLAY_OFFSET = 0, I_PLAY_OFFSET_FLAG = 1, B_PHASE = 0, IP_TRACKNUMBER = n, D_VOL = 1 } } end
local function FX(name, opts) opts = opts or {}; return { name = name, guid = opts.guid or ("{" .. name .. "}"), on = opts.on ~= false,
  type = opts.type or "VST3", kids = opts.kids, renamed = opts.renamed or "", ident = opts.ident or name, p = { [0] = 0, [1] = 0 } } end
local master = T(1, "L squishy", { FX("VST3: Archetype Nolly X (Neural DSP)") })
local copy = T(2, "L squishy", {
  FX("VST: GTune (GVST)"),
  FX("Container", { type = "Container", guid = "{C1}", kids = { FX("VST3: Ampknob - Trivium Rhythm (Bogren Digital)"), FX("VST3: IR Loader (X)") } }),
  FX("Container", { type = "Container", guid = "{C2}", on = false, kids = { FX("VST3: Guitar Rig 7 (Native Instruments)") } }),
})
local tracks = { master, copy, T(3, "other") }
local selected = master
local undo = {}
local function fxat(t, i)
  if i >= 0x2000000 then local x = i - 0x2000000; return t._addr[x] end
  return t.fx[i + 1]
end
reaper = setmetatable({
  CountTracks = function() return #tracks end,
  GetTrack = function(_, i) return tracks[i + 1] end,
  GetSelectedTrack = function() return selected end,
  GetTrackGUID = function(t) return t.guid end,
  ValidatePtr = function(t) return t ~= nil end,
  GetTrackName = function(t) return true, t.name end,
  GetMediaTrackInfo_Value = function(t, k) return t.info[k] or 0 end,
  SetMediaTrackInfo_Value = function(t, k, v) t.info[k] = v end,
  GetSetMediaTrackInfo_String = function(t, k, v, set) if set then t.ext[k] = v end return true, t.ext[k] or "" end,
  TrackFX_GetCount = function(t) return #t.fx end,
  TrackFX_GetFXName = function(t, i) local f = fxat(t, i); return true, f.renamed ~= "" and f.renamed or f.name end,
  TrackFX_GetFXGUID = function(t, i) return fxat(t, i).guid end,
  TrackFX_GetEnabled = function(t, i) return fxat(t, i).on end,
  TrackFX_SetEnabled = function(t, i, on) fxat(t, i).on = on end,
  TrackFX_GetParam = function(t, i, p) return fxat(t, i).p[p] end,
  TrackFX_SetParam = function(t, i, p, v) fxat(t, i).p[p] = v end,
  TrackFX_Delete = function(t, i) table.remove(t.fx, i + 1) end,
  TrackFX_SetNamedConfigParm = function(t, i, k, v) if k == "renamed_name" then fxat(t, i).renamed = v end return true end,
  TrackFX_GetNamedConfigParm = function(t, i, k)
    local f = fxat(t, i)
    if k == "fx_type" then return true, f.type end
    if k == "renamed_name" then return true, f.renamed end
    if k == "fx_ident" then return true, f.ident end
    if k == "container_count" then return true, tostring(#(f.kids or {})) end
    local j = k:match("^container_item%.(%d+)$")
    if j then t._addr = t._addr or {}; local a = #t._addr + 1; t._addr[a] = f.kids[tonumber(j) + 1]; return true, tostring(0x2000000 + a) end
    return false, ""
  end,
  TrackFX_AddByName = function(t, name) local f = FX(name == "JS:utility/volume" and "JS: Volume Adjustment" or name,
    { type = "JS", ident = name }); f.p[0] = 6; t.fx[#t.fx + 1] = f; return #t.fx - 1 end,
  Undo_BeginBlock2 = function() end,
  Undo_EndBlock2 = function(_, n) undo[#undo + 1] = n end,
  Undo_CanUndo2 = function() return undo[#undo] end,
  Undo_OnStateChangeEx2 = function(_, n) undo[#undo + 1] = n end,
  GetExtState = function() return "" end, SetExtState = function() end,
  time_precise = function() return os.clock() * 1000 end,
  ImGui_GetBuiltinPath = function() return "/nonexistent" end,
  set_action_options = function() end, atexit = function() end,
  defer = function() end, ShowConsoleMsg = function(m) io.stderr:write(m) end, ShowMessageBox = function(m) print(m) end,
  TrackList_AdjustWindows = function() end, UpdateArrange = function() end, PreventUIRefresh = function() end,
  CountTrackMediaItems = function() return 0 end,
  TrackFX_GetNumParams = function(t, i) return #(fxat(t, i).params or {}) end,
  TrackFX_GetParamName = function(t, i, p) return true, fxat(t, i).params[p + 1][1] end,
  TrackFX_GetFormattedParamValue = function(t, i, p) return true, fxat(t, i).params[p + 1][2] end,
  CountMediaItems = function() return 0 end, GetPlayState = function() return 0 end,
  GetSet_LoopTimeRange = function() return 0, 1.5 end, GetCursorPosition = function() return 0 end,
  GetSet_ArrangeView2 = function() return 0, 10 end, SetEditCurPos = function() end,
}, { __index = function(_, k) error("reaper." .. k .. " not stubbed", 2) end })

-- ImGui stub: buttons whose label contains CLICK are clicked; KEY is the key pressed.
CLICK, KEY = nil, nil
SHOWN = {}
local ImGui = setmetatable({}, { __index = function(t, k)
  if k:match("^[A-Z][%w]*_") then return k end -- constants
  return function(ctx, label, ...)
    if k == "Begin" then return true, true end
    if k == "Button" or k == "SmallButton" or k == "Selectable" then
      if type(label) == "string" then SHOWN[#SHOWN + 1] = label end
      return CLICK ~= nil and type(label) == "string" and label:find(CLICK, 1, true) ~= nil
    end
    if k == "BeginPopup" then return POPUP == true end
    if k == "IsKeyPressed" then return label == KEY end
    if k == "IsWindowFocused" then return true end
    if k == "SliderInt" then return false, select(1, ...) end
    if k == "Text" or k == "TextColored" then
      local s = k == "Text" and label or select(1, ...)
      SHOWN[#SHOWN + 1] = s
    end
    return false
  end
end })
package.preload["imgui"] = function() return function() return ImGui end end
package.path = LIB .. "lib/?.lua;" .. package.path


local H = dofile(LIB .. "tests/helper.lua")
local SR = 48000
local dry = H.guitar(SR, 65536, 7)
local AMP = { ["{C1}"] = { delay = 30, pol = -1, gain = 2 }, ["{C2}"] = { delay = 50, pol = 1, gain = 0.5 } }
local renders = 0
local chunk = assert(loadfile(LIB .. "PhaseAlign.lua"))
local captured
reaper.defer = function(f) captured = captured or f end
chunk()
local S = require("session")
local Am = require("align")
S.render = function(tr, t0, t1)
  renders = renders + 1
  if tr == master then return dry, SR end
  local amp
  for i, f in ipairs(tr.fx) do if f.type == "Container" and f.on then amp = AMP[f.guid] end end
  local off = Am.effective_offset(tr.info.D_PLAY_OFFSET, tr.info.I_PLAY_OFFSET_FLAG, SR) * SR
  local g = amp.gain * (tr.info.B_PHASE ~= 0 and -1 or 1) * amp.pol
  for _, f in ipairs(tr.fx) do
    if f.renamed == "Phase Align level match" and f.on then g = g * 10 ^ (f.p[0] / 20) end
  end
  local out = H.delay(dry, amp.delay + off)
  for i = 1, #out do out[i] = out[i] * g end
  return out, SR
end
local function frame_once() SHOWN = {}; captured() end

CLICK = "Align all amps"; frame_once(); CLICK = nil
frame_once(); frame_once(); frame_once()
local t = Am.decode_track(copy.ext["P_EXT:PhaseAlign_record"])
assert(t and #t.amps == 2, "two amps saved")
local by = {}
for _, r in ipairs(Am.track_rows(t)) do by[r.amp_id] = r end
local a1, a2 = by["{C1}"], by["{C2}"]
print(string.format("amp 1: offset %.3f samples, phase %d, level %+.2f dB, match %.3f", a1.fixed.offset * SR, a1.fixed.phase, a1.level_db, a1.match))
print(string.format("amp 2: offset %.3f samples, phase %d, level %+.2f dB, match %.3f", a2.fixed.offset * SR, a2.fixed.phase, a2.level_db, a2.match))
assert(math.abs(a1.fixed.offset * SR + 30) < 0.3 and a1.fixed.phase == 1 and a1.flipped, "amp 1: -30 samples, flipped")
assert(math.abs(a2.fixed.offset * SR + 50) < 0.3 and a2.fixed.phase == 0 and not a2.flipped, "amp 2: -50 samples")
assert(math.abs(a1.level_db - 6.02) < 0.2 and math.abs(a2.level_db + 6.02) < 0.2, "levels")
assert(t.orig.offset == 0 and t.orig.flag == 1 and t.orig.phase == 0, "shared original = before Phase Align")
assert(copy.fx[2].on and not copy.fx[3].on, "back on amp 1 (the one that was on)")
assert(math.abs(copy.info.D_PLAY_OFFSET * SR + 30) < 0.3 and copy.info.B_PHASE == 1, "amp 1's alignment in place")
local gfx; for _, f in ipairs(copy.fx) do if f.renamed == "Phase Align level match" then gfx = f end end
assert(not gfx or not gfx.on, "amp 1 is the loudest: Level match adds nothing")
print("undo point: " .. undo[#undo])
-- Switch to amp 2: its own alignment, brought up 12 dB to amp 1's level.
KEY = ImGui.Key_2; frame_once(); KEY = nil
for _, f in ipairs(copy.fx) do if f.renamed == "Phase Align level match" then gfx = f end end
assert(copy.fx[3].on and math.abs(copy.info.D_PLAY_OFFSET * SR + 50) < 0.3 and copy.info.B_PHASE == 0, "amp 2 alignment")
assert(gfx and gfx.on and math.abs(gfx.p[0] - 12.04) < 0.15, "amp 2 brought up about 12 dB")
-- Both now play lined up and equally loud (as loud as amp 1, 6 dB above the master).
local levels = {}
for _, k in ipairs({ ImGui.Key_1, ImGui.Key_2 }) do
  KEY = k; frame_once(); KEY = nil
  local out = S.render(copy)
  local X = require("xcorr")
  local m = X.measure(dry, out, SR)
  local e1, e2 = 0, 0
  for i = 1, #dry do e1 = e1 + dry[i] ^ 2; e2 = e2 + out[i] ^ 2 end
  local lv = 10 * math.log(e2 / e1, 10)
  levels[#levels + 1] = lv
  print(string.format("after switching: lag %.3f, polarity %d, level vs master %+.2f dB", m.lag, m.polarity, lv))
  assert(math.abs(m.lag) < 0.3 and m.polarity > 0 and math.abs(lv - 6.02) < 0.2)
end
assert(math.abs(levels[1] - levels[2]) < 0.2, "both amps equally loud")
print("renders: " .. renders)
print("mock align-all test: all passed")
