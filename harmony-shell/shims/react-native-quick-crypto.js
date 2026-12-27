// HarmonyOS react-native-quick-crypto shim. The primitives Joplin's E2EE uses
// (PBKDF2, SHA, AES-GCM, random bytes) are backed by the JoplinCrypto
// TurboModule (@ohos.security.cryptoFramework). Streaming cipher calls are
// buffered because Joplin always writes the whole payload in one update().
import { TurboModuleRegistry } from 'react-native';
import rsaImpl from './rsa-impl';

const native = TurboModuleRegistry.get('JoplinCrypto');

const requireNative = () => {
	if (!native) throw new Error('JoplinCrypto TurboModule is not available');
	return native;
};

const toBuffer = (data, encoding = 'utf8') => {
	if (typeof data === 'string') return Buffer.from(data, encoding);
	if (Buffer.isBuffer(data)) return data;
	if (ArrayBuffer.isView(data)) return Buffer.from(data.buffer, data.byteOffset, data.byteLength);
	return Buffer.from(data);
};

const toBase64 = (data, encoding) => toBuffer(data, encoding).toString('base64');

const randomBytes = (size, callback) => {
	const result = Buffer.from(requireNative().randomBytes(size), 'base64');
	if (callback) {
		setTimeout(() => callback(null, result), 0);
		return undefined;
	}
	return result;
};

const ab2str = (buf, encoding = 'hex', start = 0, end) => {
	const from = Math.max(0, start ?? 0);
	const to = Math.min(buf.byteLength, end ?? buf.byteLength);
	return Buffer.from(buf).toString(encoding, from, to);
};

const binaryLikeToArrayBuffer = (data, encoding = 'utf-8') => {
	const buffer = toBuffer(data, encoding);
	return buffer.buffer.slice(buffer.byteOffset, buffer.byteOffset + buffer.byteLength);
};

// Node accepts "SHA-512"/"sha512", but HarmonyOS only accepts "SHA512".
const normalizeDigest = (name) => String(name).replace(/[-_]/g, '').toUpperCase();

const createHash = (algorithm) => {
	const chunks = [];
	const hash = {
		update(data) {
			chunks.push(toBuffer(data));
			return hash;
		},
		digest() {
			return Buffer.from(requireNative().digest(normalizeDigest(algorithm), Buffer.concat(chunks).toString('base64')), 'base64');
		},
	};
	return hash;
};

const pbkdf2 = (password, salt, iterations, keylen, digest, callback) => {
	requireNative()
		.pbkdf2(toBase64(password), toBase64(salt), iterations, keylen, normalizeDigest(digest))
		.then((result) => callback(null, Buffer.from(result, 'base64')))
		.catch((error) => callback(error));
};

// Auth tags and AAD are supplied through setAAD()/setAuthTag(), so the payload
// only reaches the native module at final().
const createCipher = (encrypting, algorithm, key, iv, options) => {
	const chunks = [];
	const keyBase64 = toBase64(key);
	const ivBase64 = toBase64(iv);
	const authTagLength = options?.authTagLength ?? 16;
	let aad = Buffer.alloc(0);
	let authTag = null;

	return {
		setAAD(data) { aad = toBuffer(data); },
		setAuthTag(data) { authTag = toBuffer(data); },
		update(data) {
			chunks.push(toBuffer(data));
			return Buffer.alloc(0);
		},
		final() {
			if (authTag && authTag.length !== authTagLength) {
				throw new Error(`Invalid authentication tag length: ${authTag.length}`);
			}
			const data = Buffer.concat(chunks).toString('base64');
			const aadBase64 = aad.toString('base64');
			const native = requireNative();
			const result = encrypting
				? native.encrypt(algorithm, keyBase64, ivBase64, aadBase64, data)
				: native.decrypt(algorithm, keyBase64, ivBase64, aadBase64, data, authTag ? authTag.toString('base64') : '');
			if (encrypting) {
				const parsed = JSON.parse(result);
				authTag = Buffer.from(parsed.tag, 'base64');
				return Buffer.from(parsed.ct, 'base64');
			}
			return Buffer.from(result, 'base64');
		},
		getAuthTag() {
			if (!authTag) throw new Error('Auth tag is not available');
			return authTag;
		},
	};
};

