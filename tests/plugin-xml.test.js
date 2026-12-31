const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

// Build scripts that add density to cordova's main activity search the whole manifest for this text. If they change an entry
// of the plugin too, cordova does not recognize it at the next prepare and adds it again, and the build fails.
test('no activity contains the text that build scripts change in the main activity', () => {
    const activities = fs.readFileSync(path.join(__dirname, '../plugin.xml'), 'utf8').match(/android:configChanges="[^"]*"/g);
    assert(activities.length);
    assert.deepEqual(activities.filter(text => text.includes('smallestScreenSize|screenLayout')), []);
});
