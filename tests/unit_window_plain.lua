-- A clean copy track with plain plugins (no containers, nothing aligned), like after Reset: Amps... must be there.
-- Stand-in REAPER + ImGui: runs PhaseAlign.lua's window code on a copy track with two amp containers.
local LIB = "./"
local function T(n, name, fx) return { guid = "{T" .. n .. "}", name = name, fx = fx or {}, ext = {},
  info = { D_PLAY_OFFSET = 0, I_PLAY_OFFSET_FLAG = 1, B_PHASE = 0, IP_TRACKNUMBER = n, D_VOL = 1 } } end
local function FX(name, opts) opts = opts or {}; return { name = name, guid = opts.guid or ("{" .. name .. "}"), on = opts.on ~= false,
  type = opts.type or "VST3", kids = opts.kids, renamed = opts.renamed or "", ident = opts.ident or name, p = { [0] = 0, [1] = 0 } } end
local master = T(1, "L squishy", { FX("VST3: Archetype Nolly X (Neural DSP)") })
local copy = T(2, "L squishy", {
  FX("VST3: Guitar Rig 7 (Native Instruments)", { guid = "{GR}" }),  -- params set below
  FX("VST3: Ampknob - Trivium Rhythm (Bogren Digital)", { guid = "{AK}", on = false }),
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
  SectionFromUniqueID = function() return 0 end,
  kbd_getTextFromCmd = function(id) return id == 40271 and "View: Show FX browser window" or "" end,
  GetToggleCommandStateEx = function() return BROWSER and 1 or 0 end,
  Main_OnCommand = function(id) if id == 40271 then BROWSER = true end end,
  CountSelectedTracks = function() local n = 0 for _, t in ipairs(tracks) do if t.sel then n = n + 1 end end return n end,
  GetSelectedTrack = function(_, i) local n = -1 for _, t in ipairs(tracks) do if t.sel then n = n + 1 if n == i then return t end end end end,
  SetTrackSelected = function(t, on) t.sel = on end,
  SetOnlyTrackSelected = function(t) for _, x in ipairs(tracks) do x.sel = (x == t) end end,
  TrackFX_GetNumParams = function(t, i) return #(fxat(t, i).params or {}) end,
  TrackFX_GetParamName = function(t, i, p) return true, fxat(t, i).params[p + 1][1] end,
  TrackFX_GetFormattedParamValue = function(t, i, p) return true, fxat(t, i).params[p + 1][2] end,
}, { __index = function(_, k) error("reaper." .. k .. " not stubbed", 2) end })

