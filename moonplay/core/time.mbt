///|
/// Compute from the cumulative frame count, never from rounded chunk durations.
/// Splitting before multiplication keeps the intermediate within Int64 for
/// all positive Int sample rates. Saturate on overflow as in GroupRuntime.
pub fn timeline_offset_us(frames : Int64, sample_rate : Int32) -> Int64 {
  if sample_rate <= 0 {
    return 0L
  }
  let rate = sample_rate.to_int64()
  let seconds = frames / rate
  let fraction = frames % rate * 1000000L / rate
  let upper = 9223372036854775807L
  let lower = -9223372036854775808L
  if seconds > upper / 1000000L ||
    (seconds == upper / 1000000L && fraction > upper % 1000000L) {
    return upper
  }
  if seconds < lower / 1000000L ||
    (seconds == lower / 1000000L && fraction < lower % 1000000L) {
    return lower
  }
  seconds * 1000000L + fraction
}
