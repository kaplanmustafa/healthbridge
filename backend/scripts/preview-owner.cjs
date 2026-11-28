// Run locally, never in CI or on a hosting platform. Store the token in a password manager.
const {randomBytes,createHash}=require('node:crypto');
const token='hb_'+randomBytes(32).toString('base64url');
console.log('OWNER_TOKEN (keep private, never upload or paste into chat): '+token);
console.log('HEALTHBRIDGE_PREVIEW_OWNER_HASH (Render secret setting only): '+createHash('sha256').update(token).digest('hex'));
