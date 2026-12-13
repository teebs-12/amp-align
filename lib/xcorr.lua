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
--   spectrum   the averaged cross-spectrum (for X.analytic)
-- or nil and a reason: "too_short", "silent".
function X.measure(ref, sig, srate, opts)
  local spec, why = X.cross_spectrum(ref, sig, srate, opts)
  if not spec then return nil, why end
  local m = X.from_spectrum(spec, srate, opts)
  m.spectrum = spec
  return m
end

-- The averaged cross-spectrum conj(REF) * SIG over windows with signal, and what is needed to normalise it.
function X.cross_spectrum(ref, sig, srate, opts)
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
  return { re = Sre, im = Sim, N = N, L = L, norm = math.sqrt(sumEx * sumEy), windows = used }
end

function X.from_spectrum(spec, srate, opts)
  local Sre, Sim, N, L, used = spec.re, spec.im, spec.N, spec.L, spec.windows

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
  local norm = spec.norm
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

-- ---------------------------------------------------------------------------------------------------------------
-- Phase rotation (the same phase shift at every frequency, as REAPER's Phase Rotator does)

-- Analytic cross-correlation c(l) = sum ref[n] * sig_a[n + l] with sig_a = sig + i * Hilbert(sig), for
-- l = -K..K, normalised so that the real part is the match figure. With sig's phase rotated by phi and sig
-- played l samples earlier, the two tracks correlate as Re(e^(i*phi) * c(l)).
function X.analytic(spec, max_lag)
  local N = spec.N
  local K = math.min(spec.L, max_lag or spec.L)
  local re, im = {}, {}
  local half = N // 2
  for k = 1, N do
    local f = k - 1
    local g = (f == 0 or f == half) and 1 or (f < half and 2 or 0)
    re[k], im[k] = spec.re[k] * g, spec.im[k] * g
  end
  FFT.fft(re, im, N, true)
  local s = 1 / (N * (spec.norm > 0 and spec.norm or 1))
  local cre, cim = {}, {}
  for l = -K, K do
    local idx = l % N + 1
    cre[l + K + 1], cim[l + K + 1] = re[idx] * s, im[idx] * s
  end
  return { re = cre, im = cim, K = K }
end

local function catmull(p0, p1, p2, p3, t)
  return p1 + 0.5 * t * (p2 - p0 + t * (2 * p0 - 5 * p1 + 4 * p2 - p3 + t * (3 * (p1 - p2) + p3 - p0)))
end

-- c(l) at a fractional lag: real and imaginary parts.
function X.c_at(an, l)
  local K = an.K
  local i0 = math.floor(l)
  local t = l - i0
  local function idx(i) return math.max(-K, math.min(K, i)) + K + 1 end
  local a, b, c, d = idx(i0 - 1), idx(i0), idx(i0 + 1), idx(i0 + 2)
  return catmull(an.re[a], an.re[b], an.re[c], an.re[d], t), catmull(an.im[a], an.im[b], an.im[c], an.im[d], t)
end

-- Match (-1..1) with sig rotated by phi_deg and played l samples earlier.
function X.rotated(an, phi_deg, l)
  local cr, ci = X.c_at(an, l)
  local p = math.rad(phi_deg)
  return math.cos(p) * cr - math.sin(p) * ci
end

-- Angle of c(l) in degrees: how far sig's phase is rotated against ref at that lag.
function X.angle(an, l)
  local cr, ci = X.c_at(an, l)
  return math.deg(math.atan(ci, cr))
end

-- Lag with the strongest |c| within ±max_shift samples of `around`, refined to a fraction of a sample.
function X.envelope_peak(an, around, max_shift)
  local lo = math.max(-an.K + 1, math.floor(around - max_shift))
  local hi = math.min(an.K - 1, math.ceil(around + max_shift))
  local function mag(l)
    local cr, ci = X.c_at(an, l)
    return math.sqrt(cr * cr + ci * ci)
  end
  local bl, bv = around, -1
  for l = lo, hi do
    local v = mag(l)
    if v > bv then bl, bv = l, v end
  end
  local y0, y1, y2 = mag(bl - 1), bv, mag(bl + 1)
  local den = y0 - 2 * y1 + y2
  if den < 0 then bl = bl + math.max(-0.5, math.min(0.5, 0.5 * (y0 - y2) / den)) end
  return bl
end

-- Best whole-degree rotation (-180..179) and lag within ±max_shift samples of `around`.
-- Returns phi_deg, lag, match.
function X.best_rotation(an, around, max_shift)
  local l = X.envelope_peak(an, around, max_shift)
  local phi = math.floor(-X.angle(an, l) + 0.5)
  if phi >= 180 then phi = phi - 360 end
  if phi < -180 then phi = phi + 360 end
  return phi, l, X.rotated(an, phi, l)
end

return X
