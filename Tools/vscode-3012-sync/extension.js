"use strict";

const vscode = require("vscode");
const http = require("http");
const net = require("net");
const tls = require("tls");
const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const os = require("os");
const { spawn } = require("child_process");
const { makeSyncReview, syncHasDirtyDocuments, normalizeFsPath } = require("./sync_review");

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const SECRET_STORAGE_KEY = "3012sync.permanentKey";
const MAX_WS_MESSAGE = 16 * 1024 * 1024;
const MAX_WS_HEADER_BYTES = 16384;
const MAX_LAN_CLIENTS = 8;
const MAX_PIN_FAILURES = 5;
const IP_AUTH_WINDOW_MS = 60000;
const IP_AUTH_MAX_FAILS = 5;
const IP_AUTH_BLOCK_MS = 60000;
const IGNORED_NAMES = new Set([
  ".git",
  "node_modules",
  ".next",
  "dist",
  "build",
  ".DS_Store",
  "__pycache__",
  ".venv",
  ".build",
  ".idea"
]);

function deriveRoomID(secret) {
  return crypto
    .createHash("sha256")
    .update("3012-room-v1:" + String(secret || "").trim(), "utf8")
    .digest("hex");
}

function deriveAESKey(secret) {
  return crypto
    .createHash("sha256")
    .update("3012-e2ee-v1:" + String(secret || "").trim(), "utf8")
    .digest();
}

function encryptE2EE(obj, key32) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", key32, iv);
  const pt = Buffer.from(JSON.stringify(obj), "utf8");
  const ct = Buffer.concat([cipher.update(pt), cipher.final()]);
  const tag = cipher.getAuthTag();
  return Buffer.concat([iv, ct, tag]).toString("base64");
}

function decryptE2EE(b64, key32) {
  const buf = Buffer.from(String(b64 || ""), "base64");
  if (buf.length < 28) return null;
  const iv = buf.subarray(0, 12);
  const tag = buf.subarray(buf.length - 16);
  const ct = buf.subarray(12, buf.length - 16);
  const decipher = crypto.createDecipheriv("aes-256-gcm", key32, iv);
  decipher.setAuthTag(tag);
  const pt = Buffer.concat([decipher.update(ct), decipher.final()]);
  return JSON.parse(pt.toString("utf8"));
}

function randomPermanentKey() {
  return "k3012_" + crypto.randomBytes(12).toString("base64url");
}

function randomPin6() {
  return String(crypto.randomInt(100000, 1000000));
}

function constantTimeTokenMatch(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || !a || !b) return false;
  const ha = crypto.createHash("sha256").update(a, "utf8").digest();
  const hb = crypto.createHash("sha256").update(b, "utf8").digest();
  return crypto.timingSafeEqual(ha, hb);
}

function decodeCappedUtf8(chunks, truncated) {
  let buf = chunks.length > 0 ? Buffer.concat(chunks) : Buffer.alloc(0);
  if (truncated && buf.length > 0) {
    let trim = 0;
    const maxBack = Math.min(3, buf.length);
    for (let k = 1; k <= maxBack; k++) {
      const b = buf[buf.length - k];
      if ((b & 0x80) === 0) break;
      if ((b & 0xC0) === 0xC0) {
        const expected = (b & 0xE0) === 0xC0 ? 2 : (b & 0xF0) === 0xE0 ? 3 : (b & 0xF8) === 0xF0 ? 4 : 0;
        if (expected > 0 && k < expected) trim = k;
        break;
      }
    }
    if (trim > 0) buf = buf.subarray(0, buf.length - trim);
  }
  return buf.toString("utf8");
}

function getLanIP() {
  const nets = os.networkInterfaces();
  for (const list of Object.values(nets)) {
    for (const info of list || []) {
      if (info.family === "IPv4" && !info.internal) {
        return info.address;
      }
    }
  }
  return "127.0.0.1";
}

function isTextBuffer(buf) {
  const sample = buf.subarray(0, Math.min(buf.length, 4096));
  for (let i = 0; i < sample.length; i++) {
    if (sample[i] === 0) return false;
  }
  return true;
}

function encodeWsFrame(opcode, payloadBuf, masked) {
  const len = payloadBuf.length;
  const maskBit = masked ? 0x80 : 0x00;
  let header;
  if (len < 126) {
    header = Buffer.from([0x80 | opcode, maskBit | len]);
  } else if (len < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x80 | opcode;
    header[1] = maskBit | 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x80 | opcode;
    header[1] = maskBit | 127;
    header.writeBigUInt64BE(BigInt(len), 2);
  }
  if (!masked) return Buffer.concat([header, payloadBuf]);
  const mask = crypto.randomBytes(4);
  const body = Buffer.allocUnsafe(len);
  for (let i = 0; i < len; i++) body[i] = payloadBuf[i] ^ mask[i & 3];
  return Buffer.concat([header, mask, body]);
}

