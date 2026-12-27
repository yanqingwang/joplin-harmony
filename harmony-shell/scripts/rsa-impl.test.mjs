import test from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPair, randomBytes as nodeRandom, createHash, constants, privateDecrypt, publicEncrypt } from 'node:crypto';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const rsa = require('../shims/rsa-impl.js');

const randomBytes = (len) => new Uint8Array(nodeRandom(len));
const toBuffer = (value) => Buffer.from(value.buffer, value.byteOffset, value.byteLength);
const jwkOf = (key) => key.export({ format: 'jwk' });
const generateKey = () => new Promise((resolve, reject) => {
	generateKeyPair('rsa', { modulusLength: 2048 }, (error, publicKey, privateKey) => {
		if (error) reject(error);
		else resolve({ publicKey, privateKey });
	});
});

const OAEP = { padding: constants.RSA_PKCS1_OAEP_PADDING, oaepHash: 'sha256' };
const PKCS1 = { padding: constants.RSA_PKCS1_PADDING };

test('SHA-256 matches Node for several inputs', () => {
	for (const text of ['', 'abc', 'a'.repeat(1000), 'Hello, Joplin E2EE!']) {
		const ours = Buffer.from(rsa.sha256(Buffer.from(text, 'utf8'))).toString('hex');
		const expected = createHash('sha256').update(text, 'utf8').digest('hex');
		assert.equal(ours, expected);
	}
});

test('RSA-OAEP encrypt/decrypt round-trips through Node and ours', async () => {
	const { privateKey, publicKey } = await generateKey();
	const publicJwk = jwkOf(publicKey);
	const privateJwk = jwkOf(privateKey);
	const message = Buffer.from('private key payload for ppk', 'utf8');

	const ourCipher = rsa.oaepEncrypt(publicJwk, message, randomBytes);
	assert.equal(toBuffer(privateDecrypt({ key: privateKey, ...OAEP }, toBuffer(ourCipher))).toString('utf8'), message.toString('utf8'));

	const nodeCipher = publicEncrypt({ key: publicKey, ...OAEP }, message);
	assert.equal(toBuffer(rsa.oaepDecrypt(privateJwk, nodeCipher, randomBytes)).toString('utf8'), message.toString('utf8'));
});

test('RSA-OAEP rejects a tampered ciphertext', async () => {
	const { privateKey, publicKey } = await generateKey();
	const privateJwk = jwkOf(privateKey);
	const cipher = rsa.oaepEncrypt(jwkOf(publicKey), Buffer.from('x'), randomBytes);
	cipher[0] ^= 0xff;
	assert.throws(() => rsa.oaepDecrypt(privateJwk, cipher, randomBytes), (error) => error.name === 'OperationError');
});

test('RSA-OAEP JWK from DER import matches Node export', async () => {
	const { privateKey, publicKey } = await generateKey();
	const publicDer = publicKey.export({ type: 'spki', format: 'der' });
	const privateDer = privateKey.export({ type: 'pkcs8', format: 'der' });
	const { publicJwk, privateJwk } = rsa.jwkFromDer(publicDer, privateDer);
	assert.deepEqual(publicJwk, jwkOf(publicKey));
	assert.deepEqual(privateJwk, jwkOf(privateKey));

	const message = Buffer.from('ppk private key', 'utf8');
	const cipher = publicEncrypt({ key: publicKey, ...OAEP }, message);
	assert.equal(toBuffer(rsa.oaepDecrypt(privateJwk, cipher, randomBytes)).toString('utf8'), message.toString('utf8'));
});

test('RSA PKCS#1 v1.5 interop with Node and PEM helpers', async () => {
	const { privateKey, publicKey } = await generateKey();
	const publicPem = publicKey.export({ type: 'spki', format: 'pem' }).toString();
	const privatePem = privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
	const message = Buffer.from('legacy ppk message', 'utf8');

	const publicJwk = rsa.jwkFromPublicDer(rsa.derFromPem(publicPem));
	const ourCipher = rsa.pkcs1Encrypt(publicJwk, message, randomBytes);
	assert.equal(toBuffer(privateDecrypt({ key: privateKey, ...PKCS1 }, toBuffer(ourCipher))).toString('utf8'), message.toString('utf8'));

	const nodeCipher = publicEncrypt({ key: publicKey, ...PKCS1 }, message);
	const privateJwk = rsa.jwkFromPrivateDer(rsa.derFromPem(privatePem));
	assert.equal(toBuffer(rsa.pkcs1Decrypt(privateJwk, nodeCipher)).toString('utf8'), message.toString('utf8'));
});

test('PEM helper round-trips DER with labels', async () => {
	const { publicKey } = await generateKey();
	const der = publicKey.export({ type: 'spki', format: 'der' });
	const pem = rsa.pemFromDer(der, 'PUBLIC KEY');
	assert.match(pem, /-----BEGIN PUBLIC KEY-----/);
	assert.equal(toBuffer(rsa.derFromPem(pem)).toString('hex'), der.toString('hex'));
});
