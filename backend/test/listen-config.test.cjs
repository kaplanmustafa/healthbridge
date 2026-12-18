const test = require('node:test');
const assert = require('node:assert/strict');
const { listenConfig } = require('../dist/listen-config.js');

test('Render listens on all IPv4 interfaces even if HOST is loopback or empty', () => {
  for (const HOST of ['127.0.0.1', '', 'localhost', undefined]) {
    assert.deepEqual(listenConfig({RENDER:'true', HOST, PORT:'10000'}), {host:'0.0.0.0', port:10000});
  }
  assert.deepEqual(listenConfig({RENDER:'true'}), {host:'0.0.0.0', port:10000});
});

test('self-hosted default remains loopback, explicit Docker binding remains supported', () => {
  assert.deepEqual(listenConfig({}), {host:'127.0.0.1', port:3000});
  assert.deepEqual(listenConfig({HOST:'0.0.0.0', PORT:'3001'}), {host:'0.0.0.0', port:3001});
});

test('invalid ports fail closed before initializing the database', () => {
  for (const PORT of ['', '0', '65536', '-1', 'abc', '1.5', ' 10000 ', '18012','18013','19099']) {
    assert.throws(() => listenConfig({RENDER:'true', PORT}), /Invalid HTTP listen port/);
  }
});