// WebCrypto RSA-OAEP subset needed by the E2EE public-private key pair
// (packages/lib/services/e2ee/ppk/webCrypto/WebCryptoRsa.ts). The math runs in
// rsa-impl.js; key generation uses the native cryptoFramework generator.
const randomBytesRaw = (size) => new Uint8Array(Buffer.from(requireNative().randomBytes(size), 'base64'));

const toArrayBuffer = (bytes) => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);

const toUint8Array = (data) => {
	const buffer = toBuffer(data);
	return new Uint8Array(buffer.buffer, buffer.byteOffset, buffer.byteLength);
};

const makeCryptoKey = (type, jwk, algorithm, extractable, usages) => {
	return { type, algorithm, extractable, usages, _jwk: { ...jwk } };
};

const subtle = {
	async generateKey(algorithm, extractable, keyUsages) {
		const name = String(algorithm?.name ?? '').toUpperCase();
		if (name !== 'RSA-OAEP') throw new Error(`Unsupported algorithm: ${algorithm?.name}`);
		const bits = Number(algorithm.modulusLength) || 2048;
		const hash = algorithm.hash || 'SHA-256';
		const raw = JSON.parse(await requireNative().rsaGenerateKeyPair(bits));
		const { publicJwk, privateJwk } = rsaImpl.jwkFromDer(
			Buffer.from(raw.publicKey, 'base64'),
			Buffer.from(raw.privateKey, 'base64'),
		);
		const info = { name: 'RSA-OAEP', hash, modulusLength: bits, publicExponent: algorithm.publicExponent };
		return {
			publicKey: makeCryptoKey('public', publicJwk, info, extractable, (keyUsages || []).filter(u => u === 'encrypt' || u === 'wrapKey')),
			privateKey: makeCryptoKey('private', privateJwk, info, extractable, (keyUsages || []).filter(u => u === 'decrypt' || u === 'unwrapKey')),
		};
	},

	async importKey(format, keyData, algorithm, extractable, keyUsages) {
		if (format !== 'jwk') throw new Error(`Unsupported key format: ${format}`);
		const jwk = typeof keyData === 'string' ? JSON.parse(keyData) : keyData;
		const type = jwk.d ? 'private' : 'public';
		return makeCryptoKey(type, jwk, algorithm, extractable, keyUsages || []);
	},

	async exportKey(format, key) {
		if (format !== 'jwk') throw new Error(`Unsupported key format: ${format}`);
		return { ...key._jwk };
	},

	async encrypt(algorithm, key, data) {
		const bytes = rsaImpl.oaepEncrypt(key._jwk, toUint8Array(data), randomBytesRaw);
		return toArrayBuffer(bytes);
	},

	async decrypt(algorithm, key, data) {
		const bytes = rsaImpl.oaepDecrypt(key._jwk, toUint8Array(data), randomBytesRaw);
		return toArrayBuffer(bytes);
	},
};

const QuickCrypto = {
	randomBytes,
	ab2str,
	binaryLikeToArrayBuffer,
	createHash,
	pbkdf2,
	createCipheriv: (algorithm, key, iv, options) => createCipher(true, algorithm, key, iv, options),
	createDecipheriv: (algorithm, key, iv, options) => createCipher(false, algorithm, key, iv, options),
	subtle,
};

export { randomBytes, ab2str, binaryLikeToArrayBuffer, createHash, pbkdf2, subtle };
export const createCipheriv = QuickCrypto.createCipheriv;
export const createDecipheriv = QuickCrypto.createDecipheriv;

export default QuickCrypto;
