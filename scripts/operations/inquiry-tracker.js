#!/usr/bin/env node
// ============================================================================
// inquiry-tracker.js -- Firestore Inquiry Status Tracker
// ============================================================================
// Checks Firebase Firestore inquiries collection, flags stale entries (>24h
// without response), and sends a Telegram alert to the boss.
//
// Features:
//   - Reads inquiries from Firestore via REST API (no SDK dependency)
//   - Flags stale inquiries (>24h since creation, no response)
//   - Sends TG alert only when stale inquiries exist
//   - Writes INQUIRY-STATUS.md to all agent workspaces
//   - Uses service account JSON for authentication
//
// Cost: 0 (pure Firestore reads + TG HTTP)
// Schedule: every 6h recommended (e.g. 00/06/12/18)
// ============================================================================

var fs = require("fs");
var path = require("path");
var https = require("https");
var crypto = require("crypto");

// --- Config ---
var OPENCLAW_HOME = process.env.OPENCLAW_HOME || path.join(process.env.HOME || process.env.USERPROFILE, ".openclaw");
var SECRETS_DIR = path.join(OPENCLAW_HOME, "secrets");
var SERVICE_ACCOUNT_FILE = path.join(SECRETS_DIR, "service-account.json");
var FIREBASE_PROJECT = process.env.FIREBASE_PROJECT || "ultra-lab-tw";
var TG_BOT_TOKEN = process.env.TG_BOT_TOKEN || "";
var TG_CHAT_ID = process.env.TG_CHAT_ID || "";
var STALE_THRESHOLD_HOURS = 24;

var WORKSPACES = ["main", "mindthread", "probe", "advisor"].map(function(name) {
  return path.join(OPENCLAW_HOME, "workspaces", name);
});

function log(msg) { console.log("[" + new Date().toISOString() + "] " + msg); }
function warn(msg) { console.warn("[" + new Date().toISOString() + "] WARN: " + msg); }
function errLog(msg) { console.error("[" + new Date().toISOString() + "] ERROR: " + msg); }

function httpsRequest(options, body) {
  return new Promise(function(resolve, reject) {
    var req = https.request(options, function(res) {
      var data = "";
      res.on("data", function(chunk) { data += chunk; });
      res.on("end", function() {
        try { resolve({ status: res.statusCode, data: JSON.parse(data) }); }
        catch (e) { resolve({ status: res.statusCode, data: data }); }
      });
    });
    req.on("error", reject);
    if (body) req.write(body);
    req.end();
  });
}

