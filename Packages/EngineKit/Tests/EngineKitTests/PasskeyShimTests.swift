import Foundation
import JavaScriptCore
@testable import Passkeys
import Testing

struct PasskeyShimTests {
    private func run(_ body: String, ancestors: [String] = []) throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Helper/PasskeyShim.h")
        let header = try String(contentsOf: source, encoding: .utf8)
        let start = try #require(header.range(of: "R\"JS("))
        let end = try #require(header.range(of: ")JS\""))
        let script = header[start.upperBound..<end.lowerBound]
        let context = try #require(JSContext())
        let encode: @convention(block) ([UInt8]) -> String = { Data($0).base64URL }
        let decode: @convention(block) (String) -> [UInt8] = { Array((try? Data(base64URL: $0)) ?? Data()) }
        context.setObject(encode, forKeyedSubscript: "encode" as NSString)
        context.setObject(decode, forKeyedSubscript: "decode" as NSString)
        context.evaluateScript("""
        var self = this, origin = 'https://login.example.com', outcome = 'pending';
        var document = {featurePolicy: {allowsFeature: () => true}};
        class AbortSignal {
          static any([source]) {
            const dependent = new AbortSignal();
            source.dependent = dependent;
            if (source.aborted) dependent.abort(source.reason);
            return dependent;
          }
          addEventListener(name, callback) { this.listener = callback; }
          abort(reason) {
            this.aborted = true;
            this.reason = reason;
            this.listener?.();
            this.dependent?.abort(reason);
          }
        }
        class DOMException extends Error { constructor(message, name) { super(message); this.name = name; } }
        Uint8Array.prototype.toBase64 ??= function() { return encode(Array.from(this)); };
        Uint8Array.fromBase64 ??= text => new Uint8Array(decode(text));
        let calls = [], cancelled = [], original;
        class Container {
          get(...args) { original = [this, ...args]; return 'password'; }
          create() {}
        }
        var location = {ancestorOrigins: \(ancestors)};
        let active = false;
        class UserActivation { get isActive() { return active; } }
        var navigator = {credentials: new Container(), userActivation: new UserActivation()};
        const api = navigator.credentials, challenge = new Uint8Array([251,255]);
        const bytes = buffer => Array.from(new Uint8Array(buffer)).join(',');
        const wire = {id:'AQI', attachment:'platform', clientDataJSON:'Aw', authenticatorData:'BAU'};
        function native(kind, json, callback) {
          calls.push([kind, JSON.parse(json)]);
          if (kind === 'availability') callback('{"available":true}');
          else if (!hold) callback(JSON.stringify({credential:wire}));
          return 42;
        }
        let hold = false;
        (\(script))(native, id => cancelled.push(id));
        self.Credential = class Credential {};
        (async () => { \(body) })().then(result => outcome = String(result), error => outcome = String(error));
        """)
        #expect(context.exception == nil)
        let result = context.evaluateScript("outcome")?.toString()
        #expect(result == "true")
    }

    @Test func assertion() throws {
        try run("""
        wire.signature = 'Bg'; wire.userHandle = 'Bw';
        const value = await api.get({publicKey:{challenge}}), response = value.response, json = value.toJSON();
        return calls[0][0] === 'get' && calls[0][1].challenge === '-_8' && value instanceof PublicKeyCredential &&
          value instanceof Credential && bytes(value.rawId) === '1,2' && response instanceof AuthenticatorAssertionResponse &&
          response instanceof AuthenticatorResponse && bytes(response.clientDataJSON) === '3' && bytes(response.signature) === '6' &&
          bytes(response.authenticatorData) === '4,5' && bytes(response.userHandle) === '7' && json.id === wire.id &&
          json.rawId === wire.id && json.type === 'public-key' && json.authenticatorAttachment === 'platform' &&
          JSON.stringify(json.response) === JSON.stringify({clientDataJSON:'Aw',authenticatorData:'BAU',signature:'Bg',userHandle:'Bw'});
        """)
    }

    @Test func registration() throws {
        try run("""
        Object.assign(wire, {publicKey:'CAk', publicKeyAlgorithm:-7, transports:['hybrid','internal'], attestationObject:'Cg'});
        const value = await api.create({publicKey:{challenge,rp:{name:'test'},user:{id:challenge,name:'user',displayName:'User'},
          pubKeyCredParams:[{alg:-7}],extensions:{credProps:true}}});
        const response = value.response;
        return calls[0][0] === 'create' && calls[0][1].user.id === '-_8' && calls[0][1].pubKeyCredParams[0] === -7 &&
          response instanceof AuthenticatorAttestationResponse && bytes(response.getPublicKey()) === '8,9' &&
          response.getPublicKeyAlgorithm() === -7 && bytes(response.getAuthenticatorData()) === '4,5' &&
          response.getTransports().join() === 'hybrid,internal' && value.getClientExtensionResults().credProps.rk;
        """)
    }

    @Test func crossOriginRegistrationRequiresActivation() throws {
        try run("""
        const publicKey = {challenge,rp:{name:'test'},user:{id:challenge,name:'user',displayName:'User'}};
        Object.defineProperty(navigator.userActivation, 'isActive', {value:true});
        const denied = await api.create({publicKey}).catch(error => error);
        if (denied.name !== 'NotAllowedError' || calls.length) return false;
        await api.get({publicKey:{challenge}});
        active = true;
        await api.create({publicKey});
        return calls.map(call => call[0]).join() === 'get,create';
        """, ancestors: ["https://login.example.com", "https://other.example.com"])
    }

    @Test func requiredBufferSources() throws {
        try run("""
        const registration = {challenge,rp:{name:'test'},user:{id:challenge,name:'user',displayName:'User'}};
        for (const invalid of [undefined, null, 4, 'abc', [1], {}, Object.create(ArrayBuffer.prototype)]) {
          const requests = [
            api.get({publicKey:{challenge:invalid}}),
            api.create({publicKey:{...registration,challenge:invalid}}),
            api.create({publicKey:{...registration,user:{...registration.user,id:invalid}}}),
            api.get({publicKey:{challenge,allowCredentials:[{id:invalid}]}}),
            api.create({publicKey:{...registration,excludeCredentials:[{id:invalid}]}})
          ];
          const results = await Promise.allSettled(requests);
          if (!results.every(result => result.reason instanceof TypeError) || calls.length) return false;
        }
        await api.get({publicKey:{challenge:challenge.buffer,allowCredentials:[{id:new DataView(challenge.buffer,1)}]}});
        return calls[0][1].challenge === '-_8' && calls[0][1].allowCredentials[0].id === '_w';
        """)
    }

    @Test func conditional() throws {
        try run("""
        try { await api.get({mediation:'conditional',publicKey:{challenge}}); }
        catch (error) { return error.name === 'NotSupportedError' && !calls.length; }
        """)
    }

    @Test func abort() throws {
        try run("""
        hold = true;
        const signal = new AbortSignal();
        const promise = api.get({publicKey:{challenge},signal});
        signal.abort({});
        const reason = await promise.catch(error => error);
        const early = await api.get({publicKey:{challenge},signal}).catch(error => error);
        return early === signal.reason && reason === signal.reason && calls.length === 1 && cancelled.join() === '42';
        """)
    }

    @Test func passwordPassthrough() throws {
        try run("""
        const options = {password:true}, extra = {};
        return api.get(options,extra) === 'password' && original[0] === api && original[1] === options &&
          original[2] === extra && original.length === 3 && !calls.length;
        """)
    }
}
