// HarmonyOS react-native-rsa-native shim for legacy (RsaV1) PPK keys.
// Key generation runs natively; PKCS#1 v1.5 encryption/decryption uses the
// pure-JS RSA implementation shared with the WebCrypto shim.
import { TurboModuleRegistry } from 'react-native';
import rsaImpl from './rsa-impl';

const native = TurboModuleRegistry.get('JoplinCrypto');

const requireNative = () => {
	if (!native) throw new Error('JoplinCrypto TurboModule is not available');
	return native;
};

const notImplemented = name => () => {
	throw new Error(`${name} is not implemented on HarmonyOS yet`);
};

const randomBytesRaw = size => new Uint8Array(Buffer.from(requireNative().randomBytes(size), 'base64'));

const RSA = {
	async generateKeys(keySize = 2048) {
		const raw = JSON.parse(await requireNative().rsaGenerateKeyPair(keySize));
		return {
			public: rsaImpl.pemFromBase64(raw.publicKey, 'PUBLIC KEY'),
			private: rsaImpl.pemFromBase64(raw.privateKey, 'PRIVATE KEY'),
		};
	},
	async encrypt(plaintext, publicKey) {
		const jwk = rsaImpl.jwkFromPublicDer(rsaImpl.derFromPem(publicKey));
		const message = new Uint8Array(Buffer.from(String(plaintext), 'utf8'));
		return Buffer.from(rsaImpl.pkcs1Encrypt(jwk, message, randomBytesRaw)).toString('base64');
	},
	async decrypt(cipherBase64, privateKey) {
		const jwk = rsaImpl.jwkFromPrivateDer(rsaImpl.derFromPem(privateKey));
		const ciphertext = new Uint8Array(Buffer.from(String(cipherBase64), 'base64'));
		return Buffer.from(rsaImpl.pkcs1Decrypt(jwk, ciphertext)).toString('utf8');
	},
	generate: notImplemented('RSA.generate'),
	sign: notImplemented('RSA.sign'),
	verify: notImplemented('RSA.verify'),
};

export { RSA };
export default { RSA };
