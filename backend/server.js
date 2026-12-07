// -----------------------------------------------------------------------------
// Mini-PaaS backend
//   - serves the web interface (public/)
//   - REST API: create / list / destroy deployments, read their logs
//   - each deployment = one Terraform workspace in ../terraform
//     (own state, own VM ID, own static IP), jobs run one at a time
// -----------------------------------------------------------------------------
const express = require("express");
const { spawn } = require("child_process");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");

const PORT = Number(process.env.PORT || 8080);
const TF_BIN = process.env.TERRAFORM_BIN || "terraform";
const TF_DIR = path.resolve(__dirname, "..", "terraform");
const DATA_DIR = path.resolve(__dirname, "deployments");
const DB_FILE = path.join(DATA_DIR, "deployments.json");
const TOKEN_FILE = path.resolve(__dirname, "..", "secrets", "proxmox_api_token.txt");
const MAX_ACTIVE = Number(process.env.MAX_ACTIVE || 2); // the Proxmox host has 2 GB RAM
const FIRST_SLOT = 11; // slot n -> VM ID 200+n, IP 192.168.29.(50+n)  => 211 / .61
const LAST_SLOT = 40;
const NET_PREFIX = "192.168.29";

const GITHUB_RE = /^https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+?(\.git)?\/?$/;

fs.mkdirSync(DATA_DIR, { recursive: true });

// ---------------------------------------------------------------- storage ----
let db = [];
try { db = JSON.parse(fs.readFileSync(DB_FILE, "utf8")); } catch { db = []; }
// a job interrupted by a backend restart is marked as failed
for (const d of db) {
  if (["queued", "deploying", "destroying"].includes(d.status)) {
    d.status = "failed";
    d.error = "interrupted (backend restarted)";
  }
}
save();

function save() {
  fs.writeFileSync(DB_FILE, JSON.stringify(db, null, 2));
}
const logFile = (id) => path.join(DATA_DIR, `${id}.log`);
function appendLog(id, text) {
  fs.appendFileSync(logFile(id), text);
}

function getToken() {
  if (process.env.TF_VAR_proxmox_api_token) return process.env.TF_VAR_proxmox_api_token.trim();
  if (process.env.PROXMOX_API_TOKEN) return process.env.PROXMOX_API_TOKEN.trim();
  try { return fs.readFileSync(TOKEN_FILE, "utf8").trim(); } catch { return ""; }
}

// ------------------------------------------------------------- terraform ----
function runTerraform(args, { id, workspace } = {}) {
  return new Promise((resolve) => {
    const env = { ...process.env, TF_IN_AUTOMATION: "1", TF_VAR_proxmox_api_token: getToken() };
    if (workspace) env.TF_WORKSPACE = workspace;
    if (id) appendLog(id, `\n$ terraform ${args.join(" ")}\n`);
    let child;
    try {
      child = spawn(TF_BIN, args, { cwd: TF_DIR, env, windowsHide: true });
    } catch (e) {
      if (id) appendLog(id, `cannot start terraform: ${e.message}\n`);
      return resolve({ code: -1, out: "" });
    }
    let out = "";
    const onData = (buf) => {
      const s = buf.toString();
      out += s;
      if (id) appendLog(id, s);
    };
    child.stdout.on("data", onData);
    child.stderr.on("data", onData);
    child.on("error", (e) => {
      if (id) appendLog(id, `cannot start terraform (${TF_BIN}): ${e.message}\n`);
      resolve({ code: -1, out });
    });
    child.on("close", (code) => resolve({ code, out }));
  });
}

let initDone = fs.existsSync(path.join(TF_DIR, ".terraform"));
async function ensureInit(id) {
  if (initDone) return true;
  const r = await runTerraform(["init", "-input=false", "-no-color"], { id });
  initDone = r.code === 0;
  return initDone;
}

async function ensureWorkspace(ws, id) {
  const list = await runTerraform(["workspace", "list", "-no-color"], {});
  const exists = list.out.split(/\r?\n/).some((l) => l.replace("*", "").trim() === ws);
  if (exists) return true;
  const r = await runTerraform(["workspace", "new", "-no-color", ws], { id });
  // "workspace new" also selects it; go back to default so the CLI is not affected
  // (jobs pick their workspace with the TF_WORKSPACE environment variable)
  await runTerraform(["workspace", "select", "-no-color", "default"], {});
  return r.code === 0;
}

function varArgs(d) {
  return [
    `-var=repo_url=${d.repoUrl}`,
    `-var=app_name=${d.name}`,
    `-var=vm_id=${d.vmId}`,
    `-var=ip_suffix=${d.ipSuffix}`,
    `-var=app_port=${d.port || 0}`,
  ];
}

// ------------------------------------------------------- job queue (FIFO) ----
const queue = [];
let busy = false;
function enqueue(job) {
  queue.push(job);
  pump();
}
async function pump() {
  if (busy || queue.length === 0) return;
  busy = true;
  const job = queue.shift();
  try { await job(); } catch (e) { console.error(e); }
  busy = false;
  pump();
}

