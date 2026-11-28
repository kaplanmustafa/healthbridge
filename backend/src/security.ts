import { createCipheriv, createDecipheriv, createHash, randomBytes } from 'node:crypto';
export function encryptionKey(): Buffer {
  const key = process.env.HEALTHBRIDGE_ENCRYPTION_KEY ?? '';
  const bytes = Buffer.from(key, 'base64');
  if (bytes.length !== 32 || bytes.toString('base64') !== key) throw new Error('Set HEALTHBRIDGE_ENCRYPTION_KEY to a base64-encoded 32-byte random key');
  return bytes;
}
export function tokenHash(token: string): Buffer {
  return createHash('sha256').update(token).digest();
}
export function newToken(): string {
  return 'hb_' + randomBytes(32).toString('base64url');
}
export function seal(key: Buffer, owner: string, id: string, metric: string, payload: unknown): Buffer {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', key, iv);
  cipher.setAAD(Buffer.from(JSON.stringify([owner, id, metric])));
  const ciphertext = Buffer.concat([cipher.update(JSON.stringify(payload), 'utf8'), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), ciphertext]);
}
export function unseal(key: Buffer, owner: string, id: string, metric: string, data: Buffer): unknown {
  const decipher = createDecipheriv('aes-256-gcm', key, data.subarray(0,12));
  decipher.setAAD(Buffer.from(JSON.stringify([owner, id, metric])));
  decipher.setAuthTag(data.subarray(12,28));
  return JSON.parse(Buffer.concat([decipher.update(data.subarray(28)),decipher.final()]).toString('utf8'));
}
