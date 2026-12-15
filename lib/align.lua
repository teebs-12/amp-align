-- Phase Align: decisions that need no REAPER calls (unit-tested outside REAPER).
--   * which track is the reference for each selected clone
--   * the track playback offset maths and its sign convention
--   * whether a measurement is good enough to act on, and how to say what was done

local A = {}

A.LAG_TOLERANCE = 0.25 -- samples: closer than this counts as lined up
A.MIN_MATCH = 0.2      -- below this the two tracks barely resemble each other: don't touch anything
A.MIN_CONFIDENCE = 0.05
A.WEAK_MATCH = 0.6     -- below this: applied, but say the tones differ a lot

-- Track playback offset as REAPER stores it -> seconds actually in effect.
-- flag: I_PLAY_OFFSET_FLAG (&1 = bypassed, &2 = value is in samples).
function A.effective_offset(value, flag, srate)
  flag = math.floor(flag or 0)
  if flag & 1 ~= 0 then return 0 end
  if flag & 2 ~= 0 then return (value or 0) / srate end
  return value or 0
end

-- A clone measured lag samples late (positive lag) has to play that much earlier.
function A.new_offset(current_s, lag, srate)
  return current_s - lag / srate
end

-- Flag value to store with an offset in seconds that is in effect: bypass and samples bits cleared.
function A.active_flag(flag)
  return math.floor(flag or 0) & ~3
end

local function shares_audio(ci, ti)
  if ci.file ~= ti.file or ci.file == nil or ci.file == "" then return 0 end
  if math.abs(ci.pos - ti.pos) < 0.001 and math.abs((ci.offs or 0) - (ti.offs or 0)) < 0.001 then return 1000 end
  if ci.pos < ti.pos + ti.len and ti.pos < ci.pos + ci.len then return 1 end
  return 0
end

-- How much track c shares with track t: 1000 per item with the same file at the same place, 1 per
-- overlapping item with the same file.
local function score(c, t)
  local s = 0
  for _, ci in ipairs(c.items) do
    for _, ti in ipairs(t.items) do s = s + shares_audio(ci, ti) end
  end
  return s
end

A.score = score

