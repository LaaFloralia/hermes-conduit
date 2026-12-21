import test from 'node:test';
import assert from 'node:assert/strict';
import {priorityRoutes} from '../src/usage/priority.mjs';

test('account priority is a separate authenticated write, not a usage read capability', async () => {
  const calls = [];
  const [read, write] = priorityRoutes(async args => {
    calls.push(args);
    return {google: {preferred: args[1] ?? 'ultra2', accounts: ['ultra','ultra2','ultra3']}};
  });
  assert.equal(read.scope,'usage:read');
  assert.equal(write.scope,'sessions:write');
  assert.equal(write.auth,true);
  assert.deepEqual(write.additionalScopes,['usage:read']);
  assert.equal((await read.handler()).data.google.preferred,'ultra2');
  const submit = obj => write.handler({rawBody:Buffer.from(JSON.stringify(obj))});
  assert.equal((await submit({provider:'google',account:'ultra3'})).data.google.preferred,'ultra3');
  for (const obj of [{}, {account:'--help',provider:'google'}, {provider:'g',account:'a',other:1}]) {
    await assert.rejects(submit(obj));
  }
  assert.deepEqual(calls,[[],['google','ultra3']]);
});
