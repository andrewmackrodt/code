// Lets browsers into Orca without a pairing link, for an Orca that is behind a login of your own (ORCA_AUTO_PAIR_URL).
// It listens on Orca's usual port and passes everything on to Orca, except for two pages at that address:
//   /      goes to Orca, after pairing this browser if it isn't yet
//   /pair  always pairs this browser again, e.g. after its access was revoked
// It has no login itself: whoever can reach this port can get in.
//
// Phones can't pass that login. They have a port of their own, 6766, which the proxy can serve without it under another
// name. It only passes WebSocket connections on to Orca, which closes those that aren't from a paired device. Pages, and
// /pair, are not on it.
'use strict'
const http = require('node:http')
const net = require('node:net')
const { execFile } = require('node:child_process')

const site = new URL(process.env.ORCA_AUTO_PAIR_URL)
const upstream = { host: '127.0.0.1', port: Number(process.env.ORCA_INTERNAL_PORT) }

// The browser keeps its access in this localStorage entry of Orca's web client. Check the name when updating Orca.
const PAGE = `<!doctype html><meta charset="utf-8"><title>Orca</title>
<body style="font:16px system-ui;margin:3em"><p id="status">Connecting to Orca…</p><script>
(async () => {
  if (location.pathname !== '/pair' && localStorage.getItem('orca.web.runtimeEnvironment.v1')) {
    return location.replace('/web-index.html')
  }
  const reply = await fetch('/pair', { method: 'POST' })
  if (!reply.ok) throw new Error(await reply.text())
  location.replace(await reply.text())
})().catch((error) => { document.getElementById('status').textContent = 'Could not connect to Orca: ' + error.message })
</script>`

function answer(res, status, type, body) {
  res.writeHead(status, { 'content-type': `${type}; charset=utf-8`, 'cache-control': 'no-store', 'x-frame-options': 'DENY' })
  res.end(body)
}

function pair(req, res) {
  // Only for our own page: other sites can't send this Origin, also not by pointing their own name at this address.
  if (req.headers.origin !== site.origin) return answer(res, 403, 'text/plain', 'wrong origin')
  execFile('orca-ide', ['pair', '--address', site.origin, '--json'], { timeout: 20000 }, (error, stdout) => {
    let link
    try { link = JSON.parse(stdout).result.webClientUrl } catch { /* reported below */ }
    if (error || !link) {
      console.error('pairing failed:', error ? error.message : 'no link in the answer')
      return answer(res, 503, 'text/plain', 'Orca is not ready. Try again in a moment.')
    }
    console.log(`paired a browser for ${req.headers['x-authentik-username'] || req.headers['x-forwarded-for'] || req.socket.remoteAddress}`)
    answer(res, 200, 'text/plain', link)
  })
}

const server = http.createServer((req, res) => {
  const path = req.url.split('?')[0]
  // Under any other name, e.g. localhost through a tunnel, Orca asks for a link as usual.
  // Some proxies replace the Host header and put the original in X-Forwarded-Host.
  const hosts = [req.headers.host, req.headers['x-forwarded-host']]
  if (hosts.includes(site.host) && (path === '/' || path === '/pair')) {
    if (req.method === 'GET') return answer(res, 200, 'text/html', PAGE)
    if (req.method === 'POST' && path === '/pair') return pair(req, res)
  }
  const request = http.request({ ...upstream, method: req.method, path: req.url, headers: req.headers }, (reply) => {
    res.writeHead(reply.statusCode, reply.headers)
    reply.pipe(res)
  })
  request.on('error', () => (res.headersSent ? res.destroy() : answer(res, 502, 'text/plain', 'Orca is not running.')))
  res.on('close', () => request.destroy())
  req.pipe(request)
})

function tunnel(req, client, head) {
  const orca = net.connect(upstream, () => {
    const headers = []
    for (let i = 0; i < req.rawHeaders.length; i += 2) headers.push(`${req.rawHeaders[i]}: ${req.rawHeaders[i + 1]}\r\n`)
    orca.write(`${req.method} ${req.url} HTTP/1.1\r\n${headers.join('')}\r\n`)
    orca.write(head)
    orca.pipe(client).pipe(orca)
  })
  for (const [one, other] of [[client, orca], [orca, client]]) {
    one.setNoDelay(true)
    one.on('error', () => other.destroy())
    one.on('close', () => other.destroy())
  }
}

server.on('upgrade', tunnel)

const phones = http.createServer((req, res) => answer(res, 426, 'text/plain', 'Only for the Orca app.'))
phones.on('upgrade', (req, client, head) => {
  if (req.method !== 'GET' || (req.headers.upgrade || '').toLowerCase() !== 'websocket') return client.destroy()
  tunnel(req, client, head)
})

server.listen(6768, '0.0.0.0', () => console.log(`pairing browsers automatically at ${site.origin}`))
phones.listen(6766, '0.0.0.0', () => console.log('passing phones on to Orca on port 6766'))
