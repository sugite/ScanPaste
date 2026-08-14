'use strict';

const state = {
  strings: {},
  historyLimit: 10,
  token: '',
  objectURLs: []
};

const boot = document.getElementById('boot');
const app = document.getElementById('app');
const history = document.getElementById('history');
const historyTitle = document.getElementById('history-title');
const refresh = document.getElementById('refresh');
const message = document.getElementById('message');
const toast = document.getElementById('toast');
const imageDialog = document.getElementById('image-dialog');
const dialogImage = document.getElementById('dialog-image');
const dialogTitle = document.getElementById('dialog-title');
const dialogMeta = document.getElementById('dialog-meta');
const dialogHint = document.getElementById('dialog-hint');
const dialogShare = document.getElementById('dialog-share');
const dialogDownload = document.getElementById('dialog-download');
const unavailableFallback = /^zh(?:-|$)/i.test(navigator.language || '')
  ? 'ScanPaste 暂时不可用'
  : 'ScanPaste unavailable';
let dialogBlobURL = '';
let dialogFile = null;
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
  toastTimer = setTimeout(() => toast.classList.remove('show'), kind === 'error' ? 5000 : 1800);
}

function readToken() {
  try {
    const token = decodeURIComponent(location.hash.slice(1));
    return /^[A-Za-z0-9_-]{24}$/.test(token) ? token : '';
  } catch (_) {
    return '';
  }
}

async function authenticatedFetch(path) {
  if (!state.token) throw new Error(text('web.error.missing_token'));
  return fetch(path, {
    method: 'GET',
    cache: 'no-store',
    headers: { 'X-ScanPaste-Token': state.token }
  });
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
    if (copied) showToast(text('web.copy_success_toast'));
    else throw new Error('copy');
  } catch (_) {
    selectForManualCopy(source);
    showToast(text('web.manual_copy'), 'error');
  }
}

function humanSize(value) {
  const bytes = Number(value) || 0;
  if (bytes < 1024) return `${bytes} B`;
  const units = ['KiB', 'MiB', 'GiB', 'TiB'];
  let size = bytes / 1024;
  let unit = 0;
  while (size >= 1024 && unit < units.length - 1) { size /= 1024; unit += 1; }
  return `${size < 10 ? size.toFixed(1) : Math.round(size)} ${units[unit]}`;
}

function makeButton(label, className, handler) {
  const button = document.createElement('button');
  button.type = 'button';
  button.className = className;
  button.textContent = label;
  button.addEventListener('click', handler);
  return button;
}

function entryMeta(entry, index) {
  const meta = document.createElement('div');
  meta.className = 'history-meta';
  const position = document.createElement('span');
  position.className = index === 0 ? 'badge' : '';
  position.textContent = index === 0 ? text('web.latest') : `#${index + 1}`;
  meta.appendChild(position);

  const kind = document.createElement('span');
  kind.className = 'kind';
  kind.textContent = text(`web.${entry.kind || 'text'}`);
  meta.appendChild(kind);

  const capturedAt = new Date(entry.capturedAt);
  if (!Number.isNaN(capturedAt.getTime())) {
    const time = document.createElement('time');
    time.dateTime = entry.capturedAt;
    time.textContent = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit' }).format(capturedAt);
    meta.appendChild(time);
  }
  return meta;
}

async function loadThumbnail(entry, image) {
  try {
    const response = await authenticatedFetch(`/api/history/${entry.id}/thumbnail`);
    if (!response.ok) throw new Error('thumbnail');
    const url = URL.createObjectURL(await response.blob());
    state.objectURLs.push(url);
    if (image.isConnected) image.src = url;
    else URL.revokeObjectURL(url);
  } catch (_) {
    if (image.isConnected) image.closest('.image-preview').classList.add('failed');
  }
}

async function fetchFullImage(entry) {
  const response = await authenticatedFetch(`/api/history/${entry.id}/image`);
  if (!response.ok) {
    let error = text('web.image_load_failed');
    try { error = (await response.json()).error || error; } catch (_) {}
    throw new Error(error);
  }
  return response.blob();
}

async function openImage(entry, button) {
  button.disabled = true;
  button.classList.add('busy');
  try {
    const blob = await fetchFullImage(entry);
    clearDialogImage();
    dialogBlobURL = URL.createObjectURL(blob);
    dialogFile = new File([blob], `ScanPaste-${entry.id}.png`, { type: 'image/png' });
    dialogImage.src = dialogBlobURL;
    dialogTitle.textContent = text('web.image');
    dialogMeta.textContent = `${entry.image.width} × ${entry.image.height} · ${humanSize(entry.image.byteCount)}`;
    dialogHint.textContent = text('web.image_hint');
    const canShare = Boolean(navigator.share && navigator.canShare && navigator.canShare({ files: [dialogFile] }));
    dialogShare.hidden = !canShare;
    imageDialog.showModal();
  } catch (error) {
    showToast(error.message || text('web.image_load_failed'), 'error');
  } finally {
    button.disabled = false;
    button.classList.remove('busy');
  }
}

function clearDialogImage() {
  if (dialogBlobURL) URL.revokeObjectURL(dialogBlobURL);
  dialogBlobURL = '';
  dialogFile = null;
  dialogImage.removeAttribute('src');
}

