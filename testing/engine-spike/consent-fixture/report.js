// SPDX-License-Identifier: MPL-2.0
function show(value) {
  if (value) document.querySelector('pre').textContent = JSON.stringify(value, null, 2);
}
chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'local') show(changes.observation?.newValue);
});
chrome.storage.local.get('observation').then(values => show(values.observation));
