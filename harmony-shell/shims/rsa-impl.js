// Pure-JS RSA primitives used by the HarmonyOS crypto shims.
//
// Joplin's E2EE public-private key pair (PPK) uses RSA: RsaV2 wraps the key in
// WebCrypto's RSA-OAEP (SHA-256) API, while legacy RsaV1 goes through
// react-native-rsa-native (PKCS#1 v1.5). RNOH has neither WebCrypto subtle nor
// an RSA native module, so the operations are implemented on top of BigInt and
// SHA-256 here. Key generation itself stays native (JoplinCrypto
// rsaGenerateKeyPair), which avoids slow prime search on the JS thread.

const base64UrlToBytes = (value) => {
	const normalized = String(value).replace(/\.+$/, '').replace(/-/g, '+').replace(/_/g, '/');
	const padded = normalized + '='.repeat((4 - (normalized.length % 4)) % 4);
	return new Uint8Array(Buffer.from(padded, 'base64'));
};

const bytesToBase64Url = (bytes) => {
	return Buffer.from(bytes).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};

const bytesToBigInt = (bytes) => {
	if (!bytes || bytes.length === 0) return 0n;
	let hex = '';
	for (let i = 0; i < bytes.length; i++) hex += bytes[i].toString(16).padStart(2, '0');
	return BigInt(`0x${hex}`);
};

const bigIntToBytes = (value, length) => {
	const out = new Uint8Array(length);
	let v = value;
	for (let i = length - 1; i >= 0; i--) {
		out[i] = Number(v & 0xffn);
		v >>= 8n;
	}
	return out;
};

const bitLength = (value) => {
	return value === 0n ? 0 : value.toString(2).length;
};

const modulusLengthBytes = (n) => {
	return Math.ceil(bitLength(n) / 8);
};

const modPow = (base, exponent, modulus) => {
	if (modulus === 1n) return 0n;
	let result = 1n;
	let b = base % modulus;
	let e = exponent;
	while (e > 0n) {
		if (e & 1n) result = (result * b) % modulus;
		e >>= 1n;
		if (e > 0n) b = (b * b) % modulus;
	}
	return result;
};

// SHA-256 over a Uint8Array. OAEP and MGF1 only ever need this digest, and
// doing it in JS avoids a sync TurboModule round trip per hash block.
const sha256 = (() => {
	const k = new Uint32Array([
		0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
		0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
		0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
		0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
		0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
		0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
		0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
		0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
	]);

	return (input) => {
		const data = input instanceof Uint8Array ? input : new Uint8Array(input);
		const bitLen = data.length * 8;
		const paddedLen = (((data.length + 9) + 63) >> 6) << 6;
		const padded = new Uint8Array(paddedLen);
		padded.set(data, 0);
		padded[data.length] = 0x80;
		const hi = Math.floor(bitLen / 0x100000000);
		const lo = bitLen >>> 0;
		padded[paddedLen - 8] = (hi >>> 24) & 0xff;
		padded[paddedLen - 7] = (hi >>> 16) & 0xff;
		padded[paddedLen - 6] = (hi >>> 8) & 0xff;
		padded[paddedLen - 5] = hi & 0xff;
		padded[paddedLen - 4] = (lo >>> 24) & 0xff;
		padded[paddedLen - 3] = (lo >>> 16) & 0xff;
		padded[paddedLen - 2] = (lo >>> 8) & 0xff;
		padded[paddedLen - 1] = lo & 0xff;

		const h = new Uint32Array([
			0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
		]);
		const w = new Uint32Array(64);
		const rotr = (x, n) => (x >>> n) | (x << (32 - n));

		for (let offset = 0; offset < paddedLen; offset += 64) {
			for (let i = 0; i < 16; i++) {
				const j = offset + i * 4;
				w[i] = ((padded[j] << 24) | (padded[j + 1] << 16) | (padded[j + 2] << 8) | padded[j + 3]) >>> 0;
			}
			for (let i = 16; i < 64; i++) {
				const s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
				const s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
				w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
			}
			let [a, b, c, d, e, f, g, hh] = h;
			for (let i = 0; i < 64; i++) {
				const S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
				const ch = (e & f) ^ (~e & g);
				const temp1 = (hh + S1 + ch + k[i] + w[i]) >>> 0;
				const S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
				const maj = (a & b) ^ (a & c) ^ (b & c);
				const temp2 = (S0 + maj) >>> 0;
				hh = g;
				g = f;
				f = e;
				e = (d + temp1) >>> 0;
				d = c;
				c = b;
				b = a;
				a = (temp1 + temp2) >>> 0;
			}
			h[0] = (h[0] + a) >>> 0;
			h[1] = (h[1] + b) >>> 0;
			h[2] = (h[2] + c) >>> 0;
			h[3] = (h[3] + d) >>> 0;
			h[4] = (h[4] + e) >>> 0;
			h[5] = (h[5] + f) >>> 0;
			h[6] = (h[6] + g) >>> 0;
			h[7] = (h[7] + hh) >>> 0;
		}

		const out = new Uint8Array(32);
		for (let i = 0; i < 8; i++) {
			out[i * 4] = (h[i] >>> 24) & 0xff;
			out[i * 4 + 1] = (h[i] >>> 16) & 0xff;
			out[i * 4 + 2] = (h[i] >>> 8) & 0xff;
			out[i * 4 + 3] = h[i] & 0xff;
		}
		return out;
	};
})();

