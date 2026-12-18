// Render's proxy must be able to reach the container on its public HTTP port.
// Do not let a platform-injected HOST override binding to all interfaces.
export function listenConfig(env: NodeJS.ProcessEnv = process.env) {
  const render = env.RENDER === 'true';
  const rawPort = env.PORT ?? (render ? '10000' : '3000');
  const port = Number(rawPort);
  if (!/^[0-9]+$/.test(rawPort) || !Number.isInteger(port) || port < 1 || port > 65535 ||
      (render && [18012, 18013, 19099].includes(port))) {
    throw new Error('Invalid HTTP listen port');
  }
  return { host: render ? '0.0.0.0' : (env.HOST ?? '127.0.0.1'), port };
}
