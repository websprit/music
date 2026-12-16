///|
/// Normalized 32-tap Blackman-Harris windowed-sinc rows including the final
/// interpolation endpoint. Both the server SRC and speaker ASRC use this shape.
pub fn sinc_bank(phases : Int32, cutoff : Double) -> Array[Array[Double]] {
  guard phases > 0 && phases <= 4096 && cutoff > 0.0 && cutoff <= 1.0 else {
    return []
  }
  Array::makei(phases + 1, p => {
    let row = Array::makei(32, tap => {
      let d = (tap - 15).to_double() - p.to_double() / phases.to_double()
      if d.abs() >= 16.0 {
        0.0
      } else {
        let a = @math.PI * 2.0 * (d + 16.0) / 32.0
        let window = 0.35875 -
          0.48829 * @math.cos(a) +
          0.14128 * @math.cos(2.0 * a) -
          0.01168 * @math.cos(3.0 * a)
        let x = @math.PI * d * cutoff
        if x.abs() < 1.0e-12 {
          window
        } else {
          window * @math.sin(x) / x
        }
      }
    })
    let sum = row.fold(init=0.0, (s, v) => s + v)
    for i in 0..<row.length() {
      row[i] = row[i] / sum
    }
    row
  })
}