async function shareDialogImage() {
  if (!dialogFile) return;
  try { await navigator.share({ files: [dialogFile], title: 'ScanPaste' }); }
  catch (error) { if (error.name !== 'AbortError') showToast(text('web.image_load_failed'), 'error'); }
}

function downloadDialogImage() {
  if (!dialogBlobURL || !dialogFile) return;
  const link = document.createElement('a');
  link.href = dialogBlobURL;
  link.download = dialogFile.name;
  document.body.appendChild(link);
  link.click();
  link.remove();
  showToast(text('web.download_started'));
}

async function downloadFile(entryID, file, button) {
  button.disabled = true;
  button.classList.add('busy');
  report(text('web.preparing_download'));
  try {
    const response = await authenticatedFetch(`/api/history/${entryID}/files/${file.id}/ticket`);
    const payload = await response.json();
    if (!response.ok || !payload.ok || !payload.url) throw new Error(payload.error || text('web.error.file_unavailable'));
    const validation = await fetch(payload.url, { method: 'HEAD', cache: 'no-store' });
    if (!validation.ok) {
      let message = text('web.error.file_unavailable');
      try {
        const validationPayload = await validation.json();
        message = validationPayload.error || message;
      } catch (_) {}
      throw new Error(message);
    }
    const link = document.createElement('a');
    link.href = payload.url;
    link.download = file.name || '';
    document.body.appendChild(link);
    link.click();
    link.remove();
    report(text('web.download_started'), 'success');
    showToast(text('web.download_started'));
  } catch (error) {
    report(error.message || text('web.error.file_unavailable'), 'error');
  } finally {
    button.disabled = false;
    button.classList.remove('busy');
  }
}

function renderText(entry, item) {
  const clipboardText = document.createElement('pre');
  clipboardText.className = 'history-text';
  clipboardText.tabIndex = 0;
  clipboardText.textContent = entry.text || '';
  const actions = document.createElement('div');
  actions.className = 'entry-actions';
  actions.appendChild(makeButton(text('web.copy_item'), 'primary-action', () => copyText(entry.text || '', clipboardText)));
  item.append(clipboardText, actions);
}

function renderImage(entry, item) {
  const preview = document.createElement('div');
  preview.className = 'image-preview';
  const image = document.createElement('img');
  image.alt = text('web.image');
  image.loading = 'lazy';
  preview.appendChild(image);
  const details = document.createElement('p');
  details.className = 'asset-details';
  details.textContent = `${entry.image.width} × ${entry.image.height} · ${humanSize(entry.image.byteCount)}`;
  const actions = document.createElement('div');
  actions.className = 'entry-actions';
  const open = makeButton(text('web.open_image'), 'primary-action', () => openImage(entry, open));
  actions.appendChild(open);
  item.append(preview, details, actions);
  loadThumbnail(entry, image);
}

function renderFiles(entry, item) {
  const list = document.createElement('div');
  list.className = 'file-list';
  (entry.files || []).forEach(file => {
    const row = document.createElement('div');
    row.className = 'file-row';
    const info = document.createElement('div');
    info.className = 'file-info';
    const name = document.createElement('strong');
    name.textContent = file.name || text('web.files');
    const size = document.createElement('span');
    size.textContent = humanSize(file.byteCount);
    info.append(name, size);
    const download = makeButton(text('web.download'), 'file-action', () => downloadFile(entry.id, file, download));
    row.append(info, download);
    list.appendChild(row);
  });
  item.appendChild(list);
}

function renderHistory(entries) {
  state.objectURLs.forEach(URL.revokeObjectURL);
  state.objectURLs = [];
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
    item.appendChild(entryMeta(entry, index));
    if (entry.kind === 'image' && entry.image) renderImage(entry, item);
    else if (entry.kind === 'files' && Array.isArray(entry.files)) renderFiles(entry, item);
    else renderText(entry, item);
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
  dialogShare.textContent = text('web.share_image');
  dialogDownload.textContent = text('web.download_image');
  document.getElementById('dialog-close').setAttribute('aria-label', text('web.close'));
  report(text('web.expiry_note'));
  renderHistory([]);
}

async function refreshHistory() {
  refresh.disabled = true;
  refresh.classList.add('busy');
  report(text('web.reading'));
  try {
    const response = await authenticatedFetch('/api/clipboard');
    const payload = await response.json();
    if (!response.ok || !payload.ok) throw new Error(payload.error || text('web.error.read_failed'));
    const entries = Array.isArray(payload.entries) ? payload.entries : [];
    renderHistory(entries);
    report(payload.warning || (entries.length ? text('web.read_success') : text('web.empty')), payload.warning ? 'error' : 'success');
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
    applyConfig(await response.json());
    state.token = readToken();
    if (!state.token) {
      report(text('web.error.missing_token'), 'error');
      refresh.disabled = true;
    } else {
      refresh.addEventListener('click', refreshHistory);
    }
    dialogShare.addEventListener('click', shareDialogImage);
    dialogDownload.addEventListener('click', downloadDialogImage);
    document.getElementById('dialog-close').addEventListener('click', () => imageDialog.close());
    imageDialog.addEventListener('click', event => { if (event.target === imageDialog) imageDialog.close(); });
    imageDialog.addEventListener('close', clearDialogImage);
    boot.hidden = true;
    app.hidden = false;
  } catch (_) {
    boot.classList.add('error');
    boot.querySelector('.boot-mark').textContent = unavailableFallback;
  }
}

initialize();
