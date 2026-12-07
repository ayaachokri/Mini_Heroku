const $ = (s) => document.querySelector(s);
let openLogId = null;

function esc(s) {
  return String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

async function api(method, url, body) {
  const r = await fetch(url, {
    method,
    headers: body ? { "Content-Type": "application/json" } : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = r.headers.get("content-type")?.includes("json") ? await r.json() : await r.text();
  if (!r.ok) throw new Error(data.error || data || r.statusText);
  return data;
}

async function loadHealth() {
  const el = $("#health");
  try {
    const h = await api("GET", "/api/health");
    const ok = h.terraform && h.tokenConfigured;
    el.className = "health " + (ok ? "ok" : "bad");
    el.textContent = !h.terraform ? "Terraform not found"
      : !h.tokenConfigured ? "API token missing"
      : `${h.terraform} · token OK`;
  } catch {
    el.className = "health bad"; el.textContent = "server offline";
  }
}

function row(d) {
  const busy = ["queued", "deploying", "destroying"].includes(d.status);
  const url = d.url ? `<a href="${esc(d.url)}" target="_blank" rel="noopener">${esc(d.url)}</a>` : (d.error ? `<span class="repo">${esc(d.error)}</span>` : "—");
  const destroyBtn = d.status === "running" || d.status === "failed"
    ? `<button class="small danger" data-destroy="${esc(d.id)}">Destroy</button>` : "";
  return `<tr>
    <td><strong>${esc(d.name)}</strong><div class="repo">${esc(d.repoUrl)}</div></td>
    <td>${esc(d.vmId)}<div class="repo">${esc(d.ip)}</div></td>
    <td><span class="badge ${esc(d.status)} ${busy ? "spin" : ""}">${esc(d.status)}</span></td>
    <td>${url}</td>
    <td class="actions"><button class="small ghost" data-log="${esc(d.id)}" data-name="${esc(d.name)}">Logs</button>${destroyBtn}</td>
  </tr>`;
}

async function loadDeployments() {
  try {
    const list = await api("GET", "/api/deployments");
    $("#rows").innerHTML = list.length ? list.map(row).join("") : `<tr><td colspan="5" class="empty">No deployment yet</td></tr>`;
  } catch { /* server offline, health badge shows it */ }
}

async function loadLog() {
  if (!openLogId) return;
  const pre = $("#log");
  const atBottom = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 30;
  try {
    pre.textContent = await api("GET", `/api/deployments/${openLogId}/log`) || "(no output yet)";
    if (atBottom) pre.scrollTop = pre.scrollHeight;
  } catch (e) { pre.textContent = e.message; }
}

$("#deploy-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const msg = $("#form-msg"), btn = $("#deploy-btn");
  btn.disabled = true; msg.className = "msg"; msg.textContent = "Sending…";
  try {
    const d = await api("POST", "/api/deployments", {
      repoUrl: $("#repo").value.trim(),
      port: $("#port").value ? Number($("#port").value) : 0,
    });
    msg.className = "msg ok";
    msg.textContent = `Deployment ${d.name} queued → VM ${d.vmId}, future URL http://${d.ip}`;
    $("#repo").value = "";
    openLog(d.id, d.name);
    loadDeployments();
  } catch (err) {
    msg.className = "msg err"; msg.textContent = err.message;
  } finally { btn.disabled = false; }
});

function openLog(id, name) {
  openLogId = id;
  $("#log-title").textContent = name;
  $("#log-card").hidden = false;
  $("#log").textContent = "loading…";
  loadLog();
  $("#log-card").scrollIntoView({ behavior: "smooth" });
}

$("#rows").addEventListener("click", async (e) => {
  const t = e.target;
  if (t.dataset.log) openLog(t.dataset.log, t.dataset.name);
  if (t.dataset.destroy) {
    if (!confirm("Destroy this VM and its application?")) return;
    t.disabled = true;
    try { await api("DELETE", `/api/deployments/${t.dataset.destroy}`); openLog(t.dataset.destroy, "destroy"); }
    catch (err) { alert(err.message); }
    loadDeployments();
  }
});

$("#log-close").addEventListener("click", () => { openLogId = null; $("#log-card").hidden = true; });

loadHealth();
loadDeployments();
setInterval(loadDeployments, 3000);
setInterval(loadLog, 2000);
setInterval(loadHealth, 30000);