-- ImGui stub: buttons whose label contains CLICK are clicked; KEY is the key pressed.
CLICK, KEY = nil, nil
SHOWN = {}
local ImGui = setmetatable({}, { __index = function(t, k)
  if k:match("^[A-Z][%w]*_") then return k end -- constants
  return function(ctx, label, ...)
    if k == "Begin" then return true, true end
    if k == "IsItemClicked" then return RCLICK ~= nil and LAST ~= nil and LAST:find(RCLICK, 1, true) ~= nil end
    if k == "Button" or k == "SmallButton" or k == "Selectable" then
      if type(label) == "string" then SHOWN[#SHOWN + 1] = label; LAST = label end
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

-- Guitar Rig's parameters as REAPER reads them from your track 10: macros, then the rack's components.
local function rack(amp, amp_on)
  local p = { { "Program Change", "no sound" } }
  for i = 1, 16 do p[#p + 1] = { "Macros Control " .. i, "0.50" } end
  for _, x in ipairs({ { amp .. " On/Off", amp_on }, { amp .. " Lo Cut", "3.24" }, { amp .. " Bass", "3.55" },
    { amp .. " Treble", "9.54" }, { amp .. " Presence", "8.57" }, { amp .. " Gain", "7.16" }, { amp .. " Master", "12.00" },
    { "Matched Cabinet Pro On/Off", "On" }, { "Matched Cabinet Pro Volume", "-8.9dB" },
    { "Skreamer On/Off", "On" }, { "Skreamer Drive", "5" }, { "Skreamer Tone", "5" } }) do p[#p + 1] = x end
  for i = #p, 99 do p[#p + 1] = { string.format("P%03d", i), "unused" } end
  return p
end
copy.fx[1].params = rack("Citrus", "On")
master.sel = true -- launched from the master
local chunk = assert(loadfile(LIB .. "PhaseAlign.lua"))
local captured
reaper.defer = function(f) captured = captured or f end
chunk()
local function frame_once() SHOWN = {}; captured() end
local function shown(pat) for _, s in ipairs(SHOWN) do if tostring(s):find(pat, 1, true) then return true end end end

frame_once()
assert(shown("Amps…"), "Amps... shown for the clean track in the menu")
assert(shown("click Amps"), "hint says to click Amps...")
assert(not shown("###amp"), "no amp buttons yet")
POPUP = true
CLICK = "Guitar Rig 7 – Citrus##fx"; frame_once()
CLICK = "Ampknob - Trivium Rhythm##fx"; frame_once()
CLICK = nil; POPUP = false
assert(copy.ext["P_EXT:PhaseAlign_amps"] == "+{AK} +{GR}", tostring(copy.ext["P_EXT:PhaseAlign_amps"]))
frame_once()
assert(shown("1   Guitar Rig 7 – Citrus###amp1") and shown("2   Ampknob - Trivium Rhythm###amp2"),
  "two amp buttons, Guitar Rig's named after the amp in its rack")
assert(shown("Align all amps"), "Align all amps offered")
KEY = ImGui.Key_2; frame_once(); KEY = nil
assert(copy.fx[2].on and not copy.fx[1].on, "key 2 switches to the Ampknob")
-- The amp is changed inside Guitar Rig: the button follows (within 2 s).
copy.fx[1].params = rack("Jump", "On")
local clock = os.clock
os.clock = function() return clock() + 10 end -- time moves on
frame_once()
assert(shown("1   Guitar Rig 7 – Jump###amp1"), "button follows the amp changed inside Guitar Rig")
-- Amp switched off inside Guitar Rig: plain name.
copy.fx[1].params = rack("Jump", "Off")
os.clock = function() return clock() + 20 end
frame_once()
assert(shown("1   Guitar Rig 7###amp1"), "no amp on in the rack: just the plugin name")
-- Renamed in REAPER: your name wins.
copy.fx[1].renamed = "GR clean"
os.clock = function() return clock() + 30 end
frame_once()
assert(shown("1   GR clean###amp1"), "renamed plugin keeps your name")
-- Right-click an amp button: the FX browser opens, the copy is selected meanwhile; a plugin arriving on the track
-- goes to S.add_pedal; then the selection is put back. (S.add_pedal itself was checked in REAPER.)
copy.fx[1].renamed = ""
os.clock = function() return clock() + 40 end -- past the name caches
master.sel = true
local S = require("session")
local calls = {}
S.add_pedal = function(tr, amp_id, pedal_id) calls[#calls + 1] = { tr, amp_id, pedal_id } return "Phase Align: add pedal", "{NEWC}" end
RCLICK = "Guitar Rig 7"; frame_once(); RCLICK = nil
assert(BROWSER, "FX browser opened")
assert(copy.sel and not master.sel, "the copy is selected while waiting, so a double-click adds there")
frame_once()
assert(shown("Waiting for a pedal for Guitar Rig 7"), "waiting banner")
copy.fx[#copy.fx + 1] = FX("VST3: Fuzz Face (Some Vendor)", { guid = "{FUZZ}" })
frame_once()
assert(#calls == 1 and calls[1][1] == copy and calls[1][2] == "{GR}" and calls[1][3] == "{FUZZ}", "pedal placed in front of amp 1")
assert(master.sel and not copy.sel, "selection put back")
frame_once()
assert(not shown("Waiting for a pedal"), "banner gone")
assert(shown("Added Fuzz Face in front of Guitar Rig 7"), "status says what happened")
-- Cancel: nothing added, selection put back.
RCLICK = "Ampknob"; frame_once(); RCLICK = nil
assert(copy.sel)
CLICK = "Cancel##pedal"; frame_once(); CLICK = nil
assert(master.sel and not copy.sel and #calls == 1, "cancel: selection back, nothing added")
print("plain plugins test: all passed")
