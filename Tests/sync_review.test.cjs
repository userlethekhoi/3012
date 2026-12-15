const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const crypto = require("node:crypto");
const net = require("node:net");
const { spawn } = require("node:child_process");
const { makeSyncReview, syncHasDirtyDocuments, normalizeFsPath } = require("../Tools/vscode-3012-sync/sync_review");

const folder = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "3012-sync-review-")));
const other = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "3012-sync-outside-")));
let child, socket;
function request(review, change) {
  const paths = change.kind === "rename" ? [change.oldPath, change.path] : [change.path];
  return { root: review.root, change, expected: Object.fromEntries(review.read(paths).map(x => [x.path, x.revision])) };
}
function coreCases() {
  const review = makeSyncReview(fs, path, crypto, folder);
  fs.writeFileSync(path.join(folder, "main.py"), "print('Tiếng Việt 🙂')");
  const first = request(review, { kind: "upsert", path: "main.py", content: "updated" });
  fs.writeFileSync(path.join(folder, "main.py"), "changed");
  assert.throws(() => review.apply(first), /changed/);
  assert.equal(fs.readFileSync(path.join(folder, "main.py"), "utf8"), "changed");
  const alias = path.join(other, "alias");
  fs.symlinkSync(folder, alias, "dir");
  assert(syncHasDirtyDocuments(fs, path, [{ isDirty: true, uri: { fsPath: path.join(alias, "main.py") } }], [path.join(folder, "main.py")]));
  assert(!syncHasDirtyDocuments(fs, path, [{ isDirty: false, uri: { fsPath: path.join(alias, "main.py") } }], [path.join(folder, "main.py")]));
  fs.unlinkSync(alias);
  const expectedNorm = process.platform === "win32"
    ? path.resolve(folder, "main.py").toLowerCase()
    : path.resolve(folder, "main.py");
  assert.equal(normalizeFsPath(path.join(folder, "sub", "..", "main.py"), path), expectedNorm);
  const origPlatformDesc = Object.getOwnPropertyDescriptor(process, "platform");
  if (origPlatformDesc && origPlatformDesc.configurable) {
    const mockFs = { realpathSync: p => p };
    try {
      Object.defineProperty(process, "platform", { value: "win32", configurable: true });
      assert.equal(
        normalizeFsPath("C:\\Users\\Dev\\Proj\\Sub\\..\\Main.PY", path.win32),
        "c:\\users\\dev\\proj\\main.py"
      );
      assert(syncHasDirtyDocuments(
        mockFs,
        path.win32,
        [{ isDirty: true, uri: { fsPath: "C:\\Users\\Dev\\Proj\\SRC\\App.swift" } }],
        ["c:\\users\\dev\\proj\\src\\app.swift"]
      ));
      assert(syncHasDirtyDocuments(
        mockFs,
        path.win32,
        [{ isDirty: true, uri: { fsPath: "D:\\Work\\Repo\\Sub\\Index.JS" } }],
        ["d:\\work\\repo"]
      ));
      assert(!syncHasDirtyDocuments(
        mockFs,
        path.win32,
        [{ isDirty: true, uri: { fsPath: "D:\\Work\\Repo2\\Index.JS" } }],
        ["d:\\work\\repo"]
      ));
      assert(!syncHasDirtyDocuments(
        mockFs,
        path.win32,
        [{ isDirty: false, uri: { fsPath: "C:\\Users\\Dev\\Proj\\SRC\\App.swift" } }],
        ["c:\\users\\dev\\proj\\src\\app.swift"]
      ));
      Object.defineProperty(process, "platform", { value: "linux", configurable: true });
      assert.equal(normalizeFsPath("/Tmp/CaseTest/Main.PY", path.posix), "/Tmp/CaseTest/Main.PY");
      assert(!syncHasDirtyDocuments(
        mockFs,
        path.posix,
        [{ isDirty: true, uri: { fsPath: "/Tmp/CaseTest/Main.PY" } }],
        ["/tmp/casetest/main.py"]
      ));
    } finally {
      Object.defineProperty(process, "platform", origPlatformDesc);
    }
  }
  const fresh = request(review, first.change);
  assert.throws(() => review.apply({ ...fresh, root: other }), /workspace changed/);
  const dirty = makeSyncReview(fs, path, crypto, folder, () => false);
  assert.throws(() => dirty.apply(fresh), /Unsaved/);
  assert.equal(review.apply(fresh).success, true);
  assert.equal(fs.readFileSync(path.join(folder, "main.py"), "utf8"), "updated");
  const backups = fs.readdirSync(path.join(folder, ".3012", "sync-backups"));
  assert(backups.some(id => fs.readFileSync(path.join(folder, ".3012", "sync-backups", id, "0"), "utf8") === "changed"));
  for (const invalid of [
    "../outside",
    "/absolute",
    "a/../b",
    ".git/config",
    ".GIT/config",
    ".Git/hooks/pre-commit",
    ".git./config",
    ".3012/token",
    ".3012./x",
    ".3012meta /y",
    "a\\b"
  ]) {
    assert.throws(() => review.read([invalid]), `Expected sync_review to reject ${invalid}`);
  }
  fs.writeFileSync(path.join(other, "secret"), "outside");
  fs.symlinkSync(other, path.join(folder, "escape"), "dir");
  assert.throws(() => review.read(["escape/secret"]), /Symlinks/);
  fs.unlinkSync(path.join(folder, "escape"));
  fs.mkdirSync(path.join(folder, "tree"));
  fs.writeFileSync(path.join(folder, "tree", "a"), "one");
  const rename = request(review, { kind: "rename", oldPath: "tree", path: "renamed" });
  fs.writeFileSync(path.join(folder, "tree", "a"), "two");
  assert.throws(() => review.apply(rename), /changed/);
  review.apply(request(review, rename.change));
  assert.equal(fs.readFileSync(path.join(folder, "renamed", "a"), "utf8"), "two");
  fs.writeFileSync(path.join(folder, "exists"), "keep");
  assert.throws(() => review.apply(request(review, { kind: "rename", oldPath: "main.py", path: "exists" })), /destination exists/);
  assert.equal(fs.readFileSync(path.join(folder, "exists"), "utf8"), "keep");
  const deletion = request(review, { kind: "delete", path: "renamed" });
  review.apply(deletion);
  assert.equal(fs.existsSync(path.join(folder, "renamed")), false);
  review.apply(request(review, { kind: "mkdir", path: "empty/sub" }));
  assert(fs.statSync(path.join(folder, "empty", "sub")).isDirectory());
  fs.writeFileSync(path.join(folder, "large"), Buffer.alloc(1048577));
  assert.throws(() => review.read(["large"]), /limit/);
  fs.unlinkSync(path.join(folder, "large"));
  fs.writeFileSync(path.join(folder, "binary"), Buffer.from([0, 255]));
  assert.equal(review.read(["binary"])[0].content, null);
  fs.writeFileSync(path.join(folder, "same-size"), "aaa");
  const state = request(review, { kind: "upsert", path: "same-size", content: "ccc" });
  const times = fs.statSync(path.join(folder, "same-size"));
  fs.writeFileSync(path.join(folder, "same-size"), "bbb");
  fs.utimesSync(path.join(folder, "same-size"), times.atime, times.mtime);
  assert.throws(() => review.apply(state), /changed/);
}