function base64url(buf) {
  return buf.toString("base64").replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

function createJWT(sa) {
  var now = Math.floor(Date.now() / 1000);
  var header = { alg: "RS256", typ: "JWT" };
  var payload = {
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/datastore",
    aud: "https://oauth2.googleapis.com/token",
    iat: now, exp: now + 3600,
  };
  var segments = [
    base64url(Buffer.from(JSON.stringify(header))),
    base64url(Buffer.from(JSON.stringify(payload))),
  ];
  var sign = crypto.createSign("RSA-SHA256");
  sign.update(segments.join("."));
  segments.push(base64url(sign.sign(sa.private_key)));
  return segments.join(".");
}

async function getAccessToken(sa) {
  var jwt = createJWT(sa);
  var body = new URLSearchParams({
    grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
    assertion: jwt,
  }).toString();
  var res = await httpsRequest({
    hostname: "oauth2.googleapis.com", path: "/token", method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
  }, body);
  if (res.data.access_token) return res.data.access_token;
  throw new Error("Failed to get access token: " + JSON.stringify(res.data));
}

async function fetchInquiries(token) {
  var res = await httpsRequest({
    hostname: "firestore.googleapis.com",
    path: "/v1/projects/" + FIREBASE_PROJECT + "/databases/(default)/documents/inquiries?pageSize=50",
    method: "GET",
    headers: { Authorization: "Bearer " + token },
  });
  if (!res.data.documents) return [];
  return res.data.documents.map(function(doc) {
    var f = doc.fields || {};
    function getVal(key) {
      if (!f[key]) return null;
      var v = f[key];
      if (v.stringValue !== undefined) return v.stringValue;
      if (v.integerValue !== undefined) return v.integerValue;
      if (v.booleanValue !== undefined) return v.booleanValue;
      if (v.timestampValue !== undefined) return v.timestampValue;
      if (v.doubleValue !== undefined) return v.doubleValue;
      return null;
    }
    return {
      id: doc.name.split("/").pop(),
      name: getVal("name") || "-",
      email: getVal("email") || "-",
      phone: getVal("phone") || "-",
      service: getVal("service") || "-",
      message: getVal("message") || "-",
      source: getVal("source") || "-",
      createdAt: getVal("createdAt"),
      responded: getVal("responded") || getVal("status") === "responded",
    };
  });
}

async function sendTelegramAlert(message) {
  if (!TG_BOT_TOKEN || !TG_CHAT_ID) {
    warn("TG_BOT_TOKEN or TG_CHAT_ID not set, skipping Telegram alert");
    return;
  }
  var body = JSON.stringify({ chat_id: TG_CHAT_ID, text: message, parse_mode: "Markdown" });
  await httpsRequest({
    hostname: "api.telegram.org",
    path: "/bot" + TG_BOT_TOKEN + "/sendMessage",
    method: "POST",
    headers: { "Content-Type": "application/json" },
  }, body);
}

function generateReport(inquiries, staleInquiries) {
  var now = new Date();
  var rpt = [
    "# INQUIRY-STATUS",
    "> Auto-generated: " + now.toISOString(),
    "",
    "## Summary",
    "- Total inquiries (recent 50): " + inquiries.length,
    "- Stale (>24h, no response): **" + staleInquiries.length + "**",
    "",
  ];
  if (staleInquiries.length > 0) {
    rpt.push("## Stale Inquiries (Action Required)", "");
    staleInquiries.forEach(function(inq, i) {
      var age = Math.round((now - new Date(inq.createdAt)) / 3600000);
      rpt.push("### " + (i+1) + ". " + inq.name + " (" + inq.email + ")");
      rpt.push("- Source: " + inq.source);
      rpt.push("- Service: " + inq.service);
      rpt.push("- Age: " + age + "h");
      rpt.push("- Message: " + (inq.message || "").substring(0, 150));
      rpt.push("");
    });
  }
  rpt.push("## Recent Inquiries", "",
    "| # | Name | Email | Source | Age |",
    "|---|------|-------|--------|-----|");
  inquiries.slice(0, 15).forEach(function(inq, i) {
    var age = inq.createdAt ? Math.round((now - new Date(inq.createdAt)) / 3600000) + "h" : "?";
    var status = inq.responded ? "done" : (staleInquiries.indexOf(inq) >= 0 ? "STALE" : "new");
    rpt.push("| " + (i+1) + " | " + inq.name + " | " + inq.email + " | " + inq.source + " | " + age + " (" + status + ") |");
  });
  return rpt.join("\n");
}

async function main() {
  log("Inquiry tracker starting...");

  if (!fs.existsSync(SERVICE_ACCOUNT_FILE)) {
    errLog("Service account not found: " + SERVICE_ACCOUNT_FILE);
    process.exit(1);
  }

  var sa = JSON.parse(fs.readFileSync(SERVICE_ACCOUNT_FILE, "utf8"));
  log("Using service account: " + sa.client_email);

  var token = await getAccessToken(sa);
  log("Authentication successful");

  var inquiries = await fetchInquiries(token);
  log("Fetched " + inquiries.length + " inquiries");

  if (inquiries.length === 0) { log("No inquiries found"); return; }

  var now = new Date();
  var staleThreshold = STALE_THRESHOLD_HOURS * 3600000;
  var staleInquiries = inquiries.filter(function(inq) {
    if (inq.responded || !inq.createdAt) return false;
    return (now - new Date(inq.createdAt)) > staleThreshold;
  });

  log("Found " + staleInquiries.length + " stale inquiries (>" + STALE_THRESHOLD_HOURS + "h)");

  var report = generateReport(inquiries, staleInquiries);

  // Write INQUIRY-STATUS.md to all workspaces
  var written = 0;
  for (var ws of WORKSPACES) {
    var outFile = path.join(ws, "INQUIRY-STATUS.md");
    try {
      if (fs.existsSync(ws)) { fs.writeFileSync(outFile, report, "utf8"); written++; }
    } catch (e) { warn("Failed to write " + outFile + ": " + e.message); }
  }
  log("Wrote INQUIRY-STATUS.md to " + written + " workspace(s)");

  if (staleInquiries.length > 0) {
    var alertLines = ["*Inquiry Alert*: " + staleInquiries.length + " stale inquiry(ies)", ""];
    staleInquiries.slice(0, 5).forEach(function(inq, i) {
      var age = Math.round((now - new Date(inq.createdAt)) / 3600000);
      alertLines.push((i+1) + ". *" + inq.name + "* (" + inq.email + ") -- " + age + "h ago");
      alertLines.push("   Service: " + inq.service);
    });
    if (staleInquiries.length > 5) alertLines.push("...and " + (staleInquiries.length - 5) + " more");
    await sendTelegramAlert(alertLines.join("\n"));
    log("Telegram alert sent");
  } else {
    log("No stale inquiries, no alert needed");
  }

  log("Inquiry tracker complete");
}

main().catch(function(e) { errLog("Fatal: " + e.message); process.exit(1); });
