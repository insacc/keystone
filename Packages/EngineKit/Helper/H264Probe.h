#pragma once
#if KEYSTONE_H264_PROBE
#include "include/cef_v8.h"

int ValidateH264Fixture();
bool H264RendererSandboxed(bool renderer, bool disabled);
void PrepareH264Probe(bool sandboxRequested);
void StartH264Probe(CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context);
void CancelH264Probe(CefRefPtr<CefV8Context> context);
#endif
