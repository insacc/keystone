#pragma once

inline constexpr char kPasskeyShim[] = R"JS(
(function (native, cancel) {
  'use strict';
  const container = self.navigator?.credentials;
  if (!container) return;
  const prototype = Object.getPrototypeOf(container);
  const define = Object.defineProperty, describe = Object.getOwnPropertyDescriptor;
  const create = Object.create, link = Object.setPrototypeOf, apply = Reflect.apply;
  const Failure = DOMException, Async = Promise, stringify = JSON.stringify, parse = JSON.parse;
  const origin = self.origin, policy = document.featurePolicy, allows = policy?.allowsFeature.bind(policy);
  const crossOrigin = Array.prototype.some.call(self.location.ancestorOrigins, ancestor => ancestor !== origin);
  const activation = self.navigator.userActivation;
  const isActive = describe(Object.getPrototypeOf(activation), 'isActive').get.bind(activation);
  const Bytes = Uint8Array, isView = ArrayBuffer.isView;
  const bufferLength = describe(ArrayBuffer.prototype, 'byteLength').get;
  const encodeBytes = Bytes.prototype.toBase64, decodeBytes = Bytes.fromBase64;
  const encode = value => {
    const view = isView(value);
    const buffer = view ? value.buffer : value;
    // Brand-check across realms before Uint8Array can coerce non-buffer inputs.
    const length = apply(bufferLength, buffer, []);
    const bytes = view ? new Bytes(buffer, value.byteOffset, value.byteLength) : new Bytes(buffer, 0, length);
    return apply(encodeBytes, bytes, [{alphabet: 'base64url', omitPadding: true}]);
  };
  const decode = text => text == null ? null : decodeBytes(text, {alphabet: 'base64url'}).buffer;
  const data = new WeakMap(), read = data.get.bind(data), store = data.set.bind(data);
  const illegal = () => { throw new TypeError('Illegal constructor'); };
  const descriptors = (items, convert) => (items ?? []).map(item => ({...item, id: convert(item.id)}));
  const extensions = credential => credential.resident ? {credProps: {rk: true}} : {};

  class AuthenticatorResponse {
    constructor() { illegal(); }
    get clientDataJSON() { return read(this).clientDataJSON; }
  }
  class AuthenticatorAssertionResponse extends AuthenticatorResponse {
    get authenticatorData() { return read(this).authenticatorData; }
    get signature() { return read(this).signature; }
    get userHandle() { return read(this).userHandle; }
  }
  class AuthenticatorAttestationResponse extends AuthenticatorResponse {
    get attestationObject() { return read(this).attestationObject; }
    getAuthenticatorData() { return read(this).authenticatorData; }
    getPublicKey() { return read(this).publicKey; }
    getPublicKeyAlgorithm() { return read(this).publicKeyAlgorithm; }
    getTransports() { return [...read(this).transports]; }
  }
  class PublicKeyCredential {
    constructor() { illegal(); }
    get id() { return read(this).id; }
    get rawId() { return read(this).rawId; }
    get type() { return 'public-key'; }
    get authenticatorAttachment() { return read(this).attachment; }
    get response() { return read(this).response; }
    getClientExtensionResults() { return extensions(read(this)); }
    toJSON() {
      const credential = read(this);
      const {id, attachment, ...response} = credential.wire;
      if (response.transports) response.transports = [...response.transports];
      return {id, rawId: id, type: 'public-key', authenticatorAttachment: attachment,
              response, clientExtensionResults: extensions(credential)};
    }
    static async isUserVerifyingPlatformAuthenticatorAvailable() {
      return (await send('availability', {})).available;
    }
    static async isConditionalMediationAvailable() { return false; }
    static async getClientCapabilities() {
      return {hybridTransport: true, userVerifyingPlatformAuthenticator: await this.isUserVerifyingPlatformAuthenticatorAvailable(),
              conditionalGet: false, conditionalCreate: false, relatedOrigins: false};
    }
    static parseRequestOptionsFromJSON(value) {
      return {...value, challenge: decode(value.challenge), allowCredentials: descriptors(value.allowCredentials, decode)};
    }
    static parseCreationOptionsFromJSON(value) {
      return {...value, challenge: decode(value.challenge), user: {...value.user, id: decode(value.user.id)},
              excludeCredentials: descriptors(value.excludeCredentials, decode)};
    }
  }
  for (const type of [PublicKeyCredential, AuthenticatorResponse, AuthenticatorAssertionResponse, AuthenticatorAttestationResponse]) {
    define(self, type.name, {value: type, writable: true, configurable: true});
    define(type.prototype, Symbol.toStringTag, {value: type.name, configurable: true});
  }

  let linked = false;
  function credential(wire, registration, credProps) {
    if (!linked && self.Credential) {
      link(PublicKeyCredential.prototype, self.Credential.prototype);
      linked = true;
    }
    const response = create(registration ? AuthenticatorAttestationResponse.prototype : AuthenticatorAssertionResponse.prototype);
    store(response, {clientDataJSON: decode(wire.clientDataJSON), authenticatorData: decode(wire.authenticatorData),
      signature: decode(wire.signature), userHandle: decode(wire.userHandle), attestationObject: decode(wire.attestationObject),
      publicKey: decode(wire.publicKey), publicKeyAlgorithm: wire.publicKeyAlgorithm, transports: wire.transports});
    const result = create(PublicKeyCredential.prototype);
    store(result, {wire, id: wire.id, rawId: decode(wire.id), attachment: wire.attachment, response,
      resident: registration && credProps && wire.attachment === 'platform'});
    return result;
  }

  // A dependent signal aborts even if a page listener stops propagation on the original.
  const combine = AbortSignal.any.bind(AbortSignal);
  function send(kind, payload, source) {
    return new Async((resolve, reject) => {
      const json = stringify(payload);
      const signal = source == null ? null : combine([source]);
      if (signal?.aborted) return reject(signal.reason);
      const abort = () => { cancel(id); reject(signal.reason); };
      if (kind === 'create' && crossOrigin && !isActive()) {
        throw new Failure('Cross-origin registration requires user activation', 'NotAllowedError');
      }
      const id = native(kind, json, text => {
        try {
          signal?.removeEventListener('abort', abort);
          const reply = parse(text);
          if (reply.error) reject(new Failure(reply.error.message, reply.error.name));
          else resolve(reply);
        } catch (error) { reject(error); }
      });
      signal?.addEventListener('abort', abort, {once: true});
    });
  }

  async function request(kind, options, key) {
    const signal = options.signal;
    if (signal?.aborted) throw signal.reason;
    if (options.mediation === 'conditional') throw new Failure('Conditional mediation unavailable', 'NotSupportedError');
    if (origin === 'null' || !allows?.('publickey-credentials-' + kind)) {
      throw new Failure('Passkeys not allowed here', 'NotAllowedError');
    }
    const registration = kind === 'create', selection = key.authenticatorSelection ?? {};
    const payload = {challenge: encode(key.challenge), userVerification: registration ? selection.userVerification : key.userVerification};
    if (registration) {
      payload.rp = {id: key.rp.id, name: key.rp.name};
      payload.user = {id: encode(key.user.id), name: key.user.name, displayName: key.user.displayName};
      payload.pubKeyCredParams = (key.pubKeyCredParams ?? []).map(item => item.alg);
      payload.excludeCredentials = descriptors(key.excludeCredentials, encode);
      payload.attachment = selection.authenticatorAttachment;
      payload.residentKey = selection.residentKey ?? (selection.requireResidentKey ? 'required' : undefined);
      payload.attestation = key.attestation;
    } else {
      payload.rpId = key.rpId;
      payload.allowCredentials = descriptors(key.allowCredentials, encode);
    }
    const credProps = key.extensions?.credProps;
    const reply = await send(kind, payload, signal);
    return credential(reply.credential, registration, credProps);
  }
  for (const kind of ['get', 'create']) {
    const property = describe(prototype, kind);
    property.value = new Proxy(property.value, {
      apply(original, receiver, args) {
        try {
          const key = args[0]?.publicKey;
          return key == null ? apply(original, receiver, args) : request(kind, args[0], key);
        } catch (error) { return Async.reject(error); }
      },
    });
    define(prototype, kind, property);
  }
})
)JS";
