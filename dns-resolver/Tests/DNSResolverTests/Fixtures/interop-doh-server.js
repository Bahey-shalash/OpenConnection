// Independent HTTP/2 + HTTP/1.1 DoH test server for loopback interoperability checks (Node's own http2 stack).
// Usage: node interop-doh-server.js <leaf-key.pem> <leaf.pem>
// Prints one JSON line per request, "READY <port>" first. Answers every DNS query with its own question echoed back.
const http2 = require('http2'), fs = require('fs');
const server = http2.createSecureServer({ key: fs.readFileSync(process.argv[2]), cert: fs.readFileSync(process.argv[3]), allowHTTP1: true });
server.on('request', (req, res) => {
  const chunks = [];
  req.on('data', (c) => chunks.push(c));
  req.on('end', () => {
    const body = Buffer.concat(chunks);
    const socket = req.socket;
    console.log(JSON.stringify({ httpVersion: req.httpVersion, alpn: socket.alpnProtocol || null, sni: socket.servername || null, method: req.method,
      path: req.url, authority: req.headers[':authority'] || req.headers.host, contentType: req.headers['content-type'], bodyLength: body.length }));
    const answer = Buffer.from(body); answer[2] |= 0x80; answer[3] |= 0x80;
    res.writeHead(200, { 'content-type': 'application/dns-message', 'cache-control': 'max-age=0' });
    res.end(answer);
  });
});
server.listen(0, '127.0.0.1', () => console.log('READY ' + server.address().port));
