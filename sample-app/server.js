// Minimal Node.js app (no dependencies) to test the Mini-PaaS.
const http = require("http");
const os = require("os");
const port = process.env.PORT || 3000;
const started = new Date();

http.createServer((req, res) => {
  res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
  res.end(`<!DOCTYPE html><html><head><title>Deployed with Mini-PaaS</title>
<style>body{font-family:system-ui;background:#1d2330;color:#fff;display:grid;place-items:center;height:100vh;margin:0}
.c{text-align:center}h1{color:#e5701b}code{background:#2c3445;padding:2px 8px;border-radius:4px}</style></head>
<body><div class="c"><h1>It works!</h1>
<p>This app was deployed automatically by Terraform on Proxmox VE.</p>
<p>VM hostname: <code>${os.hostname()}</code> · Node ${process.version} · port ${port}</p>
<p>Started at ${started.toISOString()}</p></div></body></html>`);
}).listen(port, () => console.log(`listening on ${port}`));