const concatBytes = (...parts) => {
	let length = 0;
	for (const part of parts) length += part.length;
	const out = new Uint8Array(length);
	let offset = 0;
	for (const part of parts) {
		out.set(part, offset);
		offset += part.length;
	}
	return out;
};

const xorBytes = (a, b) => {
	const out = new Uint8Array(a.length);
	for (let i = 0; i < a.length; i++) out[i] = a[i] ^ b[i];
	return out;
};

const mgf1 = (seed, length) => {
	const out = new Uint8Array(length);
	const block = new Uint8Array(seed.length + 4);
	block.set(seed, 0);
	let offset = 0;
	let counter = 0;
	while (offset < length) {
		block[seed.length] = (counter >>> 24) & 0xff;
		block[seed.length + 1] = (counter >>> 16) & 0xff;
		block[seed.length + 2] = (counter >>> 8) & 0xff;
		block[seed.length + 3] = counter & 0xff;
		const digest = sha256(block);
		const take = Math.min(digest.length, length - offset);
		out.set(digest.subarray(0, take), offset);
		offset += take;
		counter++;
	}
	return out;
};

const parseJwk = (jwk) => {
	const n = bytesToBigInt(base64UrlToBytes(jwk.n));
	const e = bytesToBigInt(base64UrlToBytes(jwk.e));
	const parsed = { n, e };
	if (jwk.d) parsed.d = bytesToBigInt(base64UrlToBytes(jwk.d));
	if (jwk.p) parsed.p = bytesToBigInt(base64UrlToBytes(jwk.p));
	if (jwk.q) parsed.q = bytesToBigInt(base64UrlToBytes(jwk.q));
	if (jwk.dp) parsed.dp = bytesToBigInt(base64UrlToBytes(jwk.dp));
	if (jwk.dq) parsed.dq = bytesToBigInt(base64UrlToBytes(jwk.dq));
	if (jwk.qi) parsed.qi = bytesToBigInt(base64UrlToBytes(jwk.qi));
	return parsed;
};

const privateModPow = (key, cipher) => {
	if (key.p && key.q && key.dp && key.dq && key.qi) {
		const m1 = modPow(cipher % key.p, key.dp, key.p);
		const m2 = modPow(cipher % key.q, key.dq, key.q);
		const diff = ((m1 - m2) % key.p + key.p) % key.p;
		const h = (key.qi * diff) % key.p;
		return m2 + h * key.q;
	}
	if (!key.d) throw new Error('Missing private exponent');
	return modPow(cipher, key.d, key.n);
};

const operationError = (message) => {
	const error = new Error(message || 'The operation failed for an operation-specific reason');
	error.name = 'OperationError';
	return error;
};

// RSAES-OAEP-ENCRYPT with SHA-256 and MGF1-SHA256 (RFC 8017, section 7.1.1).
const oaepEncrypt = (jwk, message, randomBytesFn) => {
	const key = parseJwk(jwk);
	const k = modulusLengthBytes(key.n);
	const hLen = 32;
	if (message.length > k - 2 * hLen - 2) throw new Error('Data too long');
	const lHash = sha256(new Uint8Array(0));
	const ps = new Uint8Array(k - message.length - 2 * hLen - 2);
	const db = concatBytes(lHash, ps, new Uint8Array([1]), message);
	const seed = randomBytesFn(hLen);
	const dbMask = mgf1(seed, k - hLen - 1);
	const maskedDB = xorBytes(db, dbMask);
	const seedMask = mgf1(maskedDB, hLen);
	const maskedSeed = xorBytes(seed, seedMask);
	const em = concatBytes(new Uint8Array([0]), maskedSeed, maskedDB);
	const m = bytesToBigInt(em);
	if (m >= key.n) throw operationError();
	return bigIntToBytes(modPow(m, key.e, key.n), k);
};

