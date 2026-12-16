///|
/// 44-byte RIFF header for a seekable sink. The output is always aligned
/// to complete frames and must fit the classic RIFF 32-bit length fields.
pub fn AudioFormat::wav_header(
  self : AudioFormat,
  bytes : Int64,
) -> Bytes raise WireError {
  guard self.is_pcm() && bytes >= 0L && bytes <= 4294967258L else {
    raise InvalidPcm
  }
  let stride = self.channels * (self.bit_depth / 8)
  guard bytes % stride.to_int64() == 0L else { raise InvalidPcm }
  let header = @buffer.Buffer(capacity=44)
  header.write_bytesview(b"RIFF")
  header.write_uint_le((bytes + 36L + bytes % 2L).to_uint())
  header.write_bytesview(b"WAVEfmt ")
  header.write_int_le(16)
  header.write_uint16_le(1)
  header.write_uint16_le(self.channels.to_uint16())
  header.write_int_le(self.sample_rate)
  header.write_int_le(self.sample_rate * stride)
  header.write_uint16_le(stride.to_uint16())
  header.write_uint16_le(self.bit_depth.to_uint16())
  header.write_bytesview(b"data")
  header.write_uint_le(bytes.to_uint())
  header.to_bytes()
}
