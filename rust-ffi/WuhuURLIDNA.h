#ifndef WUHU_URL_IDNA_H
#define WUHU_URL_IDNA_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
/* UTS #46 Unicode 16, non-transitional. In ToASCII, DNS lengths and hyphen positions are checked.
   Input and output must not overlap. Returns the output length, or 0 on error; no NUL is written. */
size_t wuhu_idna(bool to_ascii, const uint8_t *input, size_t input_len, uint8_t *output, size_t capacity);

#endif
