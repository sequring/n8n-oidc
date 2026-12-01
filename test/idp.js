// A fake OIDC provider, just enough for hooks.js: discovery, token, userinfo.
// It issues no id_token, so the hook takes the userinfo path and the nonce
// check is skipped; what this test proves is that the hook starts, finds the
// n8n internals it needs, and issues a session cookie n8n accepts.
// The authorization code comes back as the access token and userinfo answers
// with "<code>@example.com", so one IdP logs in as many users as the test needs.
const http = require('http');
http.createServer((req, res) => {
  const j = (o) => { res.setHeader('content-type', 'application/json'); res.end(JSON.stringify(o)); };
  if (req.url.startsWith('/.well-known/openid-configuration')) return j({
    authorization_endpoint: 'http://127.0.0.1:9999/authorize',
    token_endpoint: 'http://127.0.0.1:9999/token',
    userinfo_endpoint: 'http://127.0.0.1:9999/userinfo' });
  if (req.url.startsWith('/token')) {
    let body = '';
    req.on('data', (c) => (body += c));
    return req.on('end', () => j({ access_token: new URLSearchParams(body).get('code'), token_type: 'Bearer' }));
  }
  if (req.url.startsWith('/userinfo')) {
    const who = (req.headers.authorization || '').replace(/^Bearer /, '');
    return j({ email: `${who}@example.com`, given_name: who, family_name: 'Test' });
  }
  res.statusCode = 404; res.end();
}).listen(9999, '127.0.0.1');
