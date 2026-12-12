/* Dependency-free remote/navigation regression checks for the deployed ES5 UI.
   Runs the launcher script against a stub DOM and asserts on app state and the
   TV control URLs it would request. */
'use strict';
const fs = require('fs');
const vm = require('vm');
const assert = require('assert');
const path = require('path');

const html = fs.readFileSync(path.join(__dirname, '../dist/index.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
new vm.Script(script);

// ES5 guard: the TV's Opera browser predates these constructs.
const es6 = /(^|[^.\w])(let|const|class)\s|=>|`/m;
assert.ok(!es6.test(script.replace(/'[^'\n]*'/g, "''")), 'launcher script must stay ES5');

const elements = {};
function element(id) {
  if (!elements[id]) elements[id] = { id, className:'', innerHTML:'', textContent:'', style:{}, getAttribute() { return null; } };
  return elements[id];
}
const storage = {};
const requests = [];
const installed = ['com.amazon.bueller.music', 'com.amazon.shoptv.firetv.client', 'com.amazon.firetv.youtube',
  'uk.co.bbc.iplayer', 'com.amazon.firebat', 'com.amazon.spiderpork', 'com.disney.disneyplus', 'com.netflix.ninja',
  'org.jellyfin.androidtv', 'com.esaba.downloader'];
function Request() {
  this.open = (method, url) => { this.url = url; };
  this.send = () => {
    requests.push(this.url);
    this.readyState = 4; this.status = 200;
    if (/^\/cgi-bin\/firetv\?op=(apps|refresh)/.test(this.url)) {
      this.responseText = JSON.stringify({ ok:true, apps:installed.map(p => ({ pkg:p, cmp:p + '/.Main' })) });
    } else { this.responseText = JSON.stringify({ ok:true }); }
    this.onreadystatechange();
  };
}
const window = {
  setInterval() { return 1; }, clearInterval() {}, setTimeout() { return 1; }, clearTimeout() {},
  innerWidth:1280, innerHeight:720,
  localStorage:{ getItem(k) { return k in storage ? storage[k] : null; }, setItem(k, v) { storage[k] = String(v); } }
};
const document = { getElementById:element, documentElement:{ style:{} }, body:{} };
vm.runInNewContext(script, { window, document, XMLHttpRequest:Request, Date, Math, JSON, String });

const app = window.SignalApp;
const key = code => document.onkeydown({ keyCode:code, preventDefault(){} });
const last = () => app.actions[app.actions.length - 1];
const focused = () => app.state.zone === 'rows' ? app.rows[app.state.row].items[app.state.cols[app.state.row]].id : 'settings-chip';

// Fire TV apps: popular first, Amazon system packages hidden, the rest alphabetical.
assert.strictEqual(app.rows[0].items.map(i => i.name).join(),
  'Netflix,YouTube,Disney+,Prime Video,BBC iPlayer,Amazon Music,Downloader,Jellyfin');
assert.strictEqual(app.rows.map(r => r.title).join(), 'Apps,Inputs');
assert.strictEqual(focused(), 'com.netflix.ninja', 'starts on the first app');
assert.ok(element('inputs').innerHTML.indexOf('cell-1-4') > 0, 'Fire TV, HDMI 1-3 and Live TV rendered');
assert.ok(element('inputs').innerHTML.indexOf('cell-1-5') < 0, 'AV/VGA removed');
assert.ok(element('apps').innerHTML.indexOf('/logos/com.netflix.ninja.jpg') > 0, 'apps show their own banners');
assert.ok(requests.indexOf('/cgi-bin/action?name=home') >= 0, 'home load stops a backgrounded TV Netflix');
assert.strictEqual(document.documentElement.style.fontSize, '16px');

// Navigation and launching.
key(39); key(39); assert.strictEqual(focused(), 'com.disney.disneyplus');
key(13); assert.strictEqual(last(), '/cgi-bin/firetv?op=launch&pkg=com.disney.disneyplus');
assert.strictEqual(JSON.parse(storage['signal.last']), 'com.disney.disneyplus');
key(40); assert.strictEqual(focused(), 'org.jellyfin.androidtv', 'down moves through the app grid');
key(40); assert.strictEqual(focused(), 'firetv', 'then to the inputs, Fire TV first');
key(13); assert.strictEqual(last(), '/cgi-bin/firetv?op=home', 'Fire TV opens the stick\'s own home screen');
key(39); key(39); key(39); key(13); assert.strictEqual(last(), '/cgi-bin/action?name=source&index=9');
key(38); assert.strictEqual(focused(), 'org.jellyfin.androidtv');
key(38); key(38); assert.strictEqual(focused(), 'settings-chip');
key(40); assert.strictEqual(focused(), 'com.disney.disneyplus');

// Remote shortcuts.
key(403); assert.strictEqual(last(), '/cgi-bin/firetv?op=launch&pkg=com.netflix.ninja');
key(404); assert.strictEqual(last(), '/cgi-bin/firetv?op=launch&pkg=com.amazon.firetv.youtube');
key(405); assert.strictEqual(last(), '/cgi-bin/firetv?op=launch&pkg=com.disney.disneyplus');
key(50); assert.strictEqual(last(), '/cgi-bin/action?name=source&index=8');
key(48); assert.strictEqual(last(), '/cgi-bin/action?name=source&index=0');
key(52); assert.strictEqual(last(), '/cgi-bin/firetv?op=home', '4 is the Fire TV on HDMI 4');

// Settings sheet.
key(406); assert.strictEqual(app.state.overlay, 'settings');
key(39); assert.strictEqual(element('warmth').className, 'warmth l1');
key(37); assert.strictEqual(element('warmth').className, 'warmth');
key(40); key(13); assert.strictEqual(app.prefs.clock24, false);
key(40); key(40); key(13); assert.ok(requests[requests.length - 1].indexOf('op=refresh') > 0, 'refresh Fire TV apps');
key(461); assert.strictEqual(app.state.overlay, null);

// Back returns to the first app; unhandled keys pass through to the TV.
key(40); key(461); assert.strictEqual(focused(), 'com.netflix.ninja');
assert.strictEqual(key(447), true);

// No weather, game or network panel left behind.
['weather', 'snake', 'game-canvas', 'net-sheet', 'open-meteo'].forEach(word => assert.ok(html.indexOf(word) < 0, word + ' removed'));

console.log('Launcher ES5 check, Fire TV app list/order, launches, inputs, shortcuts, settings and Back passed.');
