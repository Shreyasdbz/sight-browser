// SPDX-License-Identifier: MPL-2.0
// CDP messages on inherited pipes end in NUL. No debugging socket is exposed.
export function protocol(browser) {
  const pending = new Map();
  let nextID = 0;
  let buffer = '';
  let crashedSession;
  const disconnected = () => {
    for (const reply of pending.values()) reply({ error: { message: 'CEF debugging pipe closed' } });
  };
  browser.stdio[3].on('error', disconnected);
  browser.stdio[4].on('end', disconnected);
  browser.stdio[4].setEncoding('utf8');
  browser.stdio[4].on('data', chunk => {
    buffer += chunk;
    let end;
    while ((end = buffer.indexOf('\0')) >= 0) {
      const message = JSON.parse(buffer.slice(0, end));
      buffer = buffer.slice(end + 1);
      if (message.method === 'Inspector.targetCrashed') crashedSession = message.sessionId;
      pending.get(message.id)?.(message);
    }
  });
  return {
    crashed: session => crashedSession === session,
    send(method, params = {}, sessionId) {
      if (method === 'Page.crash') crashedSession = undefined;
      const id = ++nextID;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(new Error('Timed out waiting for ' + method));
        }, 10000);
        pending.set(id, message => {
          clearTimeout(timer);
          pending.delete(id);
          if (message.error) reject(new Error(method + ': ' + message.error.message));
          else resolve(message.result);
        });
        browser.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + '\0');
      });
    },
  };
}
