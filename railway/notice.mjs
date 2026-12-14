// Railway wrapper: a plain page on $PORT explaining why Dawarich isn't running, so a bad
// variable or a missing database shows a reason instead of a crash loop. Answers 200 on every
// path (the healthcheck is /api/v1/health), so the deploy stays green while it is up.
// Usage: node notice.mjs FILE   (first line: title, the rest: paragraphs separated by blank lines)
import fs from 'fs';
import http from 'http';

const file = process.argv[2];
const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
function page() {
  let text = 'Dawarich is starting\n';
  try { text = fs.readFileSync(file, 'utf8'); } catch { /* keep the default */ }
  const [title, ...rest] = text.split('\n');
  const paras = rest.join('\n').split(/\n\s*\n/).map((p) => p.trim()).filter(Boolean)
    .map((p) => `<p>${esc(p).replace(/`([^`]+)`/g, '<code>$1</code>')}</p>`).join('\n');
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><meta http-equiv="refresh" content="30">
<title>${esc(title)}</title><style>
body{font:16px/1.55 system-ui,-apple-system,Segoe UI,sans-serif;max-width:44rem;margin:4rem auto;padding:0 1.25rem;color:#1f2933}
h1{font-size:1.45rem;color:#1d4ed8}code{background:#eef1f8;padding:.1rem .3rem;border-radius:4px;font-size:.92em}
small{color:#66788a}</style></head><body><h1>${esc(title)}</h1>
${paras}
<p><small>Shown by the Railway template's start script. This page reloads every 30 seconds.</small></p>
</body></html>`;
}
http.createServer((req, res) => {
  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
  res.end(req.method === 'HEAD' ? undefined : page());
}).listen(Number(process.env.PORT || 3000));
process.on('SIGTERM', () => process.exit(0));