// RSAES-OAEP-DECRYPT with SHA-256 and MGF1-SHA256 (RFC 8017, section 7.1.2).
const oaepDecrypt = (jwk, ciphertext, randomBytesFn) => {
	const key = parseJwk(jwk);
	const k = modulusLengthBytes(key.n);
	const hLen = 32;
	if (ciphertext.length !== k || k < 2 * hLen + 2) throw operationError();
	const c = bytesToBigInt(ciphertext);
	if (c >= key.n) throw operationError();
	const m = privateModPow(key, c);
	const em = bigIntToBytes(m, k);
	if (em[0] !== 0) throw operationError();
	const maskedSeed = em.subarray(1, 1 + hLen);
	const maskedDB = em.subarray(1 + hLen);
	const seedMask = mgf1(maskedDB, hLen);
	const seed = xorBytes(maskedSeed, seedMask);
	const dbMask = mgf1(seed, k - hLen - 1);
	const db = xorBytes(maskedDB, dbMask);
	const lHash = sha256(new Uint8Array(0));
	for (let i = 0; i < hLen; i++) {
		if (db[i] !== lHash[i]) throw operationError();
	}
	let index = hLen;
	while (index < db.length && db[index] === 0) index++;
	if (index >= db.length || db[index] !== 1) throw operationError();
	return db.subarray(index + 1);
};

// RSAES-PKCS1-v1_5-ENCRYPT (RFC 8017, section 7.2.1), used by legacy RsaV1.
const pkcs1Encrypt = (jwk, message, randomBytesFn) => {
	const key = parseJwk(jwk);
	const k = modulusLengthBytes(key.n);
	if (message.length > k - 11) throw new Error('Data too long');
	const psLength = k - message.length - 3;
	const ps = new Uint8Array(psLength);
	let filled = 0;
	while (filled < psLength) {
		const chunk = randomBytesFn(psLength - filled);
		for (let i = 0; i < chunk.length && filled < psLength; i++) {
			if (chunk[i] !== 0) ps[filled++] = chunk[i];
		}
	}
	const em = concatBytes(new Uint8Array([0, 2]), ps, new Uint8Array([0]), message);
	const m = bytesToBigInt(em);
	if (m >= key.n) throw new Error('Message too long');
	return bigIntToBytes(modPow(m, key.e, key.n), k);
};

// RSAES-PKCS1-v1_5-DECRYPT (RFC 8017, section 7.2.2).
const pkcs1Decrypt = (jwk, ciphertext) => {
	const key = parseJwk(jwk);
	const k = modulusLengthBytes(key.n);
	if (ciphertext.length !== k || k < 11) throw new Error('Decryption error');
	const c = bytesToBigInt(ciphertext);
	if (c >= key.n) throw new Error('Decryption error');
	const m = privateModPow(key, c);
	const em = bigIntToBytes(m, k);
	if (em[0] !== 0 || em[1] !== 2) throw new Error('Decryption error');
	let index = 2;
	while (index < em.length && em[index] !== 0) index++;
	if (index < 10 || index >= em.length) throw new Error('Decryption error');
	return em.subarray(index + 1);
};

const readDer = (buffer, offset) => {
	let pos = offset;
	if (pos >= buffer.length) throw new Error('Invalid DER');
	const tag = buffer[pos++];
	if (pos >= buffer.length) throw new Error('Invalid DER');
	let length = buffer[pos++];
	if (length & 0x80) {
		const count = length & 0x7f;
		if (count === 0 || count > 4 || pos + count > buffer.length) throw new Error('Invalid DER length');
		length = 0;
		for (let i = 0; i < count; i++) length = length * 256 + buffer[pos++];
	}
	if (pos + length > buffer.length) throw new Error('Invalid DER length');
	return { tag, value: buffer.subarray(pos, pos + length), end: pos + length };
};

const readDerInteger = (buffer, offset) => {
	const node = readDer(buffer, offset);
	if (node.tag !== 0x02) throw new Error('Invalid DER integer');
	let start = 0;
	while (start < node.value.length - 1 && node.value[start] === 0) start++;
	return { value: bytesToBigInt(node.value.subarray(start)), end: node.end };
};

const readDerChildren = (node) => {
	const children = [];
	let offset = 0;
	while (offset < node.value.length) {
		const child = readDer(node.value, offset);
		children.push(child);
		offset = child.end;
	}
	return children;
};

