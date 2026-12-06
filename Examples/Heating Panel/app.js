const $ = (id) => document.getElementById(id);
const api = window.GlassStudio;

if (!api) {
  $('out').textContent = 'GlassStudio API not available. Turn on JavaScript in Document Settings.';
}

$('fetch').addEventListener('click', async () => {
  $('out').textContent = 'Contacting device…';
  try {
    const r = await api.localFetch($('url').value, { timeout: 10 });
    $('out').textContent = `HTTP ${r.status}\n${r.body ?? '(binary response)'}`;
  } catch (e) {
    $('out').textContent = 'Error: ' + e.message;
  }
});

$('remind').addEventListener('click', async () => {
  try {
    const minutes = Math.max(1, Number($('minutes').value) || 1);
    const r = await api.scheduleReminder({ id: 'heating-check', title: 'Check the heating', body: 'Reminder from Heating Panel', delaySeconds: minutes * 60 });
    $('rem').textContent = 'Scheduled for ' + new Date(r.fireDate).toLocaleString();
  } catch (e) {
    $('rem').textContent = 'Error: ' + e.message;
  }
});

$('list').addEventListener('click', async () => {
  try {
    $('rem').textContent = JSON.stringify(await api.listReminders(), null, 2);
  } catch (e) {
    $('rem').textContent = 'Error: ' + e.message;
  }
});
