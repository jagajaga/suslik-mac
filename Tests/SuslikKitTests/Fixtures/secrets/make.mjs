// Golden vector for the Mac app's Secrets signing (golden.json): a FAKE key, fixed, checked with the gateway's own
// verifySignature and keyId (jagajaga/suslik suslik/src/secrets.js).
//   GATEWAY=<jagajaga/suslik checkout>/suslik node make.mjs '<payload>' [<signature made by the Mac app's code>]
// The Mac's signature: SUSLIK_GOLDEN_SIG=/tmp/sig swift test --filter spkiAndKeyIdAreTheGateways
import crypto from 'node:crypto';
const { verifySignature, keyId } = await import(`${process.env.GATEWAY}/src/secrets.js`);
const d = crypto.createHash('sha256').update('suslik secrets golden vector (test only)').digest();
const ecdh = crypto.createECDH('prime256v1'); ecdh.setPrivateKey(d);
const point = ecdh.getPublicKey();             // 65 bytes, 04 || x || y
const header = Buffer.from('3059301306072a8648ce3d020106082a8648ce3d030107034200', 'hex');
const spki = Buffer.concat([header, point]);
const b64u = (b) => b.toString('base64url');
const priv = crypto.createPrivateKey({ key: { kty: 'EC', crv: 'P-256', d: b64u(d), x: b64u(point.subarray(1, 33)), y: b64u(point.subarray(33)) }, format: 'jwk' });
const pubFromPriv = crypto.createPublicKey(priv).export({ format: 'der', type: 'spki' });
if (!pubFromPriv.equals(spki)) throw new Error('header + point is not the SPKI node makes');
const payload = process.argv[2];
const sig = crypto.sign('sha256', Buffer.from(payload, 'utf8'), { key: priv, dsaEncoding: 'der' }).toString('base64');
const swiftSig = process.argv[3];
console.log(JSON.stringify({
  privateKeyHex: d.toString('hex'), x963Hex: point.toString('hex'), spki: spki.toString('base64'), keyId: keyId(spki.toString('base64')),
  payload, nodeSig: sig, nodeSigVerifies: verifySignature(payload, spki.toString('base64'), sig),
  ...(swiftSig ? { swiftSig, swiftSigVerifies: verifySignature(payload, spki.toString('base64'), swiftSig),
                   swiftSigOtherPayloadVerifies: verifySignature(payload.replace('1234', '1235'), spki.toString('base64'), swiftSig) } : {}),
}, null, 1));
