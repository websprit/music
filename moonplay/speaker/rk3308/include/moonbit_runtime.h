// Local include overlay for armhf only. The 2026-11-26 runtime assumes all
// ARMv6+ targets can access uint64_t at arbitrary byte offsets. AArch32 VLDR
// and LDRD can trap on the odd addresses common in the WebSocket parser and
// the 9-byte audio header. Select the runtime's memcpy helpers for this header
// only. Keep the real architecture for system headers and generated code.
#if !defined(__arm__) || defined(__aarch64__)
#error "The RK3308 alignment overlay is only intended for 32-bit ARM"
#endif
#include <string.h>
#include <moonbit.h>
#pragma push_macro("__ARM_ARCH")
#undef __ARM_ARCH
#include_next <moonbit_runtime.h>
#pragma pop_macro("__ARM_ARCH")
#if defined(SUPPORTS_UNALIGNED_ACCESS) && SUPPORTS_UNALIGNED_ACCESS
#error "Check MoonBit's unaligned memory access helpers before targeting armhf"
#endif
