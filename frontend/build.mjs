import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { gzipSync } from 'node:zlib';
import { fileURLToPath } from 'node:url';
import fs from 'node:fs';
import path from 'node:path';
process.chdir(path.dirname(fileURLToPath(import.meta.url)));
fs.mkdirSync('dist',{recursive:true});
const bootstrap = 'browser/bootstrap.js';
const check = spawnSync(process.execPath,['--check',bootstrap],{stdio:'inherit'});
if (check.status !== 0) process.exit(check.status || 1);
// Cascade layers, lowest first: the startup paint in elm.html, the vendored component
// library, then the application. styles.css therefore overrides library defaults by layer
// order alone, without extra specificity or !important. elm.html declares the same order.
const LAYERS = '@layer startup, da, app;';
const styles = fs.readFileSync('styles.css','utf8');
const html = fs.readFileSync('assets/elm.html','utf8');
if (!html.includes(LAYERS)) throw new Error(`assets/elm.html must declare "${LAYERS}" before any other stylesheet`);
// The startup paint must match the theme tokens it stands in for until app.css loads.
const token = (block, name) => block.match(new RegExp(`(?:^|[\\s;{])${name}:\\s*([^;]+);`))?.[1].trim();
const lightTokens = styles.match(/:root\s*\{[^}]*\}/)?.[0] ?? '', darkTokens = styles.match(/:root\[data-theme="dark"\]\s*\{[^}]*\}/)?.[0] ?? '';
const startupLight = html.match(/:root\{background:([^;]+);color:([^;}]+)/), startupDark = html.match(/:root\[data-theme=dark\]\{background:([^;]+);color:([^;}]+)/);
for (const [startup, tokens, theme] of [[startupLight, lightTokens, 'light'], [startupDark, darkTokens, 'dark']]) {
 if (!startup || startup[1] !== token(tokens,'--bg') || startup[2] !== token(tokens,'--text'))
  throw new Error(`assets/elm.html ${theme} startup colors must equal the styles.css --bg/--text tokens`);
}
const run = spawnSync('node_modules/.bin/elm',['make','elm/Main.elm','--optimize','--output=dist/elm.js'],{stdio:'inherit'});
if (run.status !== 0) process.exit(run.status || 1);
const library = fs.readFileSync('node_modules/da-components/styles/da-components.css','utf8');
fs.writeFileSync('dist/app.css',`${LAYERS}\n@layer da {\n${library}\n}\n@layer app {\n${styles}\n}\n`);
const sources = ['dist/elm.js',bootstrap,'bridge.js','dist/app.css','node_modules/da-components/browser/da-components.js'];
const hash = createHash('sha256');
for (const file of sources) hash.update(fs.readFileSync(file));
const version = hash.digest('hex').slice(0,16), dir = `dist/assets/${version}`;
let previous = '';
try { previous = fs.readFileSync('dist/asset-hashes.txt','utf8').trim(); } catch {}
fs.mkdirSync(dir,{recursive:true});
for (const [source,target] of [['dist/elm.js','elm.js'],[bootstrap,'bootstrap.js'],['bridge.js','bridge.js'],['dist/app.css','app.css'],['node_modules/da-components/browser/da-components.js','da-components.js']]) {
 const bytes = fs.readFileSync(source); fs.writeFileSync(`${dir}/${target}`,bytes); fs.writeFileSync(`${dir}/${target}.gz`,gzipSync(bytes,{level:9}));
}
fs.writeFileSync('dist/app.html',html.replaceAll('__ASSETS__',`assets/${version}`));
fs.writeFileSync('dist/asset-hashes.txt',`${version}\n`);
fs.unlinkSync('dist/elm.js');
fs.unlinkSync('dist/app.css');
// Keep this build and the previous one (a page loaded before the rebuild may still request
// it); remove older hashed asset directories so they do not accumulate.
for (const entry of fs.readdirSync('dist/assets',{withFileTypes:true})) {
 if (entry.isDirectory() && /^[0-9a-f]{16}$/.test(entry.name) && entry.name !== version && entry.name !== previous)
  fs.rmSync(`dist/assets/${entry.name}`,{recursive:true,force:true});
}
console.log(`Built Elm frontend: ${version}`);
