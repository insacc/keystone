#ifndef ADBLOCK_FFI_H
#define ADBLOCK_FFI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// An adblock-rust engine. Thread-safe: `ab_engine_check` may be called from many threads.
typedef struct ABEngine ABEngine;

/// Compiles filter rules (Adblock Plus / uBlock syntax, newline separated). Never returns NULL.
ABEngine *ab_engine_new(const char *rules);
/// Restores an engine from `ab_engine_serialize` output; NULL if the data is invalid.
ABEngine *ab_engine_deserialize(const uint8_t *data, size_t length);
void ab_engine_free(ABEngine *engine);

/// Serialized engine (cache it to skip parsing next launch). Free with `ab_bytes_free`.
uint8_t *ab_engine_serialize(const ABEngine *engine, size_t *length);
void ab_bytes_free(uint8_t *data, size_t length);

/// Number of network filters loaded (for diagnostics).
size_t ab_engine_filter_count(const ABEngine *engine);

/// True when the request should be blocked. `request_type` uses adblock-rust's
/// names ("script", "image", "stylesheet", "xmlhttprequest", "sub_frame", "document", ...).
bool ab_engine_check(const ABEngine *engine, const char *url, const char *source_url, const char *request_type);

/// Cosmetic filters for a page as JSON:
/// {"hide": [selectors], "exceptions": [selectors], "generichide": bool}. Free with `ab_string_free`.
char *ab_engine_cosmetic(const ABEngine *engine, const char *url);
/// Generic hide selectors matching the page's classes and ids (JSON string arrays).
/// `exceptions_json` is the "exceptions" array from `ab_engine_cosmetic`. Returns a JSON array.
char *ab_engine_hidden_selectors(const ABEngine *engine, const char *classes_json, const char *ids_json,
                                 const char *exceptions_json);
void ab_string_free(char *string);

#ifdef __cplusplus
}
#endif

#endif