function frame(value) {
  const body = Buffer.from(JSON.stringify(value));
  const mask = crypto.randomBytes(4);
  let head;
  if (body.length < 126) head = Buffer.from([0x81, 0x80 | body.length]);
  else { head = Buffer.alloc(4); head[0] = 0x81; head[1] = 0xfe; head.writeUInt16BE(body.length, 2); }
  const encoded = Buffer.from(body);
  for (let i = 0; i < encoded.length; i++) encoded[i] ^= mask[i % 4];
  return Buffer.concat([head, mask, encoded]);
}
async function companionCases(script) {
  const scriptSrc = fs.readFileSync(script, "utf8");
  const watchIdx = scriptSrc.indexOf("fs.watch(ROOT");
  assert(watchIdx >= 0, "Expected fs.watch(ROOT, ...) in companion script");
  assert(scriptSrc.slice(Math.max(0, watchIdx - 120), watchIdx).includes("try {"), "Expected fs.watch(ROOT, ...) wrapped in try {");
  assert(scriptSrc.includes("detached: isPosix"), "Expected detached: isPosix in companion script exec_cmd");
  assert(scriptSrc.includes("finish(124,"), "Expected timeout exit 124 in companion script exec_cmd");
  const server = net.createServer();
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  const port = server.address().port;
  await new Promise(resolve => server.close(resolve));
  child = spawn(process.execPath, [script, "--dir", folder, "--port", String(port), "--key", "test-review", "--relay", "http://127.0.0.1:1"],
    { stdio: ["ignore", "pipe", "pipe"] });
  let log = "";
  child.stdout.on("data", d => { log += d; });
  child.stderr.on("data", d => { log += d; });
  for (let i = 0; i < 100; i++) {
    if (child.exitCode !== null) throw new Error("Companion failed: " + log);
    try {
      socket = await new Promise((resolve, reject) => {
        const stream = net.connect(port, "127.0.0.1", () => resolve(stream));
        stream.on("error", reject);
      });
      break;
    } catch { await new Promise(r => setTimeout(r, 30)); }
  }
  assert(socket, "Companion did not start: " + log);
  let buffer = Buffer.alloc(0), upgraded = false;
  const received = [];
  socket.on("data", chunk => {
    buffer = Buffer.concat([buffer, chunk]);
    if (!upgraded) {
      const end = buffer.indexOf("\r\n\r\n");
      if (end < 0) return;
      assert(buffer.subarray(0, end).toString().includes("101"));
      buffer = buffer.subarray(end + 4);
      upgraded = true;
    }
    while (buffer.length >= 2) {
      let size = buffer[1] & 0x7f, offset = 2;
      if (size === 126) { if (buffer.length < 4) return; size = buffer.readUInt16BE(2); offset = 4; }
      if (size === 127) { if (buffer.length < 10) return; size = Number(buffer.readBigUInt64BE(2)); offset = 10; }
      if (buffer.length < offset + size) return;
      const opcode = buffer[0] & 15;
      const data = buffer.subarray(offset, offset + size);
      buffer = buffer.subarray(offset + size);
      if (opcode === 1) received.push(JSON.parse(data));
    }
  });
  socket.write("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: " + crypto.randomBytes(16).toString("base64") + "\r\n\r\n");
  async function wait(type, id) {
    for (let i = 0; i < 150; i++) {
      const index = received.findIndex(x => x.type === type && (!id || x.id === id));
      if (index >= 0) return received.splice(index, 1)[0];
      await new Promise(r => setTimeout(r, 20));
    }
    throw new Error("Missing " + type + ": " + log);
  }
  while (!upgraded) await new Promise(r => setTimeout(r, 10));
  socket.write(frame({ type: "hello", token: "test-review" }));
  const welcome = await wait("welcome");
  assert.equal(welcome.reviewProtocol, 1);
  const peerID = welcome.reviewPeerID;
  assert(peerID);
  // Post-LAN-upgrade second hello must also receive a valid welcome reply.
  socket.write(frame({ type: "hello", token: "test-review" }));
  const secondWelcome = await wait("welcome");
  assert.equal(secondWelcome.reviewProtocol, 1);
  assert.equal(secondWelcome.reviewPeerID, peerID);
  socket.write(frame({ type: "review_read", peerID, id: "read-1", paths: ["main.py"] }));
  const before = await wait("review_state", "read-1");
  fs.writeFileSync(path.join(folder, "main.py"), "external edit");
  socket.write(frame({ type: "review_apply", peerID, id: "apply-stale", root: before.root,
    change: { kind: "upsert", path: "main.py", content: "new from mobile" },
    expected: { "main.py": before.entries[0].revision } }));
  assert.equal((await wait("review_result", "apply-stale")).success, false);
  assert.equal(fs.readFileSync(path.join(folder, "main.py"), "utf8"), "external edit");
  socket.write(frame({ type: "review_read", peerID, id: "read-2", paths: ["main.py"] }));
  const current = await wait("review_state", "read-2");
  socket.write(frame({ type: "review_apply", peerID: "wrong-instance", id: "wrong-instance", root: current.root,
    change: { kind: "upsert", path: "main.py", content: "must not write" }, expected: { "main.py": current.entries[0].revision } }));
  assert.equal((await wait("review_result", "wrong-instance")).success, false);
  assert.equal(fs.readFileSync(path.join(folder, "main.py"), "utf8"), "external edit");
  socket.write(frame({ type: "review_apply", peerID, id: "apply-ok", root: current.root,
    change: { kind: "upsert", path: "main.py", content: "new from mobile" },
    expected: { "main.py": current.entries[0].revision } }));
  assert.equal((await wait("review_result", "apply-ok")).success, true);
  assert.equal(fs.readFileSync(path.join(folder, "main.py"), "utf8"), "new from mobile");
  for (const [idx, blockedPath] of [".GIT/config", ".Git/hooks/pre-commit", ".git./config", ".3012./x", ".3012meta /y"].entries()) {
    const readId = `blocked-read-${idx}`;
    socket.write(frame({ type: "review_read", peerID, id: readId, paths: [blockedPath] }));
    const readRes = await wait("review_state", readId);
    assert.equal(readRes.success, false, `Expected companion review_read to reject ${blockedPath}`);
    const applyId = `blocked-apply-${idx}`;
    socket.write(frame({
      type: "review_apply",
      peerID,
      id: applyId,
      root: current.root,
      change: { kind: "upsert", path: blockedPath, content: "blocked" },
      expected: { [blockedPath]: "none" }
    }));
    const applyRes = await wait("review_result", applyId);
    assert.equal(applyRes.success, false, `Expected companion review_apply to reject ${blockedPath}`);
  }
}
function relayAndTemplateCases() {
  const repoRoot = path.resolve(__dirname, "..");
  const buildServerPath = path.join(repoRoot, "BuildServer", "server", "build_server.py");
  const buildServerSrc = fs.readFileSync(buildServerPath, "utf8");
  const tplStart = buildServerSrc.indexOf('SYNC_MJS_TEMPLATE = r"""');
  assert(tplStart >= 0, "Expected SYNC_MJS_TEMPLATE in build_server.py");
  const tplBodyStart = tplStart + 'SYNC_MJS_TEMPLATE = r"""'.length;
  const tplEnd = buildServerSrc.indexOf('"""', tplBodyStart);
  assert(tplEnd > tplBodyStart, "Expected closing triple quote for SYNC_MJS_TEMPLATE");
  const syncTemplate = buildServerSrc.slice(tplBodyStart, tplEnd);

  const protoStart = syncTemplate.indexOf("function handleProtocolMessage(");
  const protoEnd = syncTemplate.indexOf("function broadcastEverywhere(", protoStart);
  assert(protoStart >= 0 && protoEnd > protoStart, "Expected handleProtocolMessage in SYNC_MJS_TEMPLATE");
  const protoBody = syncTemplate.slice(protoStart, protoEnd);
  assert(protoBody.includes('msg.type === "hello"'), "SYNC_MJS_TEMPLATE handleProtocolMessage must handle post-LAN-upgrade hello");
  assert(protoBody.includes('type: "welcome"'), "SYNC_MJS_TEMPLATE handleProtocolMessage hello branch must reply with welcome");
  assert(protoBody.includes("detached: isPosix"), "SYNC_MJS_TEMPLATE exec_cmd must spawn detached on POSIX");
  assert(protoBody.includes("finish(124,"), "SYNC_MJS_TEMPLATE exec_cmd must return exitCode 124 immediately on timeout");

  const relayPathExpr = /const wsPath = ([^;]+);\s*\r?\n\s*const pathWithQuery = ([^;]+);/;
  const tplMatch = syncTemplate.match(relayPathExpr);
  assert(tplMatch, "Expected wsPath / pathWithQuery normalization in SYNC_MJS_TEMPLATE");
  const evalTplRelayPath = new Function("rawUrl", `const u = new URL(rawUrl); const wsPath = ${tplMatch[1]}; const pathWithQuery = ${tplMatch[2]}; return pathWithQuery;`);
  assert.equal(evalTplRelayPath("https://build.kaydus.xyz"), "/v1/sync");
  assert.equal(evalTplRelayPath("https://build.kaydus.xyz/"), "/v1/sync");
  assert.equal(evalTplRelayPath("https://build.kaydus.xyz/?room=1"), "/v1/sync?room=1");
  assert.equal(evalTplRelayPath("wss://build.kaydus.xyz/v1/sync"), "/v1/sync");
  assert.equal(evalTplRelayPath("wss://relay.example.com/custom/ws?k=1"), "/custom/ws?k=1");

  const extPath = path.join(repoRoot, "Tools", "vscode-3012-sync", "extension.js");
  const extSrc = fs.readFileSync(extPath, "utf8");
  const extMatch = extSrc.match(relayPathExpr);
  assert(extMatch, "Expected wsPath / pathWithQuery normalization in Tools/vscode-3012-sync/extension.js");
  const evalExtRelayPath = new Function("rawUrl", `const u = new URL(rawUrl); const wsPath = ${extMatch[1]}; const pathWithQuery = ${extMatch[2]}; return pathWithQuery;`);
  assert.equal(evalExtRelayPath("https://build.kaydus.xyz"), "/v1/sync");
  assert.equal(evalExtRelayPath("https://build.kaydus.xyz/"), "/v1/sync");
  assert.equal(evalExtRelayPath("https://build.kaydus.xyz/?room=1"), "/v1/sync?room=1");
  assert.equal(evalExtRelayPath("wss://build.kaydus.xyz/v1/sync"), "/v1/sync");
  assert.equal(evalExtRelayPath("wss://relay.example.com/custom/ws?k=1"), "/custom/ws?k=1");
  assert(extSrc.includes("detached: isPosix"), "extension.js exec_cmd must spawn detached on POSIX");
  assert(extSrc.includes("finish(124,"), "extension.js exec_cmd must return exitCode 124 immediately on timeout");
}
(async () => {
  try {
    coreCases();
    relayAndTemplateCases();
    if (process.argv[2]) await companionCases(path.resolve(process.argv[2]));
    console.log("Sync review passed: stale bytes, dirty-buffer gate, root binding, backups, folders, collisions, symlinks, budgets, relay path normalization and generated-companion WebSocket protocol.");
  } finally {
    if (socket) socket.destroy();
    if (child && child.exitCode === null) {
      child.kill("SIGTERM");
      await new Promise(resolve => { child.once("exit", resolve); setTimeout(resolve, 1500).unref(); });
      if (child.exitCode === null) child.kill("SIGKILL");
    }
    fs.rmSync(folder, { recursive: true, force: true });
    fs.rmSync(other, { recursive: true, force: true });
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
