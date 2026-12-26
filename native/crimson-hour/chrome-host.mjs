#!/usr/local/bin/node
// Native messaging host. Registration must pin the same reviewed extension
// origin in Chrome and in a fixed launcher. No host or origin ships enabled.
import { pathToFileURL } from 'node:url';
import { createLiveRefresher } from './live-provider.mjs';
import { createLiveObservationAdapter } from './live-adapter.mjs';

export function createChannel(input, output, onClose) {
  let pending, serial = 0, bytes = Buffer.alloc(0), closed = false;
  function close() {
    if (closed) return;
    closed = true;
    pending?.cancel();
    input.pause();
    onClose();
  }
  input.on('end', close);
  input.on('error', close);
  output.on('error', close);
  input.on('data', chunk => {
    if (!pending || bytes.length + chunk.length > 262148) return close();
    bytes = Buffer.concat([bytes, chunk]);
    if (bytes.length < 4) return;
    const size = bytes.readUInt32LE();
    if (size < 1 || size > 262144 || bytes.length > size + 4) return close();
    if (bytes.length < size + 4) return;
    try {
      const msg = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(4)));
      bytes = Buffer.alloc(0);
      if (msg?.id !== serial || !Object.hasOwn(msg, 'capture') || Object.keys(msg).length !== 2) return close();
      pending.finish(msg.capture);
    } catch { close(); }
  });
  function capture(signal) {
    return new Promise((resolve, reject) => {
      if (closed || pending || signal.aborted) return reject(Error('UNAVAILABLE'));
      function finish(value) {
        signal.removeEventListener('abort', cancel);
        pending = undefined;
        resolve(value);
      }
      function cancel() { finish(null); }
      pending = { finish, cancel };
      signal.addEventListener('abort', cancel, { once: true });
      const request = Buffer.from(JSON.stringify({ id: ++serial }));
      const length = Buffer.alloc(4);
      length.writeUInt32LE(request.length);
      output.write(Buffer.concat([length, request]));
    });
  }
  return { capture, close };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const origin = process.argv[2];
  if (!/^chrome-extension:\/\/[a-p]{32}\/$/.test(origin) ||
      origin !== process.env.AEGIS_CRIMSON_ORIGIN || process.env.AEGIS_CRIMSON_READER !== '1') {
    process.exitCode = 1;
  } else {
    let helper;
    const channel = createChannel(process.stdin, process.stdout, () => { void helper?.stop(); });
    try {
      helper = createLiveRefresher({
        enabled: true, adapter: createLiveObservationAdapter({ capture: channel.capture }),
        onStopped: channel.close,
      });
      helper.start();
    } catch {
      channel.close();
      process.exitCode = 1;
    }
  }
}
