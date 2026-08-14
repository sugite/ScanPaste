'use strict';

const state = {
  strings: {},
  historyLimit: 10
};

const boot = document.getElementById('boot');
const app = document.getElementById('app');
const history = document.getElementById('history');
const historyTitle = document.getElementById('history-title');
const refresh = document.getElementById('refresh');
const message = document.getElementById('message');
const toast = document.getElementById('toast');
let toastTimer;

function text(key) {
  return state.strings[key] || key;
}

function report(value, kind = '') {
  message.textContent = value;
  message.className = 'message' + (kind ? ' ' + kind : '');
}

function showToast(value, kind = 'success') {
  clearTimeout(toastTimer);
  toast.textContent = value;
  toast.className = 'toast' + (kind === 'error' ? ' error' : '');
  void toast.offsetWidth;
  toast.classList.add('show');
  toastTimer = setTimeout(
    () => toast.classList.remove('show'),
    kind === 'error' ? 5000 : 1800
  );
}

function selectForManualCopy(node) {
  const selection = window.getSelection();
  const range = document.createRange();
  range.selectNodeContents(node);
  selection.removeAllRanges();
  selection.addRange(range);
  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  node.scrollIntoView({ block: 'center', behavior: reduceMotion ? 'auto' : 'smooth' });
}

async function copyText(value, source) {
  try {
    if (window.isSecureContext && navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(value);
      showToast(text('web.copy_success_toast'));
      return;
    }

    const fallback = document.createElement('textarea');
    fallback.value = value;
    fallback.readOnly = true;
    fallback.className = 'copy-fallback';
    document.body.appendChild(fallback);
    fallback.focus();
    fallback.select();
    fallback.setSelectionRange(0, value.length);
    const copied = document.execCommand('copy');
    fallback.remove();

    if (copied) {
      showToast(text('web.copy_success_toast'));
    } else {
      selectForManualCopy(source);
      showToast(text('web.manual_copy'), 'error');
    }
  } catch (_) {
    selectForManualCopy(source);
    showToast(text('web.manual_copy'), 'error');
  }
}

function renderHistory(entries) {
  history.replaceChildren();
  historyTitle.textContent = `${text('web.history')} · ${entries.length}/${state.historyLimit}`;

  if (!entries.length) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = text('web.empty_history');
    history.appendChild(empty);
    return;
  }

  entries.forEach((entry, index) => {
    const item = document.createElement('article');
    item.className = 'history-item' + (index === 0 ? ' latest' : '');

    const meta = document.createElement('div');
    meta.className = 'history-meta';

    const position = document.createElement('span');
    position.className = index === 0 ? 'badge' : '';
    position.textContent = index === 0 ? text('web.latest') : `#${index + 1}`;
    meta.appendChild(position);

    const capturedAt = new Date(entry.capturedAt);
    if (!Number.isNaN(capturedAt.getTime())) {
      const time = document.createElement('time');
      time.dateTime = entry.capturedAt;
      time.textContent = new Intl.DateTimeFormat(undefined, {
        hour: '2-digit',
        minute: '2-digit'
      }).format(capturedAt);
      meta.appendChild(time);
    }

    const clipboardText = document.createElement('pre');
    clipboardText.className = 'history-text';
    clipboardText.tabIndex = 0;
    clipboardText.textContent = entry.text || '';

    const copyButton = document.createElement('button');
    copyButton.type = 'button';
    copyButton.className = 'copy-item';
    copyButton.textContent = text('web.copy_item');
    copyButton.addEventListener('click', () => copyText(entry.text || '', clipboardText));

    item.append(meta, clipboardText, copyButton);
    history.appendChild(item);
  });
}

function applyConfig(config) {
  state.strings = config.strings || {};
  state.historyLimit = Number.isInteger(config.historyLimit) ? config.historyLimit : 10;
  document.documentElement.lang = config.language || 'en';

  document.getElementById('connection-label').textContent = text('web.connection');
  document.getElementById('heading').textContent = text('web.heading');
  document.getElementById('lede').textContent = text('web.lede');
  refresh.textContent = text('web.refresh');
  document.getElementById('footer').textContent = text('web.footer');
  report(text('web.expiry_note'));
  renderHistory([]);
}

function readToken() {
  try {
    return decodeURIComponent(location.hash.slice(1));
  } catch (_) {
    return '';
  }
}

async function refreshHistory(token) {
  refresh.disabled = true;
  refresh.classList.add('busy');
  report(text('web.reading'));

  try {
    const response = await fetch('/api/clipboard', {
      method: 'GET',
      cache: 'no-store',
      headers: { 'X-ScanPaste-Token': token }
    });
    const payload = await response.json();
    if (!response.ok || !payload.ok) {
      throw new Error(payload.error || text('web.error.read_failed'));
    }

    const entries = Array.isArray(payload.entries) ? payload.entries : [];
    renderHistory(entries);
    if (payload.warning) {
      report(payload.warning, 'error');
    } else {
      report(entries.length ? text('web.read_success') : text('web.empty'), 'success');
    }
  } catch (error) {
    report(error.message || text('web.error.connection_failed'), 'error');
  } finally {
    refresh.disabled = false;
    refresh.classList.remove('busy');
  }
}

async function initialize() {
  try {
    const response = await fetch('/api/config', { cache: 'no-store' });
    if (!response.ok) throw new Error('config');
    const config = await response.json();
    applyConfig(config);

    const token = readToken();
    if (!token) {
      report(text('web.error.missing_token'), 'error');
      refresh.disabled = true;
    } else {
      refresh.addEventListener('click', () => refreshHistory(token));
    }

    boot.hidden = true;
    app.hidden = false;
  } catch (_) {
    boot.classList.add('error');
    boot.querySelector('.boot-mark').textContent = 'ScanPaste unavailable';
  }
}

initialize();
