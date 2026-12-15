/* Shared by the VS Code extension and the generated standalone Node companion. */
function normalizeFsPath(p, pathMod = typeof require === "function" ? require("path") : null) {
  const resolved = pathMod ? pathMod.resolve(p) : p;
  return typeof process !== "undefined" && process.platform === "win32" ? resolved.toLowerCase() : resolved;
}
function syncHasDirtyDocuments(fs, path, documents, targets) {
  const normTargets = targets.map(target => normalizeFsPath(target, path));
  return documents.some(doc => {
    if (!doc.isDirty || !doc.uri?.fsPath) return false;
    let file = doc.uri.fsPath;
    try { file = fs.realpathSync(file); }
    catch {
      try { file = path.join(fs.realpathSync(path.dirname(file)), path.basename(file)); }
      catch { file = path.resolve(file); }
    }
    const normFile = normalizeFsPath(file, path);
    return normTargets.some(target => {
      const prefix = target.endsWith(path.sep) ? target : target + path.sep;
      return normFile === target || normFile.startsWith(prefix);
    });
  });
}
function makeSyncReview(fs, path, crypto, root, canWrite = () => true) {
  const base = fs.realpathSync(root);
  const basePrefix = base.endsWith(path.sep) ? base : base + path.sep;
  const isWin = typeof process !== "undefined" && process.platform === "win32";
  const LIMIT = 8 * 1024 * 1024;
  function isUnsafeSegment(x) {
    if (!x || x === "." || x === ".." || x.includes(":")) return true;
    const norm = x.toLowerCase().replace(/[. ]+$/, "");
    return !norm || norm === ".git" || norm === ".3012" || norm === ".3012meta";
  }
  function resolve(rel) {
    if (typeof rel !== "string" || !rel || rel.includes("\\") || rel.includes("\0") ||
        rel.startsWith("/") || rel.split("/").some(isUnsafeSegment)) throw new Error("Unsafe sync path");
    const target = path.resolve(base, rel);
    const inside = isWin
      ? target.toLowerCase().startsWith(basePrefix.toLowerCase())
      : target.startsWith(basePrefix);
    if (!inside) throw new Error("Outside workspace");
    let current = base;
    for (const part of rel.split("/")) {
      current = path.join(current, part);
      try { if (fs.lstatSync(current).isSymbolicLink()) throw new Error("Symlinks require manual review"); }
      catch (error) { if (error.code !== "ENOENT") throw error; }
    }
    return target;
  }
  function capture(rel) {
    const target = resolve(rel);
    let bytes = 0, count = 0, text = null, type = "missing";
    const hash = crypto.createHash("sha256");
    function visit(file, name) {
      if (++count > 1000) throw new Error("Review exceeds 1000 entries");
      let stat;
      try { stat = fs.lstatSync(file); }
      catch (error) {
        if (error.code === "ENOENT" && name === "") { hash.update("missing"); return; }
        throw error;
      }
      if (stat.isSymbolicLink()) throw new Error("Symlinks require manual review");
      if (stat.isDirectory()) {
        if (name === "") type = "directory";
        hash.update(JSON.stringify(["directory", name]));
        for (const child of fs.readdirSync(file).sort()) visit(path.join(file, child), name ? name + "/" + child : child);
      } else if (stat.isFile()) {
        if (stat.size > 1048576) throw new Error("File exceeds 1 MiB review limit");
        const fd = fs.openSync(file, "r");
        let body;
        try {
          const buffer = Buffer.alloc(1048577);
          let used = 0, n;
          while (used < buffer.length && (n = fs.readSync(fd, buffer, used, buffer.length - used, null)) > 0) used += n;
          body = buffer.subarray(0, used);
        } finally { fs.closeSync(fd); }
        bytes += body.length;
        if (body.length > 1048576 || bytes > LIMIT) throw new Error("Review exceeds 8 MiB");
        hash.update(JSON.stringify(["file", name, body.length]));
        hash.update(body);
        if (name === "") {
          type = "file";
          const decoded = body.toString("utf8");
          if (!body.includes(0) && Buffer.from(decoded, "utf8").equals(body)) text = decoded;
        }
      } else throw new Error("Unsupported filesystem entry");
    }
    visit(target, "");
    return { path: rel, type, content: text, bytes, revision: hash.digest("hex") };
  }
  function read(paths) {
    if (!Array.isArray(paths) || paths.length < 1 || paths.length > 2) throw new Error("Review one change at a time");
    return paths.map(capture);
  }
  function backup(paths, id) {
    const assertSafeDir = p => {
      try {
        const s = fs.lstatSync(p);
        if (!s.isDirectory() || s.isSymbolicLink()) throw new Error("Unsafe backup directory");
      } catch (e) {
        if (e.code !== "ENOENT") throw e;
      }
    };
    const meta = path.join(base, ".3012");
    assertSafeDir(meta);
    const parent = path.join(meta, "sync-backups");
    assertSafeDir(parent);
    fs.mkdirSync(parent, { recursive: true });
    const folder = path.join(parent, id);
    fs.mkdirSync(folder); // Exclusive backup, never replace previous history.
    for (let i = 0; i < paths.length; i++) {
      const source = resolve(paths[i]);
      if (fs.existsSync(source)) fs.cpSync(source, path.join(folder, String(i)), { recursive: true, errorOnExist: true, force: false });
    }
    fs.writeFileSync(path.join(folder, "manifest.json"), JSON.stringify({ paths }), { flag: "wx" });
    const histories = fs.readdirSync(parent).filter(name => /^[a-f0-9-]{36}$/i.test(name))
      .map(name => ({ name, time: fs.lstatSync(path.join(parent, name)).mtimeMs }))
      .sort((a, b) => b.time - a.time);
    for (const old of histories.slice(20)) {
      try { fs.rmSync(path.join(parent, old.name), { recursive: true, force: true }); } catch {}
    }
  }
  function apply(message) {
    if (message.root !== base) throw new Error("PC workspace changed; preview again");
    const change = message.change || {};
    const paths = change.kind === "rename" ? [change.oldPath, change.path] : [change.path];
    const states = read(paths);
    if (!message.expected || states.some(s => message.expected[s.path] !== s.revision)) throw new Error("PC file changed since preview; refresh and review again");
    const targets = paths.map(resolve);
    if (!canWrite(targets)) throw new Error("Unsaved VS Code buffer; save or resolve it on PC first");
    if (!["upsert", "delete", "rename", "mkdir"].includes(change.kind)) throw new Error("Unsupported change");
    if (change.kind === "upsert" && (typeof change.content !== "string" || Buffer.byteLength(change.content) > 1048576)) throw new Error("Invalid content");
    if (change.kind === "upsert" && states[0].type === "directory") throw new Error("Cannot replace a folder with text");
    if (change.kind === "rename" && (states[0].type === "missing" || states[1].type !== "missing")) throw new Error("Rename source missing or destination exists");
    if (change.kind === "mkdir" && !["missing", "directory"].includes(states[0].type)) throw new Error("Destination is not a directory");
    backup(paths, crypto.randomUUID());
    if (change.kind === "upsert") {
      fs.mkdirSync(path.dirname(targets[0]), { recursive: true });
      const temporary = path.join(path.dirname(targets[0]), ".3012-write-" + crypto.randomUUID());
      try {
        fs.writeFileSync(temporary, change.content, { flag: "wx", encoding: "utf8" });
        fs.renameSync(temporary, targets[0]);
      } finally { if (fs.existsSync(temporary)) fs.unlinkSync(temporary); }
    } else if (change.kind === "delete") {
      if (states[0].type !== "missing") fs.rmSync(targets[0], { recursive: true });
    } else if (change.kind === "rename") {
      fs.mkdirSync(path.dirname(targets[1]), { recursive: true });
      fs.renameSync(targets[0], targets[1]);
    } else fs.mkdirSync(targets[0], { recursive: true });
    return { success: true };
  }
  return { read, apply, root: base };
}
if (typeof module !== "undefined") module.exports = { makeSyncReview, syncHasDirtyDocuments, normalizeFsPath };