function attachWsDecoder(socket, onMessage, onClose, isClient = false, requireMasked = false) {
  let buf = Buffer.alloc(0);
  let collecting = false;
  let frags = [];
  let fragLen = 0;
  let ended = false;

  function fireClose() {
    if (ended) return;
    ended = true;
    onClose();
  }

  function dispatchMessage(data) {
    try {
      Promise.resolve(onMessage(data)).catch(() => {});
    } catch {}
  }

  socket.on("data", (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    while (buf.length >= 2) {
      const b1 = buf[0];
      const b2 = buf[1];
      const fin = (b1 & 0x80) !== 0;
      const opcode = b1 & 0x0f;
      const masked = (b2 & 0x80) !== 0;
      if (requireMasked && !masked) {
        try { socket.write(encodeWsFrame(0x8, Buffer.from([0x03, 0xea]), isClient)); } catch {}
        try { socket.destroy(); } catch {}
        fireClose();
        return;
      }
      let payloadLen = b2 & 0x7f;
      let offset = 2;
      if (payloadLen === 126) {
        if (buf.length < 4) return;
        payloadLen = buf.readUInt16BE(2);
        offset = 4;
      } else if (payloadLen === 127) {
        if (buf.length < 10) return;
        payloadLen = Number(buf.readBigUInt64BE(2));
        offset = 10;
      }
      if (payloadLen > MAX_WS_MESSAGE) {
        socket.destroy();
        fireClose();
        return;
      }
      const maskSize = masked ? 4 : 0;
      if (buf.length < offset + maskSize + payloadLen) return;
      const mask = masked ? buf.subarray(offset, offset + 4) : null;
      let payload = buf.subarray(offset + maskSize, offset + maskSize + payloadLen);
      buf = buf.subarray(offset + maskSize + payloadLen);
      if (mask) {
        const dec = Buffer.allocUnsafe(payload.length);
        for (let i = 0; i < payload.length; i++) dec[i] = payload[i] ^ mask[i & 3];
        payload = dec;
      }

      if (opcode === 0x8) {
        try { socket.destroy(); } catch {}
        fireClose();
        return;
      }
      if (opcode === 0x9) {
        try {
          socket.write(encodeWsFrame(0x0a, payload.subarray(0, 125), isClient));
        } catch {}
        continue;
      }
      if (opcode === 0x0a) continue;

      if (opcode === 0x1 || opcode === 0x2) {
        frags = [payload];
        fragLen = payload.length;
        collecting = !fin;
        if (fin) dispatchMessage(Buffer.concat(frags));
      } else if (opcode === 0x0 && collecting) {
        fragLen += payload.length;
        if (fragLen > MAX_WS_MESSAGE) {
          socket.destroy();
          fireClose();
          return;
        }
        frags.push(payload);
        if (fin) {
          collecting = false;
          dispatchMessage(Buffer.concat(frags));
        }
      }
    }
  });
  socket.on("end", () => { try { socket.destroy(); } catch {} });
  socket.on("close", fireClose);
  socket.on("error", fireClose);
}

class SyncController {
  constructor(context) {
    this.context = context;
    this.output = vscode.window.createOutputChannel("3012 Mobile Sync");
    this.statusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 120);
    this.statusBar.command = "3012sync.menu";
    this.statusBar.show();

