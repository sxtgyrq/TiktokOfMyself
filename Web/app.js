'use strict';
const $ = selector => document.querySelector(selector);
const reels = $('#reels'), dialog = $('dialog'), seek = $('#seek');
let key = location.hash.slice(1) || sessionStorage.getItem('pair') || '';
if (location.hash) history.replaceState(null, '', '/');
let mode = 'mix', query = '', current = -1, videos = [], pass = new Set();
let generation = 0, loading = false, muted = true, crop = false, page;
let player, lastTime = 0, watched = 0, scrubbing = false, tapping, messageTimer, saving = false;
let resume = false;

async function post(path, data, keepalive = false) {
  const response = await fetch('/api/' + path, {
    method: 'POST', headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
    body: JSON.stringify(data), keepalive
  });
  if (!response.ok) throw new Error(response.status === 401 ? 'pair' : 'connection');
  if (response.status !== 204) return response.json();
}

function notice(text, timeout = 2400) {
  clearTimeout(messageTimer);
  $('#notice').textContent = text;
  $('#notice').hidden = false;
  messageTimer = setTimeout(() => $('#notice').hidden = true, timeout);
}

function empty(title, message, retry = true) {
  $('#empty h1').textContent = title;
  $('#empty p').textContent = message;
  $('#empty').hidden = false;
  $('#retry').hidden = !retry;
}

function time(seconds) {
  const s = Math.floor(seconds || 0);
  return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0');
}

function icon(id, symbol, label) {
  const el = $(id);
  el.setAttribute('aria-label', label);
  el.title = label;
  el.querySelector('use').setAttribute('href', '#' + symbol);
}

function controls() {
  const item = videos[current];
  if (!item) return;
  $('#like').classList.toggle('liked', item.liked);
  $('#like').hidden = item.hidden;
  icon('#like', 'heart', item.liked ? '取消收藏' : '收藏');
  icon('#hideBtn', item.hidden ? 'eye' : 'hide', item.hidden ? '恢复' : '隐藏');
  icon('#fit', crop ? 'shrink' : 'expand', crop ? '适应屏幕' : '铺满屏幕');
  icon('#sound', muted ? 'silent' : 'speaker', muted ? '打开声音' : '静音');
  $('#album').textContent = item.folder || '我的视频';
  $('#title').textContent = item.title;
  $('#why').textContent = item.reason;
}

function progress() {
  if (!player) return;
  const d = Number.isFinite(player.duration) ? player.duration : 0;
  if (!scrubbing) seek.value = d ? player.currentTime / d * 1000 : 0;
  $('#time').textContent = time(seek.value * d / 1000) + ' / ' + time(d);
  seek.style.setProperty('--done', seek.value / 10 + '%');
}

function tick() {
  if (!player || scrubbing || player.seeking) return;
  const t = player.currentTime;
  const advance = t - lastTime;
  if (advance > 0 && advance < 1) watched += advance;
  else if (advance < 0 && lastTime > player.duration - 1 && t < 1) watched += player.duration - lastTime + t;
  lastTime = t;
  progress();
}

function saveWatch() {
  if (!player || !videos[current]) return;
  tick();
  const duration = player.duration, item = videos[current];
  if (!item.hidden && watched > 0 && Number.isFinite(duration) && duration > 0) {
    post('event', { id: item.id, kind: 'watch', watched, duration }, true)
      .catch(() => notice('观看记录未能保存，请检查电脑连接'));
  }
  watched = 0;
}

async function play() {
  const target = player;
  if (!target || document.hidden || dialog.open) return;
  try {
    target.muted = muted;
    await target.play();
  } catch (error) {
    if (target !== player || error.name === 'AbortError') return;
    if (!muted && error.name === 'NotAllowedError') {
      muted = true;
      controls();
      return play();
    }
    $('#status').className = 'paused';
    notice(target.error ? '视频无法播放，请检查连接或编码，上滑可跳过' : '轻点画面开始播放', 4500);
  }
}

function release(el) {
  if (!el) return;
  el.pause();
  el.removeAttribute('src');
  el.load();
  el.remove();
}