-- tracks: array of { index = 1-based track number, items = { {file, pos, len, offs}, ... } }
-- selected: array of track numbers the user selected.
-- The topmost selected track is the master: it is never changed.
--   * Only the master selected: every other track that plays the same audio is a copy to align.
--   * More tracks selected: those are the copies, whatever they play.
-- Returns pairs { clone = n, ref = master, why = "..." } in track order, and the master's track number.
function A.plan(tracks, selected)
  local by_index, seen, order = {}, {}, {}
  for _, t in ipairs(tracks) do by_index[t.index] = t end
  for _, n in ipairs(selected) do
    if by_index[n] and not seen[n] then
      seen[n] = true
      order[#order + 1] = n
    end
  end
  table.sort(order)
  if #order == 0 then return {}, nil end
  local master = by_index[order[1]]

  local pairs_ = {}
  local function add(t)
    local s = score(t, master)
    local why = s >= 1000 and "same audio, same position" or (s > 0 and "same audio file" or "selected with it")
    pairs_[#pairs_ + 1] = { clone = t.index, ref = master.index, why = why }
  end
  if #order > 1 then
    for i = 2, #order do add(by_index[order[i]]) end
  else
    for _, t in ipairs(tracks) do
      if t.index ~= master.index and score(t, master) > 0 then add(t) end
    end
  end
  return pairs_, master.index
end

-- Is a measurement good enough to act on? Returns "ok", "weak" (act, but warn) or a reason not to act.
function A.verdict(m)
  if not m then return "no_signal" end
  if m.match < A.MIN_MATCH or m.confidence < A.MIN_CONFIDENCE then return "unclear" end
  if m.match < A.WEAK_MATCH then return "weak" end
  return "ok"
end

local function signed(v, fmt)
  local s = string.format(fmt, math.abs(v))
  if tonumber(s) == 0 then return s end
  return (v < 0 and "\u{2212}" or "+") .. s
end

function A.fmt_ms(seconds) return signed(seconds * 1000, "%.2f") .. " ms" end
function A.fmt_samples(seconds, srate) return signed(seconds * srate, "%.1f") .. " samples" end

-- One line saying what changed. change_s: offset change in seconds; flipped: polarity was toggled.
function A.describe(change_s, flipped, srate)
  local parts = {}
  if math.abs(change_s * srate) < A.LAG_TOLERANCE then
    parts[#parts + 1] = "timing already lined up"
  else
    parts[#parts + 1] = string.format("moved %s (%s) %s", A.fmt_ms(change_s), A.fmt_samples(change_s, srate),
      change_s < 0 and "earlier" or "later")
  end
  parts[#parts + 1] = flipped and "polarity flipped" or "polarity unchanged"
  return table.concat(parts, ", ")
end

-- ---------------------------------------------------------------------------------------------------------------
-- The record saved on each aligned copy track: plain "key=value" lines.

local function num(v) return string.format("%.12g", v or 0) end
local function one_line(s) return (tostring(s or ""):gsub("[\r\n]", " ")) end
local function fix_text(f) return num(f.offset) .. "," .. num(f.flag) .. "," .. num(f.phase) end
local function fix_parse(s)
  local a, b, c = (s or ""):match("^([^,]*),([^,]*),([^,]*)$")
  if not a then return nil end
  return { offset = tonumber(a) or 0, flag = tonumber(b) or 0, phase = tonumber(c) or 0 }
end

-- Two offset / polarity settings that sound the same.
function A.same_fix(a, b, srate)
  if not (a and b) then return false end
  local d = A.effective_offset(a.offset, a.flag, srate or 48000) - A.effective_offset(b.offset, b.flag, srate or 48000)
  return math.abs(d) < 1e-9 and (a.phase ~= 0) == (b.phase ~= 0)
end

function A.encode_record(r)
  local notes = {}
  for i, n in ipairs(r.notes or {}) do notes[i] = one_line(n):gsub("|", "/") end
  return table.concat({
    "v=1",
    "run=" .. one_line(r.run),
    "master=" .. one_line(r.ref_guid),
    "why=" .. one_line(r.why),
    "status=" .. (r.status == "weak" and "weak" or "done"),
    "srate=" .. num(r.srate),
    "change=" .. num(r.change_s),
    "match=" .. (r.match and num(r.match) or ""),
    "range=" .. one_line(r.range),
    "notes=" .. table.concat(notes, " | "),
    "orig=" .. fix_text(r.orig),
    "fixed=" .. fix_text(r.fixed),
    "rot=" .. num(r.rot),
    "rot_touched=" .. (r.rot_touched and 1 or 0),
    "rot_added=" .. (r.rot_added and 1 or 0),
    "rot_start=" .. (r.rot_start and (num(r.rot_start.v) .. "," .. (r.rot_start.on and 1 or 0)) or ""),
  }, "\n")
end

-- Back to the fields of a result row, or nil when the text isn't a usable record.
function A.decode_record(txt)
  local kv = {}
  for line in (txt or ""):gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k then kv[k] = v end
  end
  local orig, fixed = fix_parse(kv.orig), fix_parse(kv.fixed)
  if kv.v ~= "1" or not (orig and fixed) or (kv.master or "") == "" then return nil end
  local r = {
    run = kv.run, ref_guid = kv.master, why = kv.why,
    status = kv.status == "weak" and "weak" or "done",
    srate = tonumber(kv.srate) or 48000, change_s = tonumber(kv.change) or 0, match = tonumber(kv.match),
    range = (kv.range or "") ~= "" and kv.range or nil, notes = {},
    orig = orig, fixed = fixed,
    rot = tonumber(kv.rot) or 0, rot_touched = kv.rot_touched == "1", rot_added = kv.rot_added == "1",
  }
  for n in (kv.notes or ""):gmatch("[^|]+") do
    n = n:match("^%s*(.-)%s*$")
    if n ~= "" then r.notes[#r.notes + 1] = n end
  end
  local v, on = (kv.rot_start or ""):match("^([^,]+),([01])$")
  if v then r.rot_start = { v = tonumber(v), on = on == "1" } end
  r.flipped = (fixed.phase ~= 0) ~= (orig.phase ~= 0)
  return r
end

return A
