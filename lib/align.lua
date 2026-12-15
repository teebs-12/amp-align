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

-- Level match evens out the amps of one track against a reference amp: the first amp in `order` (the amp list, top
-- first) that has a loudness reading. The reference stays as it is; every other amp is turned up or down to its
-- level (by at most 24 dB), so adding a louder amp later changes nothing for the others. Sets r.gain_db (what
-- Level match adds), r.vs_ref (dB compared with the reference) and r.is_ref on every row with a reading.
function A.level_gains(rows, order)
  local by = {}
  for _, r in ipairs(rows) do
    if r.level_db and (r.amp_id or "") ~= "" then by[r.amp_id] = r end
  end
  local ref
  for _, id in ipairs(order or {}) do
    if by[id] then ref = by[id] break end
  end
  if not ref then -- no list given: the first amp in the record
    for _, r in ipairs(rows) do
      if by[r.amp_id or ""] == r then ref = r break end
    end
  end
  for _, r in ipairs(rows) do
    if ref and by[r.amp_id or ""] == r then
      r.vs_ref, r.is_ref = r.level_db - ref.level_db, r == ref
      r.gain_db = math.floor(math.max(-24, math.min(24, -r.vs_ref)) * 10 + 0.5) / 10
    else
      r.vs_ref, r.is_ref, r.gain_db = nil, nil, nil
    end
  end
end

local function rot_start_text(rs) return rs and (num(rs.v) .. "," .. (rs.on and 1 or 0)) or "" end

local function amp_lines(out, r)
  local notes = {}
  for i, n in ipairs(r.notes or {}) do notes[i] = (one_line(n):gsub("|", "/")) end
  out[#out + 1] = "amp=" .. one_line(r.amp_id)
  out[#out + 1] = "label=" .. one_line(r.amp_label)
  out[#out + 1] = "run=" .. one_line(r.run)
  out[#out + 1] = "why=" .. one_line(r.why)
  out[#out + 1] = "status=" .. (r.status == "weak" and "weak" or "done")
  out[#out + 1] = "srate=" .. num(r.srate)
  out[#out + 1] = "change=" .. num(r.change_s)
  out[#out + 1] = "match=" .. (r.match and num(r.match) or "")
  out[#out + 1] = "range=" .. one_line(r.range)
  out[#out + 1] = "notes=" .. table.concat(notes, " | ")
  out[#out + 1] = "fixed=" .. fix_text(r.fixed)
  out[#out + 1] = "rot=" .. num(r.rot)
  out[#out + 1] = "rot_touched=" .. (r.rot_touched and 1 or 0)
  out[#out + 1] = "level=" .. (r.level_db and num(r.level_db) or "")
  out[#out + 1] = "chain=" .. one_line(r.chain)
end

-- The record saved on a copy track: what is shared by all its amps (the master, the settings from before Phase
-- Align first touched it, the Phase Rotator as found), then one block per amp ("" = the whole track, no amps).
--   t = { master, orig, rot_added, rot_start, amps = { result rows } }
function A.encode_track(t)
  local out = { "v=2", "master=" .. one_line(t.master), "orig=" .. fix_text(t.orig),
    "rot_added=" .. (t.rot_added and 1 or 0), "rot_start=" .. rot_start_text(t.rot_start) }
  for _, r in ipairs(t.amps) do amp_lines(out, r) end
  return table.concat(out, "\n")
end

local function amp_from(kv)
  local fixed = fix_parse(kv.fixed)
  if not fixed then return nil end
  local r = {
    amp_id = kv.amp or "", amp_label = (kv.label or "") ~= "" and kv.label or nil,
    run = kv.run, why = kv.why, status = kv.status == "weak" and "weak" or "done",
    srate = tonumber(kv.srate) or 48000, change_s = tonumber(kv.change) or 0, match = tonumber(kv.match),
    range = (kv.range or "") ~= "" and kv.range or nil, notes = {}, fixed = fixed,
    rot = tonumber(kv.rot) or 0, rot_touched = kv.rot_touched == "1", level_db = tonumber(kv.level),
    chain = (kv.chain or "") ~= "" and kv.chain or nil,
  }
  for n in (kv.notes or ""):gmatch("[^|]+") do
    n = n:match("^%s*(.-)%s*$")
    if n ~= "" then r.notes[#r.notes + 1] = n end
  end
  return r
end

-- Back to the track table, or nil when the text isn't a usable record. Also reads 0.5/0.6 records (v=1: one result
-- for the whole track).
function A.decode_track(txt)
  local shared, blocks, cur = {}, {}, nil
  for line in (txt or ""):gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k == "amp" then
      cur = { amp = v }
      blocks[#blocks + 1] = cur
    elseif k then
      (cur or shared)[k] = v
    end
  end
  if shared.v == "1" then
    shared.amp = ""
    blocks = { shared }
  elseif shared.v ~= "2" then
    return nil
  end
  local orig = fix_parse(shared.orig)
  if not orig or (shared.master or "") == "" then return nil end
  local t = { master = shared.master, orig = orig, rot_added = shared.rot_added == "1", amps = {} }
  local v, on = (shared.rot_start or ""):match("^([^,]+),([01])$")
  if v then t.rot_start = { v = tonumber(v), on = on == "1" } end
  for _, kv in ipairs(blocks) do
    local r = amp_from(kv)
    if r then t.amps[#t.amps + 1] = r end
  end
  return t
end

-- One result row per amp, each with the shared fields filled in. order: the amp ids in list order (for Level match).
function A.track_rows(t, order)
  local rows = {}
  for _, r in ipairs(t.amps) do
    r.ref_guid, r.orig, r.rot_added, r.rot_start = t.master, t.orig, t.rot_added, t.rot_start
    r.flipped = (r.fixed.phase ~= 0) ~= (t.orig.phase ~= 0)
    rows[#rows + 1] = r
  end
  A.level_gains(rows, order)
  return rows
end

-- Put row r into track table t (nil = none yet). A new master starts a new table. Results for amps and for the
-- whole track don't mix: the newer kind replaces the other.
function A.track_put(t, r)
  if not t or t.master ~= r.ref_guid then t = { amps = {} } end
  t.master, t.orig, t.rot_added, t.rot_start = r.ref_guid, r.orig, r.rot_added, r.rot_start
  local id = r.amp_id or ""
  local amps = {}
  for _, a in ipairs(t.amps) do
    local same_kind = (a.amp_id == "") == (id == "")
    if same_kind and a.amp_id ~= id then amps[#amps + 1] = a end
  end
  amps[#amps + 1] = r
  t.amps = amps
  return t
end

return A
