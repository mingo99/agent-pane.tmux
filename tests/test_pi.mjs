import assert from 'node:assert/strict';
import install from '../extensions/pi.ts';

const handlers = new Map();
const calls = [];
process.env.TMUX_PANE = '%2';
let throws = false;
install({
  on: (event, handler) => handlers.set(event, handler),
  exec: async (...args) => { calls.push(args); if (throws) throw Error('missing tmux'); },
});
const emit = async (name, event = {}) => handlers.get(name)(event);
const last = () => calls.at(-1)[1][1];
await emit('session_start');
assert.equal(last(), 'clear');
await handlers.get('session_start')({}, { sessionManager: { getSessionId: () => 'pi-id' } });
assert.deepEqual(calls.at(-1)[1].slice(1), ['identify', 'Pi', 'pi-id']);
await emit('agent_start');
assert.equal(last(), 'start');
assert.equal(handlers.has('agent_end'), false, 'low-level completion must not notify');
await emit('message_end', { message: { role: 'assistant', stopReason: 'error' } });
await emit('agent_settled');
assert.equal(last(), 'failed');
await emit('agent_start');
await emit('message_end', { message: { role: 'assistant', stopReason: 'error' } });
await emit('message_end', { message: { role: 'assistant', stopReason: 'stop' } });
await emit('agent_settled');
assert.equal(last(), 'done', 'successful recovery clears error');
await emit('agent_settled', { aborted: true });
assert.equal(last(), 'failed');
await emit('session_shutdown');
assert.equal(last(), 'clear');
assert.equal(calls[0][0], 'bash');
assert.ok(calls[0][1][0].endsWith('/scripts/agent_task_event.sh'));
assert.equal(calls[0][2].timeout, 5000);
throws = true;
await emit('agent_start');
delete process.env.TMUX_PANE;
const count = calls.length;
await emit('agent_settled');
assert.equal(calls.length, count, 'outside tmux is a no-op');
console.log('ok - Pi lifecycle, recovery, abort, cleanup, and best-effort reporting');
