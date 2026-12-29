#ifndef VOX_COMPUTE_H
#define VOX_COMPUTE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// All input pointers are borrowed just for the call. No data is retained or modified.
typedef struct { uint32_t index; uint32_t tone; } VSTone;
typedef struct { uint32_t width, height, left, top, right, bottom; } VSRegion;
int64_t vs_changed(const uint8_t *a, size_t a_len, const uint8_t *b, size_t b_len,
                   VSRegion region, uint8_t tolerance);
int64_t vs_locate(const uint8_t *current, size_t count, uint32_t width, uint32_t height,
                  const VSTone *pattern, size_t n, uint32_t span_x, uint32_t span_y, uint32_t gate);
size_t vs_boxes(const uint8_t *image, size_t count, uint32_t width, uint32_t height,
                VSRegion *output, size_t capacity);
// width bytes per feature vector. Exactly rows distances must fit.
size_t vs_row_distances(const uint8_t *input, size_t count, const uint8_t *row, size_t width,
                        uint32_t *out, size_t rows);
uint32_t vs_abi(void);
#ifdef __cplusplus
}
#endif
#endif