    this.clientId = "vsc-" + crypto.randomBytes(6).toString("hex");
    this.permanentKey = "";
    this.quickPin = "";
    this.relayReady = false;
    this.peerOnline = false;
    this.lanServer = null;
    this.lanPort = 30120;
    this.lanClients = new Set();
    this.pinFailedAttempts = 0;
    this.lanAuthFailures = new Map();
    this.relayWorkers = [];
    this.suppressed = new Map();
    this.changeTimers = new Map();
    this.disposables = [];
    this.active = false;
  }

  getRoot() {
    const folders = vscode.workspace.workspaceFolders;
    if (!folders || folders.length === 0) return "";
    return folders[0].uri.fsPath;
  }

  cfg() {
    return vscode.workspace.getConfiguration("3012sync");
  }

  relayUrl() {
    return String(this.cfg().get("relayUrl", "wss://build.kaydus.xyz/v1/sync") || "wss://build.kaydus.xyz/v1/sync").trim();
  }

  autoSaveIncoming() {
    return Boolean(this.cfg().get("autoSaveIncomingEdits", true));
  }

  suppressEcho(rel) {
    this.suppressed.set(rel, Date.now() + 1200);
  }

  isSuppressed(rel) {
    const exp = this.suppressed.get(rel);
    if (!exp) return false;
    if (Date.now() > exp) {
      this.suppressed.delete(rel);
      return false;
    }
    return true;
  }

  safeResolve(relPath) {
    const root = this.getRoot();
    if (!root || typeof relPath !== "string" || relPath.includes("\0")) return null;
    const clean = relPath.replace(/\\/g, "/").replace(/^\/+/, "");
    if (!clean) return null;
    const parts = clean.split("/");
    if (parts.some((s) => {
      if (!s || s === "." || s === ".." || s.includes(":")) return true;
      const norm = s.toLowerCase().replace(/[. ]+$/, "");
      return !norm || norm === ".git" || norm === ".3012" || norm === ".3012meta";
    })) {
      return null;
    }
    let realRoot;
    try {
      realRoot = fs.realpathSync(root);
    } catch {
      return null;
    }
    const rootPrefix = realRoot.endsWith(path.sep) ? realRoot : realRoot + path.sep;
    const abs = path.resolve(realRoot, ...parts);
    const inside = process.platform === "win32"
      ? abs.toLowerCase().startsWith(rootPrefix.toLowerCase())
      : abs.startsWith(rootPrefix);
    if (!inside) return null;
    let current = realRoot;
    for (const part of parts) {
      current = path.join(current, part);
      try {
        if (fs.lstatSync(current).isSymbolicLink()) return null;
      } catch (err) {
        if (err && err.code !== "ENOENT") return null;
      }
    }
    return abs;
  }

  relPathForFs(fsPath) {
    const root = this.getRoot();
    if (!root) return null;
    const rel = path.relative(root, fsPath).split(path.sep).join("/");
    if (!rel || rel.startsWith("..") || path.isAbsolute(rel)) return null;
    const parts = rel.split("/");
    if (parts.some((p) => IGNORED_NAMES.has(p) || p.startsWith(".3012"))) return null;
    return rel;
  }

  collectSnapshot() {
    const root = this.getRoot();
    const out = {};
    if (!root) return out;

    const walk = (dir, base) => {
      let entries = [];
      try {
        entries = fs.readdirSync(dir, { withFileTypes: true });
      } catch {
        return;
      }
      for (const entry of entries) {
        if (IGNORED_NAMES.has(entry.name) || entry.name.startsWith(".3012")) continue;
        if (entry.isSymbolicLink()) continue;
        const rel = base ? `${base}/${entry.name}` : entry.name;
        const full = path.join(dir, entry.name);
        if (entry.isDirectory()) {
          walk(full, rel);
        } else if (entry.isFile()) {
          try {
            const st = fs.lstatSync(full);
            if (st.isSymbolicLink() || !st.isFile() || st.size > 512 * 1024) continue;
            const buf = fs.readFileSync(full);
            if (isTextBuffer(buf)) out[rel] = buf.toString("utf8");
          } catch {}
        }
      }
    };
    walk(root, "");

    // Overlay unsaved open editor buffers so phone sees latest live edits even before Cmd+S
    for (const doc of vscode.workspace.textDocuments) {
      if (doc.uri.scheme !== "file" || !doc.isDirty) continue;
      const rel = this.relPathForFs(doc.uri.fsPath);
      if (!rel || !this.safeResolve(rel)) continue;
      const text = doc.getText();
      if (Buffer.byteLength(text, "utf8") <= 512 * 1024) {
        out[rel] = text;
      }
    }
    return out;
  }

  refreshPeerOnline() {
    this.peerOnline = this.relayWorkers.some((w) => w.peerOnline);
  }

  updateStatusBar() {
    if (!this.active) {
      this.statusBar.text = "$(plug) 3012 Sync";
      this.statusBar.tooltip = "Bấm để kết nối & đồng bộ 2 chiều với 3012 trên iPhone/iPad";
      return;
    }
    const hasLanPeer = Array.from(this.lanClients).some((c) => c.authenticated);
    if (this.peerOnline || hasLanPeer) {
      this.statusBar.text = "$(check) 3012 Sync Live";
      this.statusBar.tooltip = `Đã kết nối với 3012 iOS • Relay: ${this.relayUrl()}`;
    } else if (this.quickPin) {
      this.statusBar.text = `$(key) 3012 PIN: ${this.quickPin}`;
      this.statusBar.tooltip = `Nhập PIN ${this.quickPin} trong app 3012 (tự nhớ khóa vĩnh viễn)`;
    } else if (this.relayReady) {
      this.statusBar.text = "$(radio-tower) 3012 Sẵn sàng";
      this.statusBar.tooltip = `Đang chờ 3012 trên iPhone mở • Relay: ${this.relayUrl()}`;
    } else {
      this.statusBar.text = "$(sync~spin) 3012 Đang nối...";
      this.statusBar.tooltip = `Đang kết nối ${this.relayUrl()}`;
    }
  }

  broadcast(obj, exceptSocket = null) {
    if (!this.active) return;
    const lanFrame = encodeWsFrame(0x1, Buffer.from(JSON.stringify(obj), "utf8"), false);
    for (const c of this.lanClients) {
      if (c.socket !== exceptSocket && c.authenticated && !c.socket.destroyed) {
        try {
          c.socket.write(lanFrame);
        } catch {}
      }
    }
    for (const w of this.relayWorkers) {
      if (w.ready) w.sendApp(obj);
    }
  }

  async applyIncomingUpsert(rel, content) {
    const abs = this.safeResolve(rel);
    if (!abs) return;
    this.suppressEcho(rel);
    try {
      fs.mkdirSync(path.dirname(abs), { recursive: true });
      fs.writeFileSync(abs, content, "utf8");
    } catch (err) {
      this.output.appendLine(`[<- Mobile] Không thể ghi ${rel}: ${err && err.message ? err.message : err}`);
      return;
    }

    const normAbs = normalizeFsPath(abs, path);
    const openDoc = vscode.workspace.textDocuments.find((d) => {
      if (!d.uri?.fsPath) return false;
      if (normalizeFsPath(d.uri.fsPath, path) === normAbs) return true;
      try {
        return normalizeFsPath(fs.realpathSync(d.uri.fsPath), path) === normAbs;
      } catch {
        return false;
      }
    });
    if (openDoc && openDoc.getText() !== content) {
      const edit = new vscode.WorkspaceEdit();
      const fullRange = new vscode.Range(
        openDoc.positionAt(0),
        openDoc.positionAt(openDoc.getText().length)
      );
      edit.replace(openDoc.uri, fullRange, content);
      await vscode.workspace.applyEdit(edit);
      this.suppressEcho(rel);
      if (this.autoSaveIncoming()) {
        await openDoc.save();
        this.suppressEcho(rel);
      }
    }
    this.output.appendLine(`[<- Mobile] ${rel}`);
  }

  async handleProtocolMessage(msg, replyFn, broadcastExceptSocket = null, isPinRoom = false) {
    if (!msg || typeof msg !== "object") return;
    const root = this.getRoot();
    if (msg.type === "hello") {
      let resolvedRoot = root;
      if (root) {
        try {
          resolvedRoot = fs.realpathSync(root);
        } catch {
          resolvedRoot = root;
        }
      }
      replyFn({
        type: "welcome",
        projectName: root ? path.basename(root) : "VS Code Workspace",
        rootDir: resolvedRoot,
        reviewProtocol: 1,
        reviewPeerID: this.clientId,
        lanUrl: `ws://${getLanIP()}:${this.lanPort}`,
        lanToken: this.permanentKey,
        issuedPermanentKey: isPinRoom ? this.permanentKey : undefined
      });
      this.updateStatusBar();
      return;
    }
    if (msg.type === "ping") {
      replyFn({ type: "pong", ts: msg.ts });
      return;
    }
    if (msg.type === "request_snapshot") {
      replyFn({ type: "snapshot", files: this.collectSnapshot() });
      return;
    }
    if (msg.type === "review_read" || msg.type === "review_apply") {
      try {
        if (!root) throw new Error("Open a workspace first");
        if (msg.peerID !== this.clientId) throw new Error("PC instance changed; reconnect and preview again");
        const review = makeSyncReview(fs, path, crypto, root, targets =>
          !syncHasDirtyDocuments(fs, path, vscode.workspace.textDocuments, targets));
        if (msg.type === "review_read") {
          replyFn({ type: "review_state", id: msg.id, peerID: this.clientId, root: review.root, entries: review.read(msg.paths) });
        } else {
          for (const rel of [msg.change?.path, msg.change?.oldPath].filter(Boolean)) this.suppressEcho(rel);
          const result = review.apply(msg);
          replyFn({ type: "review_result", id: msg.id, peerID: this.clientId, root: review.root, ...result });
        }
      } catch (error) {
        replyFn({ type: msg.type === "review_read" ? "review_state" : "review_result", id: msg.id, success: false, error: String(error.message || error) });
      }
      return;
    }
    if (msg.type === "push_snapshot" && msg.files && typeof msg.files === "object") {
      for (const [rel, body] of Object.entries(msg.files)) {
        if (typeof body === "string") await this.applyIncomingUpsert(rel, body);
      }
      return;
    }
    if (msg.type === "upsert" && typeof msg.path === "string" && typeof msg.content === "string") {
      await this.applyIncomingUpsert(msg.path, msg.content);
      this.broadcast(msg, broadcastExceptSocket);
      return;
    }
    if (msg.type === "delete" && typeof msg.path === "string") {
      const abs = this.safeResolve(msg.path);
      if (abs) {
        try {
          if (fs.existsSync(abs)) {
            this.suppressEcho(msg.path);
            fs.rmSync(abs, { recursive: true, force: true });
            this.broadcast(msg, broadcastExceptSocket);
            this.output.appendLine(`[<- Mobile DELETE] ${msg.path}`);
          }
        } catch (err) {
          this.output.appendLine(`[<- Mobile DELETE] Lỗi xóa ${msg.path}: ${err && err.message ? err.message : err}`);
        }
      }
      return;
    }
    if (msg.type === "rename" && msg.oldPath && msg.path) {
      const src = this.safeResolve(msg.oldPath);
      const dst = this.safeResolve(msg.path);
      if (src && dst) {
        try {
          if (fs.existsSync(src)) {
            this.suppressEcho(msg.oldPath);
            this.suppressEcho(msg.path);
            fs.mkdirSync(path.dirname(dst), { recursive: true });
            fs.renameSync(src, dst);
            this.broadcast(msg, broadcastExceptSocket);
          }
        } catch (err) {
          this.output.appendLine(`[<- Mobile RENAME] Lỗi đổi tên ${msg.oldPath} -> ${msg.path}: ${err && err.message ? err.message : err}`);
        }
      }
      return;
    }
    if (msg.type === "mkdir" && msg.path) {
      const abs = this.safeResolve(msg.path);
      if (abs) {
        try {
          fs.mkdirSync(abs, { recursive: true });
          this.broadcast(msg, broadcastExceptSocket);
        } catch (err) {
          this.output.appendLine(`[<- Mobile MKDIR] Lỗi tạo thư mục ${msg.path}: ${err && err.message ? err.message : err}`);
        }
      }
      return;
    }
    if (msg.type === "exec_cmd" && msg.command) {
      if (!root) {
        replyFn({ type: "cmd_result", id: msg.id || "", exitCode: -1, stdout: "", stderr: "Chưa mở thư mục nào trong VS Code." });
        return;
      }
      const isPosix = process.platform !== "win32";
      let child;
      try {
        child = spawn(msg.command, { cwd: root, shell: true, detached: isPosix });
      } catch (err) {
        replyFn({ type: "cmd_result", id: msg.id || "", exitCode: -1, stdout: "", stderr: String(err && err.message ? err.message : err) });
        return;
      }
      const outChunks = [];
      const errChunks = [];
      let outBytes = 0;
      let errBytes = 0;
      let outCapped = false;
      let errCapped = false;
      let replied = false;
      const MAX_OUT = 1024 * 1024;
      const appendCapped = (chunks, chunk, curBytes) => {
        const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk), "utf8");
        const remaining = MAX_OUT - curBytes;
        if (remaining <= 0) return { bytes: curBytes, capped: true };
        if (buf.length <= remaining) {
          chunks.push(buf);
          return { bytes: curBytes + buf.length, capped: false };
        }
        chunks.push(Buffer.from(buf.subarray(0, remaining)));
        return { bytes: MAX_OUT, capped: true };
      };
      const killProcessTree = () => {
        const pid = child.pid;
        if (!pid) {
          try { child.kill("SIGTERM"); } catch {}
          return;
        }
        if (isPosix) {
          try { process.kill(-pid, "SIGTERM"); } catch { try { child.kill("SIGTERM"); } catch {} }
          const forceKill = setTimeout(() => {
            try { process.kill(-pid, "SIGKILL"); } catch { try { child.kill("SIGKILL"); } catch {} }
          }, 1500);
          if (forceKill && typeof forceKill.unref === "function") forceKill.unref();
        } else {
          try {
            const killer = spawn("taskkill", ["/pid", String(pid), "/t", "/f"], { stdio: "ignore", windowsHide: true });
            killer.on("error", () => { try { child.kill(); } catch {} });
            if (typeof killer.unref === "function") killer.unref();
          } catch {
            try { child.kill(); } catch {}
          }
        }
      };
      let timer = null;
      const finish = (exitCode, extraErr = "") => {
        if (replied) return;
        replied = true;
        if (timer) {
          clearTimeout(timer);
          timer = null;
        }
        const stdout = decodeCappedUtf8(outChunks, outCapped);
        const stderr = decodeCappedUtf8(errChunks, errCapped);
        const errOut = extraErr ? (stderr ? `${stderr}\n${extraErr}` : extraErr) : stderr;
        replyFn({ type: "cmd_result", id: msg.id || "", exitCode, stdout, stderr: errOut });
      };
      timer = setTimeout(() => {
        killProcessTree();
        finish(124, "Command timed out after 30s");
      }, 30000);
      if (child.stdout) {
        child.stdout.on("data", (d) => {
          if (replied) return;
          if (outBytes < MAX_OUT) {
            const r = appendCapped(outChunks, d, outBytes);
            outBytes = r.bytes;
            if (r.capped) outCapped = true;
          } else {
            outCapped = true;
          }
        });
      }
      if (child.stderr) {
        child.stderr.on("data", (d) => {
          if (replied) return;
          if (errBytes < MAX_OUT) {
            const r = appendCapped(errChunks, d, errBytes);
            errBytes = r.bytes;
            if (r.capped) errCapped = true;
          } else {
            errCapped = true;
          }
        });
      }
      child.on("error", (err) => {
        finish(-1, String(err && err.message ? err.message : err));
      });
      child.on("close", (code) => {
        finish(code ?? 0);
      });
    }
  }

  invalidateQuickPin(reason = "") {
    this.quickPin = "";
    this.pinFailedAttempts = 0;
    if (this.pinExpiryTimer) {
      clearTimeout(this.pinExpiryTimer);
      this.pinExpiryTimer = null;
    }
    for (const w of this.relayWorkers) {
      if (w.isPinRoom) {
        w.closed = true;
        w.ready = false;
        w.peerOnline = false;
        try { w.sock && w.sock.destroy(); } catch {}
      }
    }
    this.relayReady = this.relayWorkers.some((w) => w.ready);
    this.refreshPeerOnline();
    this.updateStatusBar();
    if (reason) this.output.appendLine(reason);
  }

  isIpAuthThrottled(ip) {
    const now = Date.now();
    const rec = this.lanAuthFailures.get(ip);
    if (!rec) return false;
    if (rec.blockedUntil > now) return true;
    if (now - rec.firstAt > IP_AUTH_WINDOW_MS) {
      this.lanAuthFailures.delete(ip);
    }
    return false;
  }

  recordLanAuthFailure(ip) {
    const now = Date.now();
    let rec = this.lanAuthFailures.get(ip);
    if (!rec || now - rec.firstAt > IP_AUTH_WINDOW_MS) {
      rec = { count: 0, firstAt: now, blockedUntil: 0 };
    }
    rec.count += 1;
    if (rec.count >= IP_AUTH_MAX_FAILS) {
      rec.blockedUntil = now + IP_AUTH_BLOCK_MS;
    }
    this.lanAuthFailures.set(ip, rec);
    if (this.lanAuthFailures.size > 256) {
      for (const [k, v] of this.lanAuthFailures) {
        if (v.blockedUntil <= now && now - v.firstAt > IP_AUTH_WINDOW_MS) {
          this.lanAuthFailures.delete(k);
        }
      }
    }
    if (this.quickPin) {
      this.pinFailedAttempts += 1;
      if (this.pinFailedAttempts >= MAX_PIN_FAILURES) {
        this.invalidateQuickPin("[3012 Sync] Đã vô hiệu hóa mã PIN 6 số sau 5 lần xác thực thất bại.");
      }
    }
  }

  startLanServer() {
    this.stopLanServer();
    const desiredPort = Number(this.cfg().get("lanPort", 30120) || 30120);
    const server = http.createServer((_req, res) => {
      res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
      res.end("3012 VS Code Sync LAN Endpoint\n");
    });
    server.on("upgrade", (req, socket) => {
      const remoteIp = String(socket.remoteAddress || "unknown");
      if (this.lanClients.size >= MAX_LAN_CLIENTS) {
        try { socket.write("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n"); } catch {}
        socket.destroy();
        return;
      }
      if (this.isIpAuthThrottled(remoteIp)) {
        try { socket.write("HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\n\r\n"); } catch {}
        socket.destroy();
        return;
      }
      const key = req.headers["sec-websocket-key"];
      if (!key) {
        socket.destroy();
        return;
      }
      const accept = crypto.createHash("sha1").update(key + WS_GUID).digest("base64");
      socket.write([
        "HTTP/1.1 101 Switching Protocols",
        "Upgrade: websocket",
        "Connection: Upgrade",
        `Sec-WebSocket-Accept: ${accept}`,
        "\r\n"
      ].join("\r\n"));

      const client = { socket, authenticated: false, authTimer: null };
      this.lanClients.add(client);
      const clearAuthTimer = () => {
        if (client.authTimer) {
          clearTimeout(client.authTimer);
          client.authTimer = null;
        }
      };
      client.authTimer = setTimeout(() => {
        client.authTimer = null;
        if (!client.authenticated) {
          try { socket.destroy(); } catch {}
        }
      }, 10000);
      const replyFn = (o, cb) => {
        if (!socket.destroyed) socket.write(encodeWsFrame(0x1, Buffer.from(JSON.stringify(o), "utf8"), false), cb);
        else if (cb) cb();
      };
      const rejectAndClose = (message) => {
        clearAuthTimer();
        const killTimer = setTimeout(() => { try { socket.destroy(); } catch {} }, 250);
        replyFn({ type: "error", message }, () => {
          clearTimeout(killTimer);
          try { socket.destroy(); } catch {}
        });
      };

      attachWsDecoder(socket, async (buf) => {
        let msg;
        try {
          msg = JSON.parse(buf.toString("utf8"));
        } catch {
          return;
        }
        if (!client.authenticated) {
          if (this.isIpAuthThrottled(remoteIp)) {
            rejectAndClose("Qua nhieu lan thu sai, vui long doi");
            return;
          }
          if (!msg || typeof msg !== "object") {
            this.recordLanAuthFailure(remoteIp);
            rejectAndClose("Sai Khoa Dong Bo");
            return;
          }
          const matchedPerm = constantTimeTokenMatch(msg.token, this.permanentKey);
          const matchedPin = Boolean(this.quickPin) && constantTimeTokenMatch(msg.token, this.quickPin);
          const usedQuickPin = !matchedPerm && matchedPin;
          if (msg.type === "hello" && (matchedPerm || usedQuickPin)) {
            client.authenticated = true;
            clearAuthTimer();
            this.lanAuthFailures.delete(remoteIp);
            await this.handleProtocolMessage(msg, replyFn, socket, usedQuickPin);
            if (usedQuickPin) {
              this.invalidateQuickPin();
            }
          } else {
            this.recordLanAuthFailure(remoteIp);
            rejectAndClose("Sai Khoa Dong Bo");
          }
          return;
        }
        await this.handleProtocolMessage(msg, replyFn, socket, false);
      }, () => {
        clearAuthTimer();
        this.lanClients.delete(client);
        this.updateStatusBar();
      }, false, true);
    });

    let retriedEphemeral = false;
    server.on("error", (err) => {
      if (retriedEphemeral) {
        this.output.appendLine(`[LAN] Không thể mở LAN server: ${err.message}`);
        return;
      }
      retriedEphemeral = true;
      this.output.appendLine(`[LAN] Port ${desiredPort} bận (${err.message}), thử cổng tự động...`);
      try {
        server.listen(0, "0.0.0.0", () => {
          const addr = server.address();
          this.lanPort = addr && typeof addr === "object" ? addr.port : desiredPort;
        });
      } catch {}
    });

    server.listen(desiredPort, "0.0.0.0", () => {
      const addr = server.address();
      this.lanPort = addr && typeof addr === "object" ? addr.port : desiredPort;
      this.output.appendLine(`[LAN] Đang lắng nghe ws://${getLanIP()}:${this.lanPort}`);
    });
    this.lanServer = server;
  }

  stopLanServer() {
    for (const c of this.lanClients) {
      if (c.authTimer) {
        clearTimeout(c.authTimer);
        c.authTimer = null;
      }
      try { c.socket.destroy(); } catch {}
    }
    this.lanClients.clear();
    if (this.lanServer) {
      try { this.lanServer.close(); } catch {}
      this.lanServer = null;
    }
  }

  spawnRelayWorker(secret, isPinRoom) {
    const relay = this.relayUrl();
    if (!relay || !secret) return null;
    let u;
    try {
      u = new URL(relay);
    } catch {
      return null;
    }
    const isTLS = u.protocol === "wss:" || u.protocol === "https:";
    const port = Number(u.port || (isTLS ? 443 : 80));
    const wsPath = !u.pathname || u.pathname === "/" ? "/v1/sync" : u.pathname;
    const pathWithQuery = wsPath + (u.search || "");
    const room = deriveRoomID(secret);
    const aesKey = deriveAESKey(secret);
    const worker = { ready: false, peerOnline: false, isPinRoom: Boolean(isPinRoom), closed: false, sock: null, retryMs: 1500, sendApp: () => {} };

    const connectOnce = () => {
      if (worker.closed || !this.active) return;
      const sock = isTLS
        ? tls.connect({ host: u.hostname, port, servername: u.hostname })
        : net.connect({ host: u.hostname, port });
      worker.sock = sock;
      worker.ready = false;
      worker.peerOnline = false;
      this.refreshPeerOnline();

      const wsKey = crypto.randomBytes(16).toString("base64");
      const expectedAccept = crypto.createHash("sha1").update(wsKey + WS_GUID).digest("base64");
      let upgraded = false;
      let headerBuf = Buffer.alloc(0);

      const sendRawJSON = (obj) => {
        if (sock.destroyed) return;
        try {
          sock.write(encodeWsFrame(0x1, Buffer.from(JSON.stringify(obj), "utf8"), true));
        } catch {}
      };
      worker.sendApp = (obj) => {
        sendRawJSON({ type: "relay_packet", p: encryptE2EE(obj, aesKey) });
      };

      const pingTimer = setInterval(() => {
        if (!sock.destroyed && upgraded) {
          try {
            sock.write(encodeWsFrame(0x9, Buffer.from("3012"), true));
          } catch {}
        }
      }, 25000);

      sock.on("connect", () => {
        const req = [
          `GET ${pathWithQuery} HTTP/1.1`,
          `Host: ${u.host}`,
          "Upgrade: websocket",
          "Connection: Upgrade",
          `Sec-WebSocket-Key: ${wsKey}`,
          "Sec-WebSocket-Version: 13",
          "User-Agent: 3012-VSCode-Extension/5.1",
          "\r\n"
        ].join("\r\n");
        sock.write(req);
      });

      const onData = (chunk) => {
        if (upgraded) return;
        headerBuf = Buffer.concat([headerBuf, chunk]);
        const idx = headerBuf.indexOf("\r\n\r\n");
        if (idx < 0) {
          if (headerBuf.length > MAX_WS_HEADER_BYTES) {
            sock.removeListener("data", onData);
            sock.destroy();
          }
          return;
        }
        if (idx > MAX_WS_HEADER_BYTES) {
          sock.removeListener("data", onData);
          sock.destroy();
          return;
        }
        const head = headerBuf.subarray(0, idx).toString("latin1");
        const leftover = headerBuf.subarray(idx + 4);
        sock.removeListener("data", onData);
        if (!/^HTTP\/1\.[01]\s+101\b/i.test(head)) {
          sock.destroy();
          return;
        }
        const acceptLines = head.split("\r\n").slice(1).filter((l) => /^sec-websocket-accept\s*:/i.test(l));
        const receivedAccept = acceptLines.length === 1 ? acceptLines[0].slice(acceptLines[0].indexOf(":") + 1).trim() : "";
        if (receivedAccept !== expectedAccept) {
          sock.destroy();
          return;
        }
        upgraded = true;
        worker.ready = true;
        worker.retryMs = 1500;
        this.relayReady = true;
        this.updateStatusBar();
        sendRawJSON({ type: "relay_join", room, role: "pc", clientId: this.clientId });

        attachWsDecoder(sock, async (buf) => {
          let env;
          try {
            env = JSON.parse(buf.toString("utf8"));
          } catch {
            return;
          }
          if (!env || typeof env !== "object") return;
          if (env.type === "relay_packet" && typeof env.p === "string") {
            let msg = null;
            try {
              msg = decryptE2EE(env.p, aesKey);
            } catch {
              return;
            }
            if (!msg || typeof msg !== "object") return;
            await this.handleProtocolMessage(msg, worker.sendApp, null, isPinRoom);
            if (msg.type === "hello") {
              worker.peerOnline = true;
              this.refreshPeerOnline();
              this.updateStatusBar();
            }
            if (isPinRoom && msg.type === "hello") {
              this.output.appendLine("[3012 Sync] Đã trao Khóa Vĩnh Viễn cho iPhone qua mã PIN.");
              this.quickPin = "";
              if (this.pinExpiryTimer) {
                clearTimeout(this.pinExpiryTimer);
                this.pinExpiryTimer = null;
              }
              this.updateStatusBar();
              setTimeout(() => {
                worker.closed = true;
                worker.ready = false;
                worker.peerOnline = false;
                this.relayReady = this.relayWorkers.some((w) => w.ready);
                this.refreshPeerOnline();
                this.updateStatusBar();
                try { worker.sock && worker.sock.destroy(); } catch {}
              }, 1500);
            }
          } else if (env.type === "relay_joined") {
            worker.peerOnline = Array.isArray(env.peers) && env.peers.length > 0;
            this.refreshPeerOnline();
            this.updateStatusBar();
          } else if (env.type === "relay_peer_joined") {
            worker.peerOnline = true;
            this.refreshPeerOnline();
            this.updateStatusBar();
          } else if (env.type === "relay_peer_left") {
            worker.peerOnline = false;
            this.refreshPeerOnline();
            this.updateStatusBar();
          }
        }, () => {
          clearInterval(pingTimer);
          worker.ready = false;
          worker.peerOnline = false;
          this.refreshPeerOnline();
          this.updateStatusBar();
        }, true);

        if (leftover.length > 0) sock.emit("data", leftover);
      };

      sock.on("data", onData);
      sock.on("close", () => {
        clearInterval(pingTimer);
        worker.ready = false;
        worker.peerOnline = false;
        this.relayReady = this.relayWorkers.some((w) => w.ready);
        this.refreshPeerOnline();
        this.updateStatusBar();
        if (!worker.closed && this.active) {
          const delay = worker.retryMs;
          worker.retryMs = Math.min(worker.retryMs * 2, 15000);
          setTimeout(connectOnce, delay);
        }
      });
      sock.on("error", (err) => {
        this.output.appendLine(`[Relay] Lỗi: ${err.message}`);
      });
    };

    connectOnce();
    return worker;
  }

  stopRelayWorkers() {
    for (const w of this.relayWorkers) {
      w.closed = true;
      w.ready = false;
      w.peerOnline = false;
      try { w.sock && w.sock.destroy(); } catch {}
    }
    this.relayWorkers = [];
    this.relayReady = false;
    this.peerOnline = false;
  }

  installWatchers() {
    this.disposeWatchers();
    this.disposables.push(
      vscode.workspace.onDidChangeTextDocument((ev) => {
        if (!this.active || ev.document.uri.scheme !== "file" || ev.contentChanges.length === 0) return;
        const rel = this.relPathForFs(ev.document.uri.fsPath);
        if (!rel || this.isSuppressed(rel)) return;
        const oldTimer = this.changeTimers.get(rel);
        if (oldTimer) clearTimeout(oldTimer);
        const text = ev.document.getText();
        if (Buffer.byteLength(text, "utf8") > 512 * 1024) {
          this.changeTimers.delete(rel);
          return;
        }
        const t = setTimeout(() => {
          this.changeTimers.delete(rel);
          if (!this.isSuppressed(rel)) {
            this.broadcast({ type: "upsert", path: rel, content: text });
          }
        }, 300);
        this.changeTimers.set(rel, t);
      }),
      vscode.workspace.onDidSaveTextDocument((doc) => {
        if (!this.active || doc.uri.scheme !== "file") return;
        const rel = this.relPathForFs(doc.uri.fsPath);
        if (!rel || this.isSuppressed(rel)) return;
        const oldTimer = this.changeTimers.get(rel);
        if (oldTimer) clearTimeout(oldTimer);
        this.changeTimers.delete(rel);
        const text = doc.getText();
        if (Buffer.byteLength(text, "utf8") > 512 * 1024) return;
        this.broadcast({ type: "upsert", path: rel, content: text });
      })
    );

    const root = this.getRoot();
    if (root) {
      const fsw = vscode.workspace.createFileSystemWatcher("**/*");
      const sendDisk = (uri) => {
        const rel = this.relPathForFs(uri.fsPath);
        if (!rel || this.isSuppressed(rel)) return;
        try {
          const st = fs.lstatSync(uri.fsPath);
          if (!st.isSymbolicLink() && st.isFile() && st.size <= 512 * 1024) {
            const buf = fs.readFileSync(uri.fsPath);
            if (isTextBuffer(buf)) this.broadcast({ type: "upsert", path: rel, content: buf.toString("utf8") });
          }
        } catch {}
      };
      fsw.onDidCreate(sendDisk);
      fsw.onDidChange(sendDisk);
      fsw.onDidDelete((uri) => {
        const rel = this.relPathForFs(uri.fsPath);
        if (rel && !this.isSuppressed(rel)) {
          this.broadcast({ type: "delete", path: rel, isDir: false });
        }
      });
      this.disposables.push(fsw);
    }
  }

  disposeWatchers() {
    for (const t of this.changeTimers.values()) clearTimeout(t);
    this.changeTimers.clear();
    while (this.disposables.length > 0) {
      try { this.disposables.pop().dispose(); } catch {}
    }
  }

  async start(options = {}) {
    if (!this.permanentKey) {
      this.permanentKey = (await this.context.secrets.get(SECRET_STORAGE_KEY)) || "";
    }
    if (!this.permanentKey) {
      this.permanentKey = randomPermanentKey();
      await this.context.secrets.store(SECRET_STORAGE_KEY, this.permanentKey);
    }
    this.quickPin = options.withPin ? randomPin6() : "";
    this.pinFailedAttempts = 0;
    this.active = true;
    if (this.pinExpiryTimer) {
      clearTimeout(this.pinExpiryTimer);
      this.pinExpiryTimer = null;
    }
    this.stopRelayWorkers();
    this.startLanServer();
    const wPerm = this.spawnRelayWorker(this.permanentKey, false);
    if (wPerm) this.relayWorkers.push(wPerm);
    if (this.quickPin) {
      const wPin = this.spawnRelayWorker(this.quickPin, true);
      if (wPin) {
        this.relayWorkers.push(wPin);
        this.pinExpiryTimer = setTimeout(() => {
          this.pinExpiryTimer = null;
          wPin.closed = true;
          wPin.ready = false;
          wPin.peerOnline = false;
          try { wPin.sock && wPin.sock.destroy(); } catch {}
          this.quickPin = "";
          this.relayReady = this.relayWorkers.some((w) => w.ready);
          this.refreshPeerOnline();
          this.updateStatusBar();
        }, 180000);
      } else {
        this.pinExpiryTimer = setTimeout(() => {
          this.pinExpiryTimer = null;
          this.quickPin = "";
          this.updateStatusBar();
        }, 180000);
      }
    }
    this.installWatchers();
    this.updateStatusBar();
  }

  stop() {
    this.active = false;
    this.quickPin = "";
    this.pinFailedAttempts = 0;
    this.lanAuthFailures.clear();
    if (this.pinExpiryTimer) {
      clearTimeout(this.pinExpiryTimer);
      this.pinExpiryTimer = null;
    }
    this.stopRelayWorkers();
    this.stopLanServer();
    this.disposeWatchers();
    this.updateStatusBar();
  }

  async showQuickPin() {
    await this.start({ withPin: true });
    const choice = await vscode.window.showInformationMessage(
      `3012 Sync PIN 6 số: ${this.quickPin} (Relay: ${this.relayUrl()})`,
      "Sao chép PIN",
      "Sao chép Khóa Vĩnh Viễn"
    );
    if (choice === "Sao chép PIN") {
      await vscode.env.clipboard.writeText(this.quickPin);
    } else if (choice === "Sao chép Khóa Vĩnh Viễn") {
      await vscode.env.clipboard.writeText(this.permanentKey);
    }
  }

  async setPermanentKeyFlow() {
    const existing = (await this.context.secrets.get(SECRET_STORAGE_KEY)) || this.permanentKey || "";
    const entered = await vscode.window.showInputBox({
      title: "3012 Sync — Khóa Đồng Bộ Vĩnh Viễn",
      prompt: "Dán Khóa Vĩnh Viễn chung với 3012 iOS (để trống để tự tạo khóa mới)",
      value: existing,
      ignoreFocusOut: true
    });
    if (entered === undefined) return;
    const clean = entered.trim() || randomPermanentKey();
    this.permanentKey = clean;
    await this.context.secrets.store(SECRET_STORAGE_KEY, clean);
    await this.start({ withPin: false });
    await vscode.env.clipboard.writeText(clean);
    vscode.window.showInformationMessage(`3012 Sync đã lưu & sao chép Khóa Vĩnh Viễn (${clean}).`);
  }

  async showMenu() {
    const perm = (await this.context.secrets.get(SECRET_STORAGE_KEY)) || this.permanentKey || "(chưa tạo)";
    const items = [
      {
        label: "$(key) Hiện mã PIN 6 số ghép nối nhanh 1 lần",
        description: this.quickPin ? `Đang mở PIN: ${this.quickPin}` : "Tạo PIN 6 số tạm -> tự nhớ Khóa Vĩnh Viễn",
        action: "pin"
      },
      {
        label: "$(lock) Nhập / Tạo Khóa Đồng Bộ Vĩnh Viễn",
        description: perm,
        action: "key"
      },
      {
        label: "$(link) Sao chép Link Ghép Đôi 1 chạm (3012sync://)",
        description: "Mở trên iPhone để lưu tự động",
        action: "deeplink"
      },
      {
        label: "$(cloud-upload) Đẩy toàn bộ Workspace sang iPhone ngay",
        description: "Đồng bộ snapshot mới nhất",
        action: "push"
      },
      {
        label: this.active ? "$(debug-disconnect) Ngắt kết nối 3012 Sync" : "$(plug) Kết nối lại 3012 Sync",
        description: this.relayUrl(),
        action: this.active ? "stop" : "start"
      }
    ];
    const picked = await vscode.window.showQuickPick(items, { placeHolder: "3012 Mobile IDE Sync — Chọn thao tác" });
    if (!picked) return;
    if (picked.action === "pin") {
      await this.showQuickPin();
    } else if (picked.action === "key") {
      await this.setPermanentKeyFlow();
    } else if (picked.action === "deeplink") {
      if (!this.active) await this.start({ withPin: false });
      const url = `3012sync://pair?relay=${encodeURIComponent(this.relayUrl())}&key=${encodeURIComponent(this.permanentKey)}`;
      await vscode.env.clipboard.writeText(url);
      vscode.window.showInformationMessage("Đã sao chép link ghép đôi 3012sync:// vào Clipboard.");
    } else if (picked.action === "push") {
      if (!this.active) await this.start({ withPin: false });
      const snap = this.collectSnapshot();
      this.broadcast({ type: "snapshot", files: snap });
      vscode.window.showInformationMessage(`Đã đẩy ${Object.keys(snap).length} file sang 3012.`);
    } else if (picked.action === "stop") {
      this.stop();
    } else if (picked.action === "start") {
      await this.start({ withPin: false });
    }
  }
}

