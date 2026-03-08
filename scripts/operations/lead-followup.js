#!/usr/bin/env node
// ============================================================================
// lead-followup.js -- Probe Lead Outreach Drafter
// ============================================================================
// Checks the probe-leads Firestore collection for new leads that have not
// been contacted. Drafts outreach emails via the agent gateway and saves
// the draft to Firestore for human review before sending.
//
// Features:
//   - Fetches new probe-leads from Firestore (no followupDraft yet)
//   - Uses scan metadata (grade, score, vulnerabilities) for personalization
//   - Generates email draft via probe agent (context-aware)
//   - Saves draft back to Firestore (probe-leads/{id}.followupDraft)
//   - Does NOT auto-send -- boss reviews and approves
//
// Cost: ~1 LLM call per new lead (0 when no new leads)
// Schedule: every 6h recommended (e.g. 03/09/15/21)
// ============================================================================

var fs = require("fs");
var path = require("path");
var https = require("https");
var http = require("http");
var crypto = require("crypto");

// --- Config ---
var OPENCLAW_HOME = process.env.OPENCLAW_HOME || path.join(process.env.HOME || process.env.USERPROFILE, ".openclaw");
var SECRETS_DIR = path.join(OPENCLAW_HOME, "secrets");
var SERVICE_ACCOUNT_FILE = path.join(SECRETS_DIR, "service-account.json");
var FIREBASE_PROJECT = process.env.FIREBASE_PROJECT || "ultra-lab-tw";
var GATEWAY_PORT = process.env.GATEWAY_PORT || "18789";
var GATEWAY_URL = "http://127.0.0.1:" + GATEWAY_PORT;
var MAX_LEADS_PER_RUN = 3;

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

