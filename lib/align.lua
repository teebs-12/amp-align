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

-- Score of track t as a reference for clone c: 1000 per item with the same file at the same place, 1 per
-- overlapping item with the same file.
local function score(c, t)
  local s = 0
  for _, ci in ipairs(c.items) do
    for _, ti in ipairs(t.items) do s = s + shares_audio(ci, ti) end
  end
  return s
end

-- Best-scoring track among those allow(t) accepts; ties go to the nearest track above, then the nearest below.
local function best_match(tracks, c, allow)
  local best, bs = nil, 0
  for _, t in ipairs(tracks) do
    if t.index ~= c.index and allow(t) then
      local s = score(c, t)
      if s > 0 then
        local better = s > bs
        if s == bs and best then
          local da, db = c.index - t.index, c.index - best.index
          -- prefer above (positive distance), then the smaller distance
          if (da > 0) ~= (db > 0) then better = da > 0 else better = math.abs(da) < math.abs(db) end
        end
        if better then best, bs = t, s end
      end
    end
  end
  return best, bs
end

-- tracks: array of { index = 1-based track number, name = "...", items = { {file, pos, len, offs}, ... } }
-- selected: array of track numbers the user selected.
-- Returns pairs { clone = n, ref = n, why = "..." } in track order (references are always aligned before
-- the clones that use them), and a list of selected track numbers that ended up being a reference only.
function A.plan(tracks, selected)
  local by_index, sel = {}, {}
  for _, t in ipairs(tracks) do by_index[t.index] = t end
  local order = {}
  for _, n in ipairs(selected) do
    if by_index[n] and not sel[n] then
      sel[n] = true
      order[#order + 1] = n
    end
  end
  table.sort(order)

  local pairs_, refs_only = {}, {}
  for _, n in ipairs(order) do
    local c = by_index[n]
    local r, s = best_match(tracks, c, function(t) return not sel[t.index] end)
    local why
    if r then
      why = s >= 1000 and "same audio, same position" or "same audio file"
    else
      -- Several copies selected together: the topmost one with the same audio is the reference.
      r = best_match(tracks, c, function(t) return sel[t.index] and t.index < n end)
      if r then
        why = "same audio (topmost selected copy)"
      else
        local other_sel = best_match(tracks, c, function(t) return sel[t.index] end)
        if other_sel then
          refs_only[#refs_only + 1] = n -- it is the original of other selected tracks
        else
          for i = n - 1, 1, -1 do
            if by_index[i] and not sel[i] then
              r = by_index[i]
              break
            end
          end
          why = r and "track above (no shared audio found)" or nil
        end
      end
    end
    if r then pairs_[#pairs_ + 1] = { clone = n, ref = r.index, why = why } end
  end
  return pairs_, refs_only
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

return A