function attach(i) {
  const slot = reels.children[i];
  if (!slot) return;
  if (slot.firstChild) return slot.firstChild;
  const el = document.createElement('video');
  el.playsInline = true;
  el.loop = true;
  el.muted = true;
  el.preload = 'metadata';
  el.src = '/v/' + videos[i].id + '?key=' + key;
  for (const name of ['timeupdate', 'durationchange', 'seeked', 'playing', 'pause', 'waiting', 'error']) {
    el.addEventListener(name, () => {
      if (player !== el) return;
      if (name === 'playing') $('#status').className = '';
      if (name === 'waiting') $('#status').className = 'wait';
      if (name === 'pause' || name === 'error') $('#status').className = 'paused';
      if (name === 'error') notice('视频无法播放，请检查连接或编码，上滑可跳过', 4500);
      tick();
    });
  }
  slot.append(el);
  return el;
}

function activate(i) {
  if (i === current || !videos[i]) return;
  clearTimeout(tapping);
  tapping = null;
  saveWatch();
  player?.pause();
  scrubbing = false;
  current = i;
  player = attach(i);
  for (const el of reels.querySelectorAll('video')) {
    if (el !== player && el !== reels.children[i - 1]?.firstChild && el !== reels.children[i + 1]?.firstChild) release(el);
  }
  lastTime = player.currentTime;
  $('#overlay').hidden = false;
  $('#status').className = 'wait';
  $('#notice').hidden = true;
  controls();
  progress();
  play();
  attach(i + 1);
  attach(i - 1);
  if (i >= videos.length - 3 && page.total > 1) more();
}

async function more() {
  if (loading || !key) return;
  const version = generation;
  loading = true;
  try {
    const fetchPage = exclude => post('feed', { mode, query, exclude, limit: 6 });
    let result = await fetchPage([...pass]);
    if (version !== generation) return;
    if (!result.items.length && pass.size && result.total > 1) {
      result = await fetchPage([]);
      if (version !== generation) return;
      pass.clear();
      if (result.items.length > 1 && result.items[0].id === videos.at(-1)?.id)
        result.items.push(result.items.shift());
    }
    page = result;
    sessionStorage.setItem('pair', key);
    for (const item of page.items) {
      pass.add(item.id);
      videos.push(item);
      reels.append(document.createElement('article'));
    }
    if (!videos.length) {
      if (query) return empty('没有匹配的视频', '搜索其他文件名或文件夹试试。');
      if (mode === 'liked') return empty('还没有收藏', '双击喜欢的视频，就能在这里找到它。');
      if (mode === 'hidden') return empty('没有隐藏的视频', '隐藏的视频仅在这个列表里可见。');
      return empty('没有可播放的视频', page.hiddenCount ? '可以在视频库中恢复已隐藏的片段。' :
        '把 MP4、MOV 或 M4V 放进电脑所选的文件夹，在电脑端刷新后重新加载。');
    }
    $('#empty').hidden = true;
    if (videos.length > 120 && current > 70) {
      const offset = reels.scrollTop - 60 * reels.clientHeight;
      for (let i = 0; i < 60; i++) reels.firstChild.remove();
      videos.splice(0, 60);
      current -= 60;
      reels.scrollTop = offset;
    }
    if (current === -1) activate(0);
    else attach(current + 1);
  } catch (error) {
    if (version !== generation) return;
    if (error.message === 'pair') {
      sessionStorage.removeItem('pair');
      empty('配对已失效', '请用 iPhone 相机重新扫描电脑上的二维码。', false);
    } else if (!videos.length) empty('电脑连接已中断', '请检查电脑端共享状态，并连接同一 Wi-Fi。');
    else notice('加载失败，请在视频库中刷新推荐');
  } finally {
    if (version === generation) loading = false;
  }
}

function reset(category = mode, text = query) {
  generation++;
  clearTimeout(tapping);
  tapping = null;
  saveWatch();
  player = null;
  for (const el of reels.querySelectorAll('video')) release(el);
  reels.replaceChildren();
  reels.scrollTop = 0;
  mode = category;
  query = text.trim();
  current = -1;
  videos = [];
  pass.clear();
  page = null;
  loading = false;
  $('#notice').hidden = $('#overlay').hidden = true;
  for (const el of document.querySelectorAll('[data-mode]')) el.classList.toggle('active', mode === el.dataset.mode);
  $('nav').hidden = !!query || mode === 'hidden';
  $('#back').hidden = !$('nav').hidden;
  $('#back').textContent = '×　' + (query || '已隐藏');
  if (!key) return empty('连接你的电脑', '在独映电脑端选择视频文件夹，再用 iPhone 相机扫描二维码。', false);
  empty('正在加载', '从你的电脑读取视频库…', false);
  more();
}