function httpRequest(url, options, body) {
  var parsed = new URL(url);
  return new Promise(function(resolve, reject) {
    var req = http.request({
      hostname: parsed.hostname,
      port: parsed.port,
      path: parsed.pathname,
      method: options.method || "GET",
      headers: options.headers || {},
    }, function(res) {
      var data = "";
      res.on("data", function(chunk) { data += chunk; });
      res.on("end", function() {
        try { resolve({ status: res.statusCode, data: JSON.parse(data) }); }
        catch (e) { resolve({ status: res.statusCode, data: data }); }
      });
    });
    req.on("error", reject);
    req.setTimeout(45000, function() { req.destroy(); reject(new Error("Timeout")); });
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

// --- Firestore helpers ---
async function fetchNewLeads(token) {
  var res = await httpsRequest({
    hostname: "firestore.googleapis.com",
    path: "/v1/projects/" + FIREBASE_PROJECT + "/databases/(default)/documents/probe-leads?pageSize=20",
    method: "GET",
    headers: { Authorization: "Bearer " + token },
  });
  if (!res.data.documents) return [];
  return res.data.documents
    .map(function(doc) {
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
      function getMap(key) {
        if (!f[key] || !f[key].mapValue) return {};
        var fields = f[key].mapValue.fields || {};
        var result = {};
        Object.keys(fields).forEach(function(k) {
          var v = fields[k];
          result[k] = v.stringValue || v.integerValue || v.doubleValue || v.booleanValue || null;
        });
        return result;
      }
      return {
        id: doc.name.split("/").pop(),
        docPath: doc.name,
        email: getVal("email") || "",
        scanType: getVal("scanType") || "unknown",
        scanCount: getVal("scanCount") || 1,
        createdAt: getVal("createdAt"),
        metadata: getMap("metadata"),
        followupDraft: getVal("followupDraft"),
      };
    })
    .filter(function(lead) { return !lead.followupDraft && lead.email; });
}

async function saveDraftToFirestore(token, docPath, draft) {
  var body = JSON.stringify({
    fields: {
      followupDraft: {
        mapValue: {
          fields: {
            subject: { stringValue: draft.subject },
            body: { stringValue: draft.body },
            generatedAt: { stringValue: new Date().toISOString() },
            status: { stringValue: "pending_review" },
          },
        },
      },
    },
  });
  var docName = docPath.startsWith("projects/") ? docPath
    : "projects/" + FIREBASE_PROJECT + "/databases/(default)/documents/" + docPath;
  var res = await httpsRequest({
    hostname: "firestore.googleapis.com",
    path: "/v1/" + docName + "?updateMask.fieldPaths=followupDraft",
    method: "PATCH",
    headers: {
      Authorization: "Bearer " + token,
      "Content-Type": "application/json",
    },
  }, body);
  return res.status === 200;
}

// --- LLM draft generation ---
async function generateEmailDraft(lead) {
  var grade = lead.metadata.grade || "Unknown";
  var score = lead.metadata.score || "N/A";
  var vulnCount = lead.metadata.vulnerabilityCount || lead.metadata.vulnCount || "0";
  var scanLabel = lead.scanType === "url" ? "website" : "AI prompt";

  var prompt = "You are UltraProbe outreach specialist. A potential lead just scanned their "
    + scanLabel + " using our free AI security scanner.\n\n"
    + "Lead info:\n"
    + "- Email: " + lead.email + "\n"
    + "- Scan type: " + lead.scanType + "\n"
    + "- Security grade: " + grade + "\n"
    + "- Score: " + score + "/100\n"
    + "- Vulnerabilities found: " + vulnCount + "\n\n"
    + "Write a personalized follow-up email with:\n"
    + "1. Subject line (compelling, not spammy)\n"
    + "2. Body (3-4 paragraphs):\n"
    + "   - Reference their specific scan results (grade, vulnerabilities)\n"
    + "   - Explain what the risks mean in practical terms\n"
    + "   - Offer a free 15-min consultation to discuss remediation\n"
    + "   - Keep it professional but approachable\n\n"
    + "Format your response exactly as:\n"
    + "SUBJECT: [subject line here]\n"
    + "BODY:\n"
    + "[email body here]\n\n"
    + "Do not include greetings like Dear [Name]. Start with Hi there or similar.";

  var res = await httpRequest(GATEWAY_URL + "/api/chat", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
  }, JSON.stringify({ agent: "probe", message: prompt }));

  if (!res.data.response) {
    warn("Empty response from gateway");
    return null;
  }

  var text = res.data.response;
  var subjectMatch = text.match(/SUBJECT:\s*(.+)/i);
  var bodyMatch = text.match(/BODY:\s*([\s\S]+)/i);

  if (!subjectMatch || !bodyMatch) {
    warn("Could not parse email draft format");
    return { subject: "Your AI Security Scan Results", body: text };
  }

  return {
    subject: subjectMatch[1].trim(),
    body: bodyMatch[1].trim(),
  };
}

// --- Main ---
async function main() {
  log("Lead followup starting...");

  if (!fs.existsSync(SERVICE_ACCOUNT_FILE)) {
    errLog("Service account not found: " + SERVICE_ACCOUNT_FILE);
    process.exit(1);
  }

  var sa = JSON.parse(fs.readFileSync(SERVICE_ACCOUNT_FILE, "utf8"));
  log("Using service account: " + sa.client_email);

  var token = await getAccessToken(sa);
  log("Authentication successful");

  var newLeads = await fetchNewLeads(token);
  log("Found " + newLeads.length + " lead(s) without followup draft");

  if (newLeads.length === 0) { log("No new leads to process"); return; }

  var toProcess = newLeads.slice(0, MAX_LEADS_PER_RUN);
  var drafted = 0;

  for (var i = 0; i < toProcess.length; i++) {
    var lead = toProcess[i];
    log("Processing lead: " + lead.email + " (" + lead.scanType + ", grade: " + (lead.metadata.grade || "?") + ")");

    try {
      var draft = await generateEmailDraft(lead);
      if (!draft) { warn("Failed to generate draft for " + lead.email); continue; }

      log("Draft generated -- Subject: " + draft.subject);

      var saved = await saveDraftToFirestore(token, lead.docPath, draft);
      if (saved) { log("Draft saved to Firestore for " + lead.email); drafted++; }
      else { warn("Failed to save draft for " + lead.email); }
    } catch (e) {
      warn("Error processing " + lead.email + ": " + e.message);
    }
  }

  log("=== Lead followup complete. " + drafted + "/" + toProcess.length + " draft(s) saved for review ===");
}

main().catch(function(e) { errLog("Fatal: " + e.message); process.exit(1); });
