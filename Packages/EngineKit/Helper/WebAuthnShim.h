// Fallback for builds without the browser passkey entitlement. Keystone's browsers are Alloy style,
// so Chromium never shows its authenticator dialog, and the ad-hoc-signed app
// has no Touch ID authenticator: a passkey or security-key request would stay
// pending until the site's own timeout, leaving 2FA screens on their spinner.
// KSEngine disables the Blink `WebAuth` feature, which hides PublicKeyCredential,
// but in CEF 158 Blink still starts a request for `{publicKey}` options. This
// makes such requests fail at once, the way a cancelled prompt does, so sites
// fall back to codes or passwords. Password and federated requests are untouched.
// Runs before the page's scripts; leaves nothing on `window`.
#ifndef KEYSTONE_WEBAUTHN_SHIM_H
#define KEYSTONE_WEBAUTHN_SHIM_H

inline constexpr char kWebAuthnShim[] = R"JS(
(function () {
  'use strict';
  // Reach the prototype through navigator.credentials: the CredentialsContainer
  // global is [SecureContext], and Blink only installs it after OnContextCreated,
  // so `self.CredentialsContainer` is still undefined here. The instance already
  // has the same prototype object the global later exposes.
  const credentials = self.navigator && navigator.credentials;
  const prototype = credentials ? Object.getPrototypeOf(credentials) : null;
  if (!prototype) return;

  // The page can replace any of these later, so keep the originals.
  const apply = Reflect.apply, define = Object.defineProperty;
  const describe = Object.getOwnPropertyDescriptor;
  const reject = Promise.reject.bind(Promise), Failure = DOMException;
  const abortedGetter = self.AbortSignal ? describe(AbortSignal.prototype, 'aborted').get : null;

  /** Whether the request is a WebAuthn one the native code would leave pending. */
  const isPublicKeyRequest = options => {
    if (options === null || (typeof options !== 'object' && typeof options !== 'function')) return false;
    if (options.publicKey == null) return false;
    // An already aborted signal fails at once natively, with the page's own reason.
    const signal = options.signal;
    return !(signal != null && abortedGetter && apply(abortedGetter, signal, []));
  };

  // A Proxy, so the functions still look native to the page.
  const wrap = name => {
    const property = describe(prototype, name);
    if (!property || typeof property.value !== 'function') return;
    property.value = new Proxy(property.value, {
      apply(native, container, args) {
        let publicKey;
        try {
          publicKey = isPublicKeyRequest(args[0]);
        } catch (error) {
          return reject(error);
        }
        if (!publicKey) return apply(native, container, args);
        return reject(new Failure('The operation either timed out or was not allowed.', 'NotAllowedError'));
      },
    });
    define(prototype, name, property);
  };

  wrap('get');
  wrap('create');
})();
)JS";

#endif  // KEYSTONE_WEBAUTHN_SHIM_H
