-- Phase Align: how far, and with which polarity, one signal is shifted against another.
-- Cross-correlation averaged over windows (FFT), peak found within ±max_lag, refined to a fraction of a sample.
-- Plain Lua, no REAPER calls: unit-tested outside REAPER.

local FFT = require("fft")

local X = {}

X.defaults = {
  max_lag_ms = 50,   -- search range either way
  beta = 0.5,        -- partial spectral whitening for finding the peak (0 = plain correlation, 1 = PHAT)
  gate_db = -60,     -- windows quieter than this (RMS, dBFS) are skipped
  rel_gate_db = -30, -- ... and windows this much quieter than the loudest one
}

local function opt(opts, k)
  if opts and opts[k] ~= nil then return opts[k] end
  return X.defaults[k]
end

-- ref, sig: arrays of mono samples (1-based) that start at the same moment; srate in Hz.
-- Returns a table:
--   lag        samples, fractional: positive = sig is later than ref
--   lag_ms     the same in milliseconds
--   polarity   1, or -1 when sig is upside down against ref
--   match      0..1: how alike the two are once lined up (normalised correlation at the peak)
--   confidence 0..1: 1 - (next-highest peak / highest peak)
--   windows    how many windows had signal
-- or nil and a reason: "too_short", "silent".
function X.measure(ref, sig, srate, opts)
  local len = math.min(#ref, #sig)
  local L = math.floor(opt(opts, "max_lag_ms") * srate / 1000 + 0.5)
  local N = 16384
  while N < 4 * L do N = N * 2 end
  local W = N - 2 * L -- ref samples per window; sig gets L more on either side so every lag sees full overlap

  local starts = {}
  local p = L + 1
  while p - L + N - 1 <= len do
    starts[#starts + 1] = p
    p = p + W
  end
  if #starts == 0 then return nil, "too_short" end

  local level, loudest = {}, 0
  for i, s in ipairs(starts) do
    local ex, ey = 0, 0
    for t = s, s + W - 1 do
      local a, b = ref[t], sig[t]
      ex = ex + a * a
      ey = ey + b * b
    end
    local r = math.sqrt(math.min(ex, ey) / W)
    level[i] = r
    if r > loudest then loudest = r end
  end
  local abs_gate = 10 ^ (opt(opts, "gate_db") / 20)
  if loudest < abs_gate then return nil, "silent" end
  local gate = math.max(abs_gate, loudest * 10 ^ (opt(opts, "rel_gate_db") / 20))

  local Sre, Sim, re, im = {}, {}, {}, {}
  for k = 1, N do Sre[k], Sim[k] = 0, 0 end
  local sumEx, sumEy, used = 0, 0, 0
  for i, s in ipairs(starts) do
    if level[i] >= gate then
      used = used + 1
      local base = s - L - 1 -- sig index for buffer slot b is base + b
      local mx, my = 0, 0
      for t = s, s + W - 1 do mx = mx + ref[t] end
      for b = 1, N do my = my + sig[base + b] end
      mx, my = mx / W, my / N
      local ex, ey = 0, 0
      for b = 1, N do
        local y = sig[base + b] - my
        im[b] = y
        if b > L and b <= L + W then
          local x = ref[base + b] - mx
          re[b] = x
          ex = ex + x * x
          ey = ey + y * y
        else
          re[b] = 0
        end
      end
      sumEx, sumEy = sumEx + ex, sumEy + ey
      -- One complex FFT carries both real signals: X = ref spectrum, Y = sig spectrum. Accumulate conj(X)*Y.
      FFT.fft(re, im, N)
      for k = 0, N - 1 do
        local a, b = re[k + 1], im[k + 1]
        local j = (N - k) % N + 1
        local c, d = re[j], im[j]
        local xr, xi = (a + c) * 0.5, (b - d) * 0.5
        local yr, yi = (b + d) * 0.5, (c - a) * 0.5
        Sre[k + 1] = Sre[k + 1] + xr * yr + xi * yi
        Sim[k + 1] = Sim[k + 1] + xr * yi - xi * yr
      end
    end
  end

  -- Plain correlation (for polarity, match and the fine position) and a partly whitened one (for picking the
  -- peak: whitening narrows it and keeps strong low notes from making neighbouring periods look as good).
  local pr, pi, wr, wi = {}, {}, {}, {}
  local beta = opt(opts, "beta")
  local maxmag = 0
  for k = 1, N do
    local m = math.sqrt(Sre[k] * Sre[k] + Sim[k] * Sim[k])
    if m > maxmag then maxmag = m end
  end
  local eps = maxmag * 1e-9 + 1e-30
  for k = 1, N do
    pr[k], pi[k] = Sre[k], Sim[k]
    local w = (math.sqrt(Sre[k] * Sre[k] + Sim[k] * Sim[k]) + eps) ^ (-beta)
    wr[k], wi[k] = Sre[k] * w, Sim[k] * w
  end
  FFT.fft(pr, pi, N, true)
  FFT.fft(wr, wi, N, true)
  local function at(arr, lag) return arr[lag % N + 1] end

  local best, bl = -1, 0
  for lag = -L, L do
    local v = math.abs(at(wr, lag))
    if v > best or (v == best and math.abs(lag) < math.abs(bl)) then best, bl = v, lag end
  end
  local excl = math.max(3, math.floor(0.0005 * srate + 0.5))
  local second = 0
  for lag = -L + 1, L - 1 do
    if math.abs(lag - bl) > excl then
      local v = math.abs(at(wr, lag))
      if v > second and v >= math.abs(at(wr, lag - 1)) and v >= math.abs(at(wr, lag + 1)) then second = v end
    end
  end
  local confidence = best > 0 and (1 - second / best) or 0

  local pk, pv = bl, math.abs(at(pr, bl))
  for d = -2, 2 do
    local lag = bl + d
    if lag > -L and lag < L and math.abs(at(pr, lag)) > pv then pk, pv = lag, math.abs(at(pr, lag)) end
  end
  local sgn = at(pr, pk) >= 0 and 1 or -1
  local y0, y1, y2 = sgn * at(pr, pk - 1), sgn * at(pr, pk), sgn * at(pr, pk + 1)
  local den = y0 - 2 * y1 + y2
  local delta = 0
  if den < 0 then delta = math.max(-0.5, math.min(0.5, 0.5 * (y0 - y2) / den)) end
  local lag = pk + delta
  local norm = math.sqrt(sumEx * sumEy)
  local match = norm > 0 and math.min(1, math.abs(at(pr, pk)) / N / norm) or 0
  if math.abs(pk) >= L - 1 then confidence = 0 end -- the peak sits at the edge of the range: not a real answer

  return {
    lag = lag,
    lag_ms = lag * 1000 / srate,
    polarity = sgn,
    match = match,
    confidence = confidence,
    windows = used,
  }
end

return X