let controller = null;

async function activate(context) {
  controller = new SyncController(context);
  context.subscriptions.push(
    controller.statusBar,
    controller.output,
    vscode.commands.registerCommand("3012sync.menu", () => controller.showMenu()),
    vscode.commands.registerCommand("3012sync.quickPairPin", () => controller.showQuickPin()),
    vscode.commands.registerCommand("3012sync.setPermanentKey", () => controller.setPermanentKeyFlow()),
    vscode.commands.registerCommand("3012sync.pushSnapshot", async () => {
      if (!controller.active) await controller.start({ withPin: false });
      const snap = controller.collectSnapshot();
      controller.broadcast({ type: "snapshot", files: snap });
    }),
    vscode.commands.registerCommand("3012sync.disconnect", () => controller.stop())
  );

  const savedKey = await context.secrets.get(SECRET_STORAGE_KEY);
  const autoConnect = vscode.workspace.getConfiguration("3012sync").get("autoConnectOnStartup", true);
  const hasOpenWorkspace = Array.isArray(vscode.workspace.workspaceFolders) && vscode.workspace.workspaceFolders.length > 0;
  if (autoConnect && savedKey && hasOpenWorkspace) {
    controller.permanentKey = savedKey;
    await controller.start({ withPin: false });
  } else {
    controller.updateStatusBar();
  }
}

function deactivate() {
  if (controller) controller.stop();
}

module.exports = { activate, deactivate };
