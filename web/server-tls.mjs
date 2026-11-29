// Serve the standalone Next.js server over TLS (ASVS V12.3.3, IO-287).
//
// The production image preloads this file (NODE_OPTIONS=--import). When
// WEB_TLS_CERT_FILE and WEB_TLS_KEY_FILE are set, http.createServer returns an
// HTTPS server with that certificate, so Caddy reaches the web app over TLS.
// Next's standalone server has no TLS option of its own; it calls
// http.createServer(listener) once at start, which is all this replaces. The
// default import of a built-in module is the object require() returns, so
// the change reaches Next's server too.
// Without both variables nothing changes (next dev, the e2e mock mode); with
// only one of them the process stops, so a typo cannot leave the web app on
// plain HTTP.
import fs from 'node:fs';
import http from 'node:http';
import https from 'node:https';

const certFile = process.env.WEB_TLS_CERT_FILE;
const keyFile = process.env.WEB_TLS_KEY_FILE;

if (Boolean(certFile) !== Boolean(keyFile)) {
  // One of the two is missing: do not fall back to plain HTTP quietly.
  console.error('server-tls: set both WEB_TLS_CERT_FILE and WEB_TLS_KEY_FILE, or neither');
  process.exit(1);
}

if (certFile && keyFile) {
  const tls = {
    cert: fs.readFileSync(certFile),
    key: fs.readFileSync(keyFile),
    minVersion: 'TLSv1.2',
  };
  http.createServer = function createTLSServer(...args) {
    const options = args.find((a) => a !== null && typeof a === 'object') ?? {};
    const listener = args.find((a) => typeof a === 'function');
    return https.createServer({ ...options, ...tls }, listener);
  };
}