async function change(kind, value) {
  const item = videos[current], version = generation;
  if (saving || !item) return;
  saving = true;
  try {
    await post('event', {id: item.id, kind, value});
    if (generation !== version) return;
    if (kind === 'hide' || (mode === 'liked' && !value)) {
      reset();
      notice(kind === 'hide' ? value ? '已隐藏，可在视频库中恢复' : '已恢复' : '已取消收藏');
    } else {
      for (const row of videos) if (row.id === item.id) row.liked = value;
      controls();
    }
  } catch { notice('未能保存，请检查电脑端连接'); }
  finally { saving = false; }
}

function toggle() {
  if (!player) return;
  if (player.error) player.load();
  if (player.paused) play(); else player.pause();
}

$('#like').onclick = () => change('like', !videos[current].liked);
$('#hideBtn').onclick = () => change('hide', !videos[current].hidden);
$('#fit').onclick = () => { crop = reels.classList.toggle('fill'); controls(); };
$('#sound').onclick = () => { muted = player.muted = !muted; controls(); if (!muted && player.paused) play(); };
seek.oninput = () => { scrubbing = true; progress(); };
seek.onchange = () => {
  if (Number.isFinite(player?.duration)) lastTime = player.currentTime = seek.value / 1000 * player.duration;
  scrubbing = false;
};
seek.onpointercancel = () => { scrubbing = false; };
reels.onscroll = () => activate(Math.round(reels.scrollTop / reels.clientHeight));
reels.onclick = () => {
  if (!videos[current]) return;
  if (tapping && !videos[current].hidden) {
    clearTimeout(tapping);
    tapping = null;
    $('#burst').className = '';
    void $('#burst').offsetWidth;
    $('#burst').className = 'pop';
    if (!videos[current].liked) change('like', true);
  } else tapping = setTimeout(() => { tapping = null; toggle(); }, 220);
};

function suspend() {
  if (!player) return;
  resume = !player.paused;
  player.pause();
  saveWatch();
}
document.addEventListener('visibilitychange', () => {
  if (document.hidden && !dialog.open) suspend();
  else if (resume) play();
});
window.addEventListener('pagehide', saveWatch);
document.addEventListener('keydown', e => {
  if (dialog.open || !player || e.target.matches('button,input')) return;
  if (e.key === ' ') { e.preventDefault(); toggle(); }
  if (['ArrowDown','ArrowUp'].includes(e.key)) {
    e.preventDefault();
    reels.children[current + (e.key === 'ArrowDown' ? 1 : -1)]?.scrollIntoView({behavior:'smooth'});
  }
});
$('#find').onclick = $('#brand').onclick = event => {
  suspend();
  $('#all span').textContent = page?.libraryCount ?? '–';
  $('#hiddenList span').textContent = page?.hiddenCount ?? '–';
  $('form input').value = query;
  dialog.showModal();
  if (event.currentTarget === $('#find')) $('form input').focus();
};
$('#close').onclick = () => dialog.close();
dialog.onclose = () => { if (resume) play(); resume = false; };
function apply(category, text = '') {
  resume = false;
  dialog.close();
  reset(category, text);
}
$('form').onsubmit = e => { e.preventDefault(); apply('mix', $('form input').value); };
$('#all').onclick = () => apply('latest');
$('#hiddenList').onclick = () => apply('hidden');
$('#refresh').onclick = () => apply('mix');
$('#disconnect').onclick = () => { sessionStorage.removeItem('pair'); key = ''; apply('mix'); };
$('#back').onclick = () => reset('mix', '');
$('#retry').onclick = () => reset();
for (const el of document.querySelectorAll('[data-mode]')) el.onclick = () => reset(el.dataset.mode, '');
reset();
