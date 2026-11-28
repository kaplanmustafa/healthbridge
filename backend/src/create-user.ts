import { Database } from './db';
async function main() {
  const db = new Database();
  try {
    await db.onModuleInit();
    const user = await db.createUser();
    // Local administrator only. Never run in public CI or log the output.
    console.log(JSON.stringify(user));
  } finally { await db.onModuleDestroy(); }
}
main().catch(() => { console.error('Unable to create user'); process.exitCode = 1; });
