import { expect, test } from '../../helpers/test';
import { loggedIn } from '../../helpers/api';
import { newUser } from './support';

// IO-287: the session registry (and with it audit_log, the rate limits and the
// request log) must hold the client's address, not Caddy's. The browser here
// reaches Caddy through the published port, so the api sees the host's address
// on Docker's public-net; what it must never see is a private-net address,
// which was the symptom (Caddy's own address, 172.30.0.2, in 172.30.0.0/24).
// deploy/compose/compose.yaml fixes that subnet.
const PRIVATE_NET = '172.30.0.0/24';

test('a sign-in records the client network, not the proxy network', async () => {
  const who = await newUser('client-ip');
  const api = await loggedIn(who);
  try {
    const res = await api.get('/account/sessions');
    expect(res.status()).toBe(200);
    const { items } = (await res.json()) as { items: { network: string; current: boolean }[] };
    const current = items.find((s) => s.current);
    expect(current, 'the signed-in session is listed').toBeDefined();
    expect(current?.network, 'the session has a client network').not.toBe('');
    expect(current?.network).not.toBe(PRIVATE_NET);
  } finally {
    await api.dispose();
  }
});
