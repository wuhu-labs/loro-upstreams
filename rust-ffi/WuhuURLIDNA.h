#ifndef WUHU_URL_IDNA_H
#define WUHU_URL_IDNA_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Unicode 16 UTS #46, non-transitional, preserving the original spelling when
   only ASCII case changes (matching the Swift 6.4.1 URL hook). ToASCII checks DNS
   lengths and hyphen positions; ToUnicode does not.

   Returns 0 for invalid, empty or input longer than PTRDIFF_MAX, or an empty/invalid
   result. Otherwise returns the required byte count, excluding a terminator.
   Pass NULL output to query the size. With non-NULL output, capacity at least
   the returned size copies the entire result; smaller capacity writes nothing.
   Input and output must not overlap. No NUL terminator is written. */
size_t wuhu_idna(bool to_ascii, const uint8_t *input, size_t input_len, uint8_t *output, size_t capacity);

#endif
