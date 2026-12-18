// The page side of AAC playback. Evaluates to a function that gets the native
// transcoder (AACSupport.mm) and wraps Media Source Extensions: an AAC
// SourceBuffer is really a FLAC one, and what the page appends is converted on
// the way in. Runs before the page's scripts; leaves nothing on `window`.
#ifndef KEYSTONE_AAC_SHIM_H
#define KEYSTONE_AAC_SHIM_H

inline constexpr char kAACShim[] = R"JS(
(function (create, append, reset) {
  'use strict';
  const MS = self.MediaSource, SB = self.SourceBuffer;
  if (!MS || !SB) return;
  // A CEF build with its own AAC decoder needs none of this.
  if (MS.isTypeSupported('audio/mp4; codecs="mp4a.40.2"')) return;

  // The page can replace any of these later, so keep the originals.
  const apply = Reflect.apply, define = Object.defineProperty;
  const isView = ArrayBuffer.isView, Buffer = ArrayBuffer, Bytes = Uint8Array;
  const updating = Object.getOwnPropertyDescriptor(SB.prototype, 'updating').get;
  const matches = RegExp.prototype.test, replace = String.prototype.replace;
  const transcoders = new WeakMap(), lookUp = WeakMap.prototype.get;
  const remember = WeakMap.prototype.set, forget = WeakMap.prototype.delete;

  // AAC-LC, HE-AAC and HE-AAC v2, as the only codec of an MP4 audio type.
  const aacType = /^\s*audio\/mp4\s*;(.*;)?\s*codecs\s*=\s*("\s*mp4a\.40\.(0?2|0?5|29)\s*"|mp4a\.40\.(0?2|0?5|29)\s*(;|$))/i;
  const aacCodec = /mp4a\.40\.\d+/i;
  /** The FLAC version of an AAC type, or null for any other type. */
  const flacType = type => typeof type === 'string' && apply(matches, aacType, [type])
    ? apply(replace, type, [aacCodec, 'flac']) : null;

  // A Proxy, so the functions still look native to the page.
  const wrap = (owner, name, handler) => {
    const property = Object.getOwnPropertyDescriptor(owner, name);
    if (!property || typeof property.value !== 'function') return;
    property.value = new Proxy(property.value, { apply: handler });
    define(owner, name, property);
  };

  wrap(MS, 'isTypeSupported', (native, self, args) => {
    const type = flacType(args[0]);
    return apply(native, self, type ? [type] : args);
  });

  wrap(MS.prototype, 'addSourceBuffer', (native, self, args) => {
    const type = flacType(args[0]);
    const buffer = apply(native, self, type ? [type] : args);
    if (type) apply(remember, transcoders, [buffer, { native: create(), refused: null }]);
    return buffer;
  });

  wrap(SB.prototype, 'changeType', (native, self, args) => {
    const type = flacType(args[0]);
    const result = apply(native, self, type ? [type] : args);
    if (type) apply(remember, transcoders, [self, { native: create(), refused: null }]);
    else apply(forget, transcoders, [self]);
    return result;
  });

  const same = (a, b) => {
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
    return true;
  };

  wrap(SB.prototype, 'appendBuffer', (native, self, args) => {
    const state = apply(lookUp, transcoders, [self]);
    const data = args[0];
    const view = isView(data);
    // Not ours, not bytes, or not now: the browser's own function answers.
    if (!state || !(view || data instanceof Buffer) || apply(updating, self, [])) return apply(native, self, args);
    const input = view ? new Bytes(data.buffer, data.byteOffset, data.byteLength) : new Bytes(data);
    let output;
    if (state.refused && same(state.refused.input, input)) {
      output = state.refused.output;  // the same bytes again, after a full buffer
    } else {
      output = append(state.native, input.buffer, input.byteOffset, input.byteLength);
      // Not convertible. The AAC itself makes the FLAC buffer report a decode error.
      if (!output) return apply(native, self, args);
    }
    state.refused = null;
    try {
      // Possibly empty, when a segment is still incomplete: the page still gets its events.
      return apply(native, self, [output]);
    } catch (error) {
      state.refused = { input: new Bytes(input), output };
      throw error;
    }
  });

  wrap(SB.prototype, 'abort', (native, self, args) => {
    const result = apply(native, self, args);
    const state = apply(lookUp, transcoders, [self]);
    if (state) {
      reset(state.native);
      state.refused = null;
    }
    return result;
  });

  // Workers have no transcoder, so keep players on the main thread.
  if ('canConstructInDedicatedWorker' in MS) {
    define(MS, 'canConstructInDedicatedWorker', { get: () => false, enumerable: true, configurable: true });
  }

  if (self.MediaCapabilities) {
    wrap(self.MediaCapabilities.prototype, 'decodingInfo', (native, self, args) => {
      const config = args[0];
      const type = config && config.type === 'media-source' && config.audio && flacType(config.audio.contentType);
      return apply(native, self, type
        ? [{ ...config, audio: { ...config.audio, contentType: type } }] : args);
    });
  }
})
)JS";

#endif
