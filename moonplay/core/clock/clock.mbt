// Copyright 2026 Contributors to the original C++ client (revision 6f5da13)
// SPDX-License-Identifier: Apache-2.0
// MoonBit port of src/time_filter.cpp and the RTT gate in src/udp_time_sync.cpp.

///|
pub(all) struct Measurement {
  offset : Int64
  rtt : Int64
  error_bound : Int64
  received : Int64
}

///|
/// Bound each timestamp before taking signed differences and summing them.
/// This still allows clocks with independent epochs, including negative ones.
pub fn valid_time(value : Int64) -> Bool {
  value >= -2305843009213693951L && value <= 2305843009213693951L
}

///|
pub fn measure(t1 : Int64, t2 : Int64, t3 : Int64, t4 : Int64) -> Measurement? {
  if !valid_time(t1) ||
    !valid_time(t2) ||
    !valid_time(t3) ||
    !valid_time(t4) ||
    t4 < t1 ||
    t3 < t2 {
    return None
  }
  let rtt = t4 - t1 - (t3 - t2)
  if rtt < 0L || rtt > 100000L {
    return None
  }
  Some({
    offset: (t2 - t1 + (t3 - t4)) / 2L,
    rtt,
    error_bound: (rtt / 2L).max(50L),
    received: t4,
  })
}

///|
pub struct RttGate {
  window : Array[Int64]
  mut index : Int32
  mut rejected : Int32
  mut best : Measurement?
}

///|
pub fn RttGate::new() -> RttGate {
  { window: [], index: 0, rejected: 0, best: None, }
}

///|
/// Re-establish the baseline after eight consecutive outliers, using the
/// cleanest sample from the run. An isolated spike never enters the filter.
pub fn RttGate::accept(self : RttGate, sample : Measurement) -> Measurement? {
  let min_rtt = self.window.fold(init=100000L, (a, b) => a.min(b))
  let mut chosen = sample
  if self.window.length() >= 3 && sample.rtt > min_rtt + 8000L {
    if self.best is Some(previous) && previous.rtt <= sample.rtt {
      chosen = previous
    }
    self.best = Some(chosen)
    self.rejected += 1
    if self.rejected < 8 {
      return None
    }
    self.window.clear()
    self.index = 0
  }
  self.rejected = 0
  self.best = None
  if self.window.length() < 16 {
    self.window.push(chosen.rtt)
  } else {
    self.window[self.index] = chosen.rtt
    self.index = (self.index + 1) % 16
  }
  Some(chosen)
}

///|
/// State is offset in microseconds and drift in microseconds per microsecond.
/// Covariance is symmetric, so only its three distinct entries are stored.
pub struct Clock {
  mut count : Int32
  mut last : Int64
  mut offset : Double
  mut drift : Double
  mut var_offset : Double
  mut var_drift : Double
  mut cross : Double
  mut use_drift : Bool
  mut steps : Int32
}

///|
pub fn Clock::new() -> Clock {
  {
    count: 0,
    last: 0L,
    offset: 0.0,
    drift: 0.0,
    var_offset: 0.0,
    var_drift: 0.0,
    cross: 0.0,
    use_drift: false,
    steps: 0,
  }
}

///|
fn Clock::anchor(self : Clock, value : Double, variance : Double) -> Unit {
  self.count = 1
  self.steps = 0
  self.offset = value
  self.var_offset = variance
  self.drift = 0.0
  self.var_drift = 0.0
  self.cross = 0.0
  self.use_drift = false
}

///|
pub fn Clock::update(self : Clock, sample : Measurement) -> Bool {
  if sample.received <= self.last {
    return false
  }
  let dt = (sample.received - self.last).to_double()
  self.last = sample.received
  let value = sample.offset.to_double()
  let stddev = sample.error_bound.to_double() * 0.5
  let variance = stddev * stddev
  if self.count == 0 {
    self.anchor(value, variance)
    return true
  }
  if self.count == 1 {
    self.count = 2
    self.drift = (value - self.offset) / dt
    self.offset = value
    self.var_drift = (self.var_offset + variance) / (dt * dt)
    self.var_offset = variance
    return true
  }
  let predicted = self.offset + self.drift * dt
  let mut p00 = self.var_offset +
    2.0 * self.cross * dt +
    self.var_drift * dt * dt
  let mut p01 = self.cross + self.var_drift * dt
  let mut p11 = self.var_drift + dt * 1.0e-22
  let residual = value - predicted
  if residual.abs() > 50000.0.max(8.0 * sample.error_bound.to_double()) {
    // Require three consecutive large residuals of the same sign before
    // treating a change as a clock step rather than a transient delay.
    self.steps = if residual > 0.0 {
      self.steps.max(0) + 1
    } else {
      self.steps.min(0) - 1
    }
    if self.steps.abs() >= 3 {
      self.anchor(value, variance)
    } else {
      self.offset = predicted
      self.var_offset = p00
      self.cross = p01
      self.var_drift = p11
    }
    return true
  }
  self.steps = 0
  if self.count < 8 {
    self.count += 1
  } else if residual.abs() > 3.0 * sample.error_bound.to_double() {
    p00 *= 4.0
    p01 *= 4.0
    p11 *= 4.0
  }
  let gain_offset = p00 / (p00 + variance)
  let gain_drift = p01 / (p00 + variance)
  self.offset = predicted + gain_offset * residual
  self.drift += gain_drift * residual
  self.var_drift = p11 - gain_drift * p01
  self.cross = p01 - gain_drift * p00
  self.var_offset = p00 - gain_offset * p00
  self.use_drift = self.drift * self.drift > 4.0 * self.var_drift
  true
}

///|
pub fn Clock::server_time(self : Clock, client_us : Int64) -> Int64 {
  let drift = if self.use_drift { self.drift } else { 0.0 }
  let offset = self.offset + drift * (client_us - self.last).to_double()
  // std::round in the original rounds half away from zero.
  let rounded = if offset < 0.0 { -(-offset).round() } else { offset.round() }
  client_us + rounded.to_int64()
}