async function doDeploy(d) {
  d.status = "deploying"; d.startedAt = new Date().toISOString(); save();
  appendLog(d.id, `=== Deploy ${d.repoUrl} -> VM ${d.vmId} (${d.ip}) ===\n`);
  if (!(await ensureInit(d.id))) return fail(d, "terraform init failed");
  if (!(await ensureWorkspace(d.workspace, d.id))) return fail(d, "cannot create the Terraform workspace");
  const r = await runTerraform(
    ["apply", "-auto-approve", "-input=false", "-no-color", ...varArgs(d)],
    { id: d.id, workspace: d.workspace }
  );
  if (r.code !== 0) return fail(d, "terraform apply failed (see logs)");
  d.status = "running"; d.url = `http://${d.ip}`; d.finishedAt = new Date().toISOString(); d.error = null;
  save();
  appendLog(d.id, `\n=== Running: ${d.url} ===\n`);
}

async function doDestroy(d) {
  d.status = "destroying"; save();
  appendLog(d.id, `\n=== Destroy VM ${d.vmId} ===\n`);
  if (!(await ensureInit(d.id))) return fail(d, "terraform init failed");
  const r = await runTerraform(
    ["destroy", "-auto-approve", "-input=false", "-no-color", ...varArgs(d)],
    { id: d.id, workspace: d.workspace }
  );
  if (r.code !== 0) return fail(d, "terraform destroy failed (see logs)");
  // remove the now empty workspace (must not be the selected one)
  await runTerraform(["workspace", "delete", "-no-color", d.workspace], { id: d.id });
  d.status = "destroyed"; d.url = null; d.destroyedAt = new Date().toISOString(); save();
  appendLog(d.id, "\n=== Destroyed ===\n");
}

function fail(d, msg) {
  d.status = "failed"; d.error = msg; save();
  appendLog(d.id, `\n=== FAILED: ${msg} ===\n`);
}

// -------------------------------------------------------------------- API ----
const app = express();
app.use(express.json());
app.use(express.static(path.join(__dirname, "public")));

const isActive = (d) => d.status !== "destroyed";

app.get("/api/health", async (_req, res) => {
  const v = await runTerraform(["version", "-no-color"], {});
  res.json({
    terraform: v.code === 0 ? v.out.split(/\r?\n/)[0] : null,
    tokenConfigured: Boolean(getToken()),
    maxActive: MAX_ACTIVE,
    queueLength: queue.length + (busy ? 1 : 0),
  });
});

app.get("/api/deployments", (_req, res) => {
  res.json([...db].reverse());
});

app.post("/api/deployments", (req, res) => {
  const repoUrl = String(req.body.repoUrl || "").trim();
  const port = Number(req.body.port || 0);
  if (!GITHUB_RE.test(repoUrl)) {
    return res.status(400).json({ error: "Enter a public GitHub URL like https://github.com/owner/repo" });
  }
  if (!Number.isInteger(port) || port < 0 || port > 65535) {
    return res.status(400).json({ error: "Invalid port" });
  }
  if (!getToken()) {
    return res.status(500).json({ error: "Proxmox API token not configured on the server (see README)" });
  }
  if (db.filter(isActive).length >= MAX_ACTIVE) {
    return res.status(409).json({ error: `Limit reached: ${MAX_ACTIVE} apps at a time (2 GB RAM on the Proxmox host). Destroy one first.` });
  }
  const used = new Set(db.filter(isActive).map((d) => d.slot));
  let slot = FIRST_SLOT;
  while (used.has(slot) && slot <= LAST_SLOT) slot++;
  if (slot > LAST_SLOT) return res.status(409).json({ error: "No free IP/VM ID left" });

  const id = crypto.randomBytes(3).toString("hex");
  const repoName = repoUrl.replace(/\/$/, "").replace(/\.git$/, "").split("/").pop()
    .toLowerCase().replace(/[^a-z0-9-]/g, "-").replace(/-+/g, "-").replace(/^-|-$/g, "").slice(0, 20) || "app";
  const d = {
    id,
    repoUrl,
    name: `${repoName}-${id}`,
    port,
    slot,
    vmId: 200 + slot,
    ipSuffix: 50 + slot,
    ip: `${NET_PREFIX}.${50 + slot}`,
    workspace: `dep-${id}`,
    status: "queued",
    url: null,
    error: null,
    createdAt: new Date().toISOString(),
  };
  db.push(d); save();
  fs.writeFileSync(logFile(id), "");
  enqueue(() => doDeploy(d));
  res.status(201).json(d);
});

app.get("/api/deployments/:id/log", (req, res) => {
  const d = db.find((x) => x.id === req.params.id);
  if (!d) return res.status(404).send("not found");
  res.type("text/plain");
  try { res.send(fs.readFileSync(logFile(d.id), "utf8")); } catch { res.send(""); }
});

app.delete("/api/deployments/:id", (req, res) => {
  const d = db.find((x) => x.id === req.params.id);
  if (!d) return res.status(404).json({ error: "not found" });
  if (["queued", "deploying", "destroying"].includes(d.status)) {
    return res.status(409).json({ error: `Wait: the deployment is ${d.status}` });
  }
  if (d.status === "destroyed") return res.status(409).json({ error: "Already destroyed" });
  d.status = "queued"; save();
  enqueue(() => doDestroy(d));
  res.json(d);
});

app.listen(PORT, () => {
  console.log(`Mini-PaaS running on http://localhost:${PORT}`);
  console.log(`Terraform dir: ${TF_DIR}`);
  if (!getToken()) console.log(`WARNING: no API token. Put it in ${TOKEN_FILE} or set TF_VAR_proxmox_api_token.`);
});
