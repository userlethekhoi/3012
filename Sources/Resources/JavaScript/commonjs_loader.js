(function (global) {
    'use strict';
    const cache = Object.create(null);
    function dirname(path) { const i = path.lastIndexOf('/'); return i < 0 ? '.' : path.slice(0, i); }
    function loader(parent) {
        function require(name) {
            if (typeof name !== 'string') throw new TypeError('require expects a module name');
            const resolved = JSON.parse(global.__3012ResolveModule(name, parent));
            if (resolved.error) throw new Error(resolved.error);
            if (cache[resolved.path]) return cache[resolved.path].exports;
            const module = { exports: {} };
            cache[resolved.path] = module; // Before evaluation: CommonJS cycles share partial exports.
            try {
                if (resolved.json) module.exports = JSON.parse(resolved.source.replace(/^\uFEFF/, ''));
                else new Function('exports', 'require', 'module', '__filename', '__dirname',
                    resolved.source.replace(/^\uFEFF/, '').replace(/^#![^\n]*(\n|$)/, '') + '\n//# sourceURL=' + resolved.path.replace(/[\r\n\u2028\u2029]/g, ''))
                    .call(module.exports, module.exports, loader(resolved.path), module, resolved.path, dirname(resolved.path));
            } catch (error) { delete cache[resolved.path]; throw error; }
            return module.exports;
        }
        return require;
    }
    global.__3012RunCommonJS = function (source, entry) {
        const module = { exports: {} };
        cache[entry] = module;
        global.require = loader(entry);
        global.module = module;
        global.exports = module.exports;
        global.__filename = entry;
        global.__dirname = dirname(entry);
        return new Function('exports', 'require', 'module', '__filename', '__dirname',
            source.replace(/^\uFEFF/, '').replace(/^#![^\n]*(\n|$)/, '') + '\n//# sourceURL=' + entry.replace(/[\r\n\u2028\u2029]/g, ''))
            .call(module.exports, module.exports, global.require, module, entry, dirname(entry));
    };
})(this);
