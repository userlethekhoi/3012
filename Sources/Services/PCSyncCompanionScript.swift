import Foundation

enum PCSyncCompanionScript {
    static let defaultRelayBaseURL = "https://build.kaydus.xyz"
    private static func jsStringLiteral(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value]),
           let arr = String(data: data, encoding: .utf8),
           arr.hasPrefix("["), arr.hasSuffix("]") {
            return String(arr.dropFirst().dropLast())
        }
        return "\"\""
    }

    static func make(
        port: Int,
        suggestedToken: String,
        relayBaseURL: String,
        reviewSupport: String
    ) -> String {
        let keyLiteral = suggestedToken.isEmpty ? "3012-replace-with-your-key" : suggestedToken
        let relayClean = relayBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let relayDefault = relayClean.isEmpty ? defaultRelayBaseURL : relayClean
        let keyJS = jsStringLiteral(keyLiteral)
        let relayJS = jsStringLiteral(relayDefault)
        return """
        #!/usr/bin/env node
        // 3012 Zero-Dependency PC <-> Mobile 2-Way E2EE Companion (Node.js 18+)
        // Auto-generated offline fallback — official latest script: \(relayDefault)/sync.mjs
        import fs from "node:fs";
        import path from "node:path";
        import http from "node:http";
        import net from "node:net";
        import tls from "node:tls";
        import os from "node:os";
        import crypto from "node:crypto";
        import { spawn } from "node:child_process";

        \(reviewSupport)

        const args = process.argv.slice(2);
        const getArg = (name, fallback = "") => {
          const prefix = `--${name}=`;
          for (let i = 0; i < args.length; i++) {
            if (args[i].startsWith(prefix)) return args[i].slice(prefix.length);
            if (args[i] === `--${name}` && args[i + 1]) return args[i + 1];
          }
          return fallback;
        };

        const ROOT = path.resolve(getArg("dir", process.cwd()));
        const syncReview = makeSyncReview(fs, path, crypto, ROOT);
        const PORT = Number(getArg("port", "\(port)"));
        const RELAY_BASE = getArg("relay", \(relayJS)).replace(/\\/+$/, "");
        const PERMANENT_KEY = getArg("key", getArg("token", \(keyJS))).trim();
        const QUICK_PIN = getArg("pin", "").trim();
        const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
        const IGNORED = new Set([".git", "node_modules", ".next", "dist", "build", ".DS_Store", ".3012"]);
        const CLIENT_ID = "pc-" + crypto.randomBytes(6).toString("hex");

        function deriveRoom(secret) {
          return crypto.createHash("sha256").update("3012-room-v1:" + String(secret || "").trim(), "utf8").digest("hex");
        }
        function deriveAESKey(secret) {
          return crypto.createHash("sha256").update("3012-e2ee-v1:" + String(secret || "").trim(), "utf8").digest();
        }
        function encryptE2EE(obj, aesKey) {
          const iv = crypto.randomBytes(12);
          const cipher = crypto.createCipheriv("aes-256-gcm", aesKey, iv);
          const enc = Buffer.concat([cipher.update(JSON.stringify(obj), "utf8"), cipher.final()]);
          return Buffer.concat([iv, enc, cipher.getAuthTag()]).toString("base64");
        }
        function decryptE2EE(b64, aesKey) {
          const raw = Buffer.from(b64, "base64");
          if (raw.length < 28) return null;
          const decipher = crypto.createDecipheriv("aes-256-gcm", aesKey, raw.subarray(0, 12));
          decipher.setAuthTag(raw.subarray(raw.length - 16));
          const dec = Buffer.concat([decipher.update(raw.subarray(12, raw.length - 16)), decipher.final()]);
          return JSON.parse(dec.toString("utf8"));
        }
        const BLOCKED_SEGMENTS = new Set([".git", ".3012", ".3012meta"]);
        function safeResolve(rel) {
          const raw = String(rel || "");
          if (!raw || raw.includes("\\0")) return null;
          const clean = raw.replace(/\\\\/g, "/").replace(/^\\/+/, "");
          if (!clean) return null;
          const segments = clean.split("/");
          if (segments.some((s) => !s || s === "." || s === ".." || BLOCKED_SEGMENTS.has(s))) return null;
          const resolved = path.resolve(ROOT, ...segments);
          if (resolved === ROOT || !resolved.startsWith(ROOT + path.sep)) return null;
          try {
            const realRoot = fs.realpathSync(ROOT);
            let cursor = ROOT;
            for (const seg of segments) {
              cursor = path.join(cursor, seg);
              let st;
              try {
                st = fs.lstatSync(cursor);
              } catch (e) {
                if (e && e.code === "ENOENT") break;
                return null;
              }
              if (st.isSymbolicLink()) return null;
              const realCursor = fs.realpathSync(cursor);
              if (realCursor !== realRoot && !realCursor.startsWith(realRoot + path.sep)) return null;
            }
          } catch {
            return null;
          }
          return resolved;
        }
        function isTextBuffer(buf) {
          const limit = Math.min(buf.length, 4096);
          for (let i = 0; i < limit; i++) if (buf[i] === 0) return false;
          return true;
        }
        function collectSnapshot() {
          const files = {};
          const walk = (dir) => {
            let entries;
            try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
            for (const entry of entries) {
              if (IGNORED.has(entry.name) || entry.name.startsWith(".3012") || entry.isSymbolicLink()) continue;
              const full = path.join(dir, entry.name);
              if (entry.isDirectory()) walk(full);
              else if (entry.isFile()) {
                try {
                  const st = fs.statSync(full);
                  if (st.size <= 512 * 1024) {
                    const buf = fs.readFileSync(full);
                    if (isTextBuffer(buf)) files[path.relative(ROOT, full).split(path.sep).join("/")] = buf.toString("utf8");
                  }
                } catch {}
              }
            }
          };
          walk(ROOT);
          return files;
        }
        const suppressedEcho = new Map();
        const suppress = (rel) => suppressedEcho.set(rel, Date.now() + 900);
        const isSuppressed = (rel) => {
          const exp = suppressedEcho.get(rel);
          if (!exp) return false;
          if (Date.now() > exp) { suppressedEcho.delete(rel); return false; }
          return true;
        };
        function getLanIP() {
          const nets = os.networkInterfaces();
          for (const list of Object.values(nets)) {
            for (const netInfo of list || []) {
              if (netInfo.family === "IPv4" && !netInfo.internal) return netInfo.address;
            }
          }
          return "127.0.0.1";
        }
        function encodeWsFrame(opcode, payloadBuf, mask = false) {
          const len = payloadBuf.length;
          let hdr;
          if (len < 126) { hdr = Buffer.alloc(2); hdr[0] = 0x80 | opcode; hdr[1] = (mask ? 0x80 : 0) | len; }
          else if (len < 65536) { hdr = Buffer.alloc(4); hdr[0] = 0x80 | opcode; hdr[1] = (mask ? 0x80 : 0) | 126; hdr.writeUInt16BE(len, 2); }
          else { hdr = Buffer.alloc(10); hdr[0] = 0x80 | opcode; hdr[1] = (mask ? 0x80 : 0) | 127; hdr.writeBigUInt64BE(BigInt(len), 2); }
          if (!mask) return Buffer.concat([hdr, payloadBuf]);
          const m = crypto.randomBytes(4);
          const out = Buffer.allocUnsafe(len);
          for (let i = 0; i < len; i++) out[i] = payloadBuf[i] ^ m[i % 4];
          return Buffer.concat([hdr, m, out]);
        }
        function attachWsDecoder(sock, onMsg, onClose) {
          let buf = Buffer.alloc(0);
          let fragChunks = [];
          let closed = false;
          const finish = () => { if (!closed) { closed = true; onClose && onClose(); } };
          sock.on("data", (chunk) => {
            buf = Buffer.concat([buf, chunk]);
            while (buf.length >= 2) {
              const fin = (buf[0] & 0x80) !== 0;
              const opcode = buf[0] & 0x0f;
              const masked = (buf[1] & 0x80) !== 0;
              let payloadLen = buf[1] & 0x7f;
              let off = 2;
              if (payloadLen === 126) { if (buf.length < 4) break; payloadLen = buf.readUInt16BE(2); off = 4; }
              else if (payloadLen === 127) { if (buf.length < 10) break; payloadLen = Number(buf.readBigUInt64BE(2)); off = 10; }
              const maskLen = masked ? 4 : 0;
              if (buf.length < off + maskLen + payloadLen) break;
              let payload = Buffer.from(buf.subarray(off + maskLen, off + maskLen + payloadLen));
              if (masked) { const mk = buf.subarray(off, off + 4); for (let i = 0; i < payload.length; i++) payload[i] ^= mk[i % 4]; }
              buf = buf.subarray(off + maskLen + payloadLen);
              if (opcode === 0x8) { finish(); sock.end(); return; }
              if (opcode === 0x9) { try { sock.write(encodeWsFrame(0xA, payload, !masked)); } catch {} continue; }
              if (opcode === 0xA) continue;
              fragChunks.push(payload);
              if (fin) { const full = Buffer.concat(fragChunks); fragChunks = []; onMsg(full); }
            }
          });
          sock.on("close", finish);
          sock.on("error", finish);
        }
        const clients = new Set();
        const relayWorkers = [];
        function broadcastAll(obj, exceptSock = null) {
          for (const c of clients) {
            if (c.authed && c.sock !== exceptSock && !c.sock.destroyed) {
              try { c.sock.write(encodeWsFrame(0x1, Buffer.from(JSON.stringify(obj), "utf8"), false)); } catch {}
            }
          }
          for (const rw of relayWorkers) rw.ready && rw.sendApp(obj);
        }
        function handleMsg(msg, replyFn, exceptSock = null, isPinRoom = false) {
          if (!msg || typeof msg !== "object") return;
          if (msg.type === "hello") {
            replyFn({ type: "welcome", reviewProtocol: 1, reviewPeerID: CLIENT_ID, projectName: path.basename(ROOT), rootDir: syncReview.root, lanUrl: `ws://${getLanIP()}:${PORT}`, lanToken: PERMANENT_KEY, issuedPermanentKey: isPinRoom ? PERMANENT_KEY : undefined });
          } else if (msg.type === "ping") {
            replyFn({ type: "pong", ts: msg.ts });
          } else if (msg.type === "request_snapshot") {
            replyFn({ type: "snapshot", files: collectSnapshot() });
          } else if (msg.type === "review_read" || msg.type === "review_apply") {
            try {
              if (msg.peerID !== CLIENT_ID) throw new Error("PC instance changed; reconnect and preview again");
              if (msg.type === "review_read") {
                replyFn({ type: "review_state", id: msg.id, peerID: CLIENT_ID, root: syncReview.root, entries: syncReview.read(msg.paths) });
              } else {
                for (const rel of [msg.change?.path, msg.change?.oldPath].filter(Boolean)) suppress(rel);
                replyFn({ type: "review_result", id: msg.id, peerID: CLIENT_ID, root: syncReview.root, ...syncReview.apply(msg) });
              }
            } catch (error) {
              replyFn({ type: msg.type === "review_read" ? "review_state" : "review_result", id: msg.id, success: false, error: String(error.message || error) });
            }
          } else if (msg.type === "push_snapshot" && msg.files && typeof msg.files === "object") {
            for (const [rel, body] of Object.entries(msg.files)) {
              const abs = safeResolve(rel);
              if (abs && typeof body === "string") {
                try { suppress(rel); fs.mkdirSync(path.dirname(abs), { recursive: true }); fs.writeFileSync(abs, body, "utf8"); } catch {}
              }
            }
          } else if (msg.type === "upsert" && msg.path && typeof msg.content === "string") {
            const abs = safeResolve(msg.path);
            if (abs) {
              try { suppress(msg.path); fs.mkdirSync(path.dirname(abs), { recursive: true }); fs.writeFileSync(abs, msg.content, "utf8"); broadcastAll(msg, exceptSock); }
              catch (e) { replyFn({ type: "error", message: String((e && e.message) || e) }); }
            }
          } else if (msg.type === "delete" && msg.path) {
            const abs = safeResolve(msg.path);
            if (abs && fs.existsSync(abs)) {
              try { suppress(msg.path); fs.rmSync(abs, { recursive: true, force: true }); broadcastAll(msg, exceptSock); }
              catch (e) { replyFn({ type: "error", message: String((e && e.message) || e) }); }
            }
          } else if (msg.type === "rename" && msg.oldPath && msg.path) {
            const s = safeResolve(msg.oldPath), d = safeResolve(msg.path);
            if (s && d && fs.existsSync(s)) {
              try { suppress(msg.oldPath); suppress(msg.path); fs.mkdirSync(path.dirname(d), { recursive: true }); fs.renameSync(s, d); broadcastAll(msg, exceptSock); }
              catch (e) { replyFn({ type: "error", message: String((e && e.message) || e) }); }
            }
          } else if (msg.type === "mkdir" && msg.path) {
            const abs = safeResolve(msg.path);
            if (abs) {
              try { fs.mkdirSync(abs, { recursive: true }); broadcastAll(msg, exceptSock); }
              catch (e) { replyFn({ type: "error", message: String((e && e.message) || e) }); }
            }
          } else if (msg.type === "exec_cmd" && msg.command) {
            const MAX_CMD_BYTES = 512 * 1024;
            let settled = false;
            let t = null;
            const finish = (code, stdoutStr, stderrStr) => {
              if (settled) return;
              settled = true;
              if (t) clearTimeout(t);
              replyFn({ type: "cmd_result", id: msg.id || "", exitCode: code, stdout: stdoutStr, stderr: stderrStr });
            };
            let ch;
            try {
              ch = spawn(msg.command, { cwd: ROOT, shell: true });
            } catch (e) {
              finish(-1, "", String((e && e.message) || e));
              return;
            }
            const outChunks = [], errChunks = [];
            let outBytes = 0, errBytes = 0, outTrunc = false, errTrunc = false;
            t = setTimeout(() => { try { ch.kill("SIGTERM"); } catch {} }, 30000);
            const appendBounded = (chunks, chunk, curBytes, isTrunc) => {
              const b = Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk), "utf8");
              if (curBytes >= MAX_CMD_BYTES) return { bytes: curBytes, trunc: true };
              const remaining = MAX_CMD_BYTES - curBytes;
              if (b.length <= remaining) {
                chunks.push(b);
                return { bytes: curBytes + b.length, trunc: isTrunc };
              }
              chunks.push(b.subarray(0, remaining));
              return { bytes: MAX_CMD_BYTES, trunc: true };
            };
            if (ch.stdout) ch.stdout.on("data", (d) => { const r = appendBounded(outChunks, d, outBytes, outTrunc); outBytes = r.bytes; outTrunc = r.trunc; });
            if (ch.stderr) ch.stderr.on("data", (d) => { const r = appendBounded(errChunks, d, errBytes, errTrunc); errBytes = r.bytes; errTrunc = r.trunc; });
            ch.on("error", (e) => {
              const outStr = Buffer.concat(outChunks).toString("utf8") + (outTrunc ? "\\n[truncated at 512 KiB]" : "");
              const errStr = Buffer.concat(errChunks).toString("utf8") + (errChunks.length ? "\\n" : "") + String((e && e.message) || e);
              finish(-1, outStr, errStr);
            });
            ch.on("close", (code) => {
              const outStr = Buffer.concat(outChunks).toString("utf8") + (outTrunc ? "\\n[truncated at 512 KiB]" : "");
              const errStr = Buffer.concat(errChunks).toString("utf8") + (errTrunc ? "\\n[truncated at 512 KiB]" : "");
              finish(code ?? 0, outStr, errStr);
            });
          }
        }
        const server = http.createServer((_, res) => { res.writeHead(200); res.end("3012 PC Sync Ready\\n"); });
        server.on("upgrade", (req, sock) => {
          const k = req.headers["sec-websocket-key"];
          if (!k) return sock.destroy();
          const accept = crypto.createHash("sha1").update(k + WS_GUID).digest("base64");
          sock.write(["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade", `Sec-WebSocket-Accept: ${accept}`, "\\r\\n"].join("\\r\\n"));
          const c = { sock, authed: false };
          clients.add(c);
          const reply = (o) => !sock.destroyed && sock.write(encodeWsFrame(0x1, Buffer.from(JSON.stringify(o), "utf8"), false));
          attachWsDecoder(sock, (buf) => {
            let msg; try { msg = JSON.parse(buf.toString("utf8")); } catch { return; }
            if (!c.authed) {
              if (msg.type === "hello" && (msg.token === PERMANENT_KEY || (QUICK_PIN && msg.token === QUICK_PIN))) { c.authed = true; handleMsg(msg, reply, sock, QUICK_PIN && msg.token === QUICK_PIN); }
              else { reply({ type: "error", message: "Unauthorized" }); sock.end(); }
              return;
            }
            handleMsg(msg, reply, sock, false);
          }, () => clients.delete(c));
        });
        function startRelay(secret, isPin) {
          if (!secret) return null;
          const wsRaw = RELAY_BASE.replace(/^http/i, "ws");
          const u = new URL(wsRaw);
          if (!u.pathname || u.pathname === "/") u.pathname = "/v1/sync";
          const pathWithQuery = u.pathname + (u.search || "");
          const isTLS = u.protocol === "wss:", p = Number(u.port || (isTLS ? 443 : 80));
          const room = deriveRoom(secret), aesKey = deriveAESKey(secret);
          const rw = { ready: false, closed: false, sock: null, sendApp: () => {}, close: () => {} };
          relayWorkers.push(rw);
          const connectOnce = () => {
            if (rw.closed) return;
            const s = isTLS ? tls.connect({ host: u.hostname, port: p, servername: u.hostname }) : net.connect({ host: u.hostname, port: p });
            rw.sock = s;
            let hdrDone = false, hBuf = Buffer.alloc(0);
            const rawSend = (o) => !s.destroyed && s.write(encodeWsFrame(0x1, Buffer.from(JSON.stringify(o), "utf8"), true));
            rw.sendApp = (o) => rw.ready && rawSend({ type: "relay_packet", p: encryptE2EE(o, aesKey) });
            const pt = setInterval(() => rw.ready && rawSend({ type: "relay_ping", ts: Date.now() }), 20000);
            rw.close = () => { rw.closed = true; rw.ready = false; clearInterval(pt); try { s.destroy(); } catch {} };
            s.on("connect", () => s.write([`GET ${pathWithQuery} HTTP/1.1`, `Host: ${u.host}`, "Upgrade: websocket", "Connection: Upgrade", `Sec-WebSocket-Key: ${crypto.randomBytes(16).toString("base64")}`, "Sec-WebSocket-Version: 13", "\\r\\n"].join("\\r\\n")));
            const onD = (chunk) => {
              if (hdrDone) return;
              hBuf = Buffer.concat([hBuf, chunk]);
              const i = hBuf.indexOf("\\r\\n\\r\\n");
              if (i < 0) return;
              const head = hBuf.subarray(0, i).toString("latin1");
              const left = hBuf.subarray(i + 4);
              s.removeListener("data", onD);
              if (!/^HTTP\\/1\\.[01]\\s+101\\b/i.test(head)) { s.destroy(); return; }
              hdrDone = true;
              rw.ready = true;
              rawSend({ type: "relay_join", room, role: "pc", clientId: CLIENT_ID });
              attachWsDecoder(s, (b) => {
                let env; try { env = JSON.parse(b.toString("utf8")); } catch { return; }
                if (env.type === "relay_packet" && typeof env.p === "string") {
                  let msg; try { msg = decryptE2EE(env.p, aesKey); } catch { return; }
                  if (msg) {
                    handleMsg(msg, rw.sendApp, null, isPin);
                    if (isPin && msg.type === "hello") setTimeout(() => rw.close(), 1500);
                  }
                }
              }, () => { clearInterval(pt); rw.ready = false; });
              if (left.length) s.emit("data", left);
            };
            s.on("data", onD);
            s.on("close", () => { clearInterval(pt); rw.ready = false; if (!rw.closed) setTimeout(connectOnce, 3500); });
            s.on("error", () => {});
          };
          connectOnce();
          return rw;
        }
        fs.watch(ROOT, { recursive: true }, (_, filename) => {
          if (!filename) return;
          const rel = String(filename).split(path.sep).join("/");
          if (rel.split("/").some((p) => IGNORED.has(p) || p.startsWith(".3012")) || isSuppressed(rel)) return;
          const abs = safeResolve(rel);
          if (!abs) return;
          setTimeout(() => {
            try {
              if (!fs.existsSync(abs)) broadcastAll({ type: "delete", path: rel, isDir: false });
              else {
                const st = fs.lstatSync(abs);
                if (!st.isSymbolicLink() && st.isFile() && st.size <= 512 * 1024) {
                  const b = fs.readFileSync(abs);
                  if (isTextBuffer(b)) broadcastAll({ type: "upsert", path: rel, content: b.toString("utf8") });
                }
              }
            } catch {}
          }, 120);
        });
        server.listen(PORT, "0.0.0.0", () => {
          console.log("\\n[3012 PC SYNC E2EE READY] ->", RELAY_BASE);
          console.log("Key :", PERMANENT_KEY);
          if (QUICK_PIN) console.log("PIN :", QUICK_PIN);
          startRelay(PERMANENT_KEY, false);
          if (QUICK_PIN) {
            const pinWorker = startRelay(QUICK_PIN, true);
            if (pinWorker) setTimeout(() => pinWorker.close(), 180000);
          }
        });
        """
    }
}