// SPKI (SubjectPublicKeyInfo) -> { n, e }
const parsePublicKeyDer = (der) => {
	const top = readDer(der, 0);
	if (top.tag !== 0x30) throw new Error('Invalid public key DER');
	const topChildren = readDerChildren(top);
	// SPKI wraps the RSAPublicKey in a BIT STRING; PKCS#1 starts directly with INTEGER n.
	let seq = top;
	if (topChildren.length >= 2 && topChildren[0].tag === 0x30 && topChildren[1].tag === 0x03) {
		const bitString = topChildren[1].value;
		if (bitString.length < 1 || bitString[0] !== 0) throw new Error('Invalid public key BIT STRING');
		seq = readDer(bitString.subarray(1), 0);
	}
	if (seq.tag !== 0x30) throw new Error('Invalid RSAPublicKey');
	const n = readDerInteger(seq.value, 0);
	const e = readDerInteger(seq.value, n.end);
	return { n: n.value, e: e.value };
};

// PKCS#8 PrivateKeyInfo or PKCS#1 RSAPrivateKey -> { n, e, d, p, q, dp, dq, qi }
const parsePrivateKeyDer = (der) => {
	const top = readDer(der, 0);
	if (top.tag !== 0x30) throw new Error('Invalid private key DER');
	let seq = top;
	const topChildren = readDerChildren(top);
	if (topChildren.length >= 3 && topChildren[0].tag === 0x02 && topChildren[1].tag === 0x30 && topChildren[2].tag === 0x04) {
		seq = readDer(topChildren[2].value, 0);
		if (seq.tag !== 0x30) throw new Error('Invalid RSAPrivateKey');
	}
	const integers = [];
	let offset = 0;
	while (offset < seq.value.length) {
		const node = readDerInteger(seq.value, offset);
		integers.push(node.value);
		offset = node.end;
	}
	if (integers.length < 9) throw new Error('Invalid RSAPrivateKey');
	const base = integers.length - 8;
	return {
		n: integers[base],
		e: integers[base + 1],
		d: integers[base + 2],
		p: integers[base + 3],
		q: integers[base + 4],
		dp: integers[base + 5],
		dq: integers[base + 6],
		qi: integers[base + 7],
	};
};

const toJwk = (values, includePrivate) => {
	const jwk = {
		kty: 'RSA',
		n: bytesToBase64Url(bigIntToBytes(values.n, Math.ceil(bitLength(values.n) / 8))),
		e: bytesToBase64Url(bigIntToBytes(values.e, Math.ceil(bitLength(values.e) / 8))),
	};
	if (includePrivate) {
		const field = (name) => {
			const value = values[name];
			const length = Math.max(1, Math.ceil(bitLength(value) / 8));
			return bytesToBase64Url(bigIntToBytes(value, length));
		};
		jwk.d = field('d');
		jwk.p = field('p');
		jwk.q = field('q');
		jwk.dp = field('dp');
		jwk.dq = field('dq');
		jwk.qi = field('qi');
	}
	return jwk;
};

const jwkFromPublicDer = (publicDer) => toJwk(parsePublicKeyDer(publicDer), false);

const jwkFromPrivateDer = (privateDer) => toJwk(parsePrivateKeyDer(privateDer), true);

const jwkFromDer = (publicDer, privateDer) => {
	const privateJwk = privateDer ? jwkFromPrivateDer(privateDer) : null;
	const publicJwk = publicDer ? jwkFromPublicDer(publicDer) : (privateJwk ? { kty: 'RSA', n: privateJwk.n, e: privateJwk.e } : null);
	return { publicJwk, privateJwk };
};

const pemFromDer = (der, label) => {
	const body = Buffer.from(der).toString('base64').match(/.{1,64}/g) || [];
	return `-----BEGIN ${label}-----\n${body.join('\n')}\n-----END ${label}-----`;
};

const pemFromBase64 = (derBase64, label) => pemFromDer(Buffer.from(derBase64, 'base64'), label);

const derFromPem = (pem) => {
	const body = String(pem).replace(/\r/g, '').split('\n')
		.filter(line => line && !line.startsWith('-----'))
		.join('');
	return new Uint8Array(Buffer.from(body, 'base64'));
};

module.exports = {
	sha256,
	oaepEncrypt,
	oaepDecrypt,
	pkcs1Encrypt,
	pkcs1Decrypt,
	jwkFromPublicDer,
	jwkFromPrivateDer,
	jwkFromDer,
	pemFromDer,
	pemFromBase64,
	derFromPem,
};
