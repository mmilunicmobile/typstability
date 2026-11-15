#ifndef TYPSTABILITY_ENGINE_H
#define TYPSTABILITY_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Returns an owned JSON response. Pass it to ta_free after decoding it.
char *ta_call(const char *operation, const char *request);
void ta_free(char *response);

typedef struct TAPreview {
    // Top-down rows of tightly packed, premultiplied RGBA pixels.
    // Null on compile errors or when pixels_per_point is zero.
    const uint8_t *pixels;
    size_t length;
    uint32_t width;
    uint32_t height;
    // UTF-8 JSON containing diagnostics or an engine error.
    const char *metadata;
} TAPreview;

// The result owns both buffers. Call ta_preview_free after the last pixel use.
TAPreview *ta_preview(const char *request, double pixels_per_point);
void ta_preview_free(TAPreview *response);

#ifdef __cplusplus
}
#endif

#endif
