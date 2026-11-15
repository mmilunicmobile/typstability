#ifndef TYPSTABILITY_ENGINE_H
#define TYPSTABILITY_ENGINE_H

#ifdef __cplusplus
extern "C" {
#endif

// Returns an owned JSON response. Pass it to ta_free after decoding it.
char *ta_call(const char *operation, const char *request);
void ta_free(char *response);

#ifdef __cplusplus
}
#endif

#endif
