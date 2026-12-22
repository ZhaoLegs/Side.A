(() => {
  const film = document.querySelector('#film');
  const screen = film.parentElement;
  const play = document.querySelector('#play');
  const label = document.querySelector('#label');
  const progress = document.querySelector('#progress');
  const intro = document.querySelector('.intro');
  const usage = document.querySelector('#usage');
  const fallback = document.querySelector('#fallback');
  const watch = localized('观看演示', 'Watch demo');
  const pause = localized('暂停演示', 'Pause demo');
  const resume = localized('继续播放', 'Resume demo');
  const replay = localized('重新播放', 'Replay demo');
  let finished = false;
  let drag = null;
  let pendingTime = null;

  usage.textContent = localized('演示包含声音。用左右方向键调整进度。', 'Demo includes sound. Use the left and right arrows to seek.');
  film.setAttribute('aria-label', localized('Side.A 专辑浏览、开盒播放和同步歌词演示', 'Side.A demo with album browsing, CD playback and synced lyrics'));
  screen.title = localized('轻点播放或暂停，左右拖动调整进度', 'Tap to play or pause. Drag horizontally to seek.');

  function render() {
    const playing = !film.paused && !film.ended;
    const elapsed = pendingTime ?? film.currentTime;
    const duration = film.duration || 1;
    const fraction = finished ? 0 : Math.min(elapsed / duration, 1);
    progress.setAttribute('stroke-dashoffset', 1 - fraction);
    play.classList.toggle('playing', playing);
    intro.classList.toggle('running', playing && !film.seeking && film.readyState >= 3);
    const text = finished ? replay : playing ? pause : elapsed > 0 ? resume : watch;
    if (label.textContent !== text) label.textContent = text;
  }

  function failed() {
    intro.classList.remove('running');
    screen.classList.remove('interactive');
    screen.removeAttribute('title');
    play.hidden = true;
    fallback.hidden = false;
  }

  function start() {
    finished = false;
    film.play().catch(error => {
      // Pause and a new seek can both interrupt a still-pending play().
      if (error.name !== 'AbortError') failed();
    });
    render();
  }

  function toggle() {
    if (film.paused) start();
    else film.pause();
  }

  // On iOS the recording may have no duration until the first gesture.
  // Keep only the latest destination while a frame is being decoded.
  function applySeek() {
    if (pendingTime === null || !Number.isFinite(film.duration) || film.seeking) return;
    film.currentTime = Math.min(pendingTime, film.duration - .05);
    pendingTime = null;
    render();
  }

  function seek(time) {
    finished = false;
    pendingTime = Math.max(0, time);
    if (film.readyState === 0 && film.preload === 'none') {
      film.preload = 'auto';
      film.load();
    }
    applySeek();
  }

  play.addEventListener('click', toggle);
  play.addEventListener('keydown', event => {
    if (!['ArrowLeft', 'ArrowRight'].includes(event.key)) return;
    event.preventDefault();
    seek((pendingTime ?? film.currentTime) + (event.key === 'ArrowRight' ? 2 : -2));
  });

  screen.addEventListener('pointerdown', event => {
    if (!event.isPrimary || event.button !== 0 || play.hidden) return;
    screen.setPointerCapture(event.pointerId);
    drag = {
      id: event.pointerId, x: event.clientX, y: event.clientY,
      time: pendingTime ?? film.currentTime, width: screen.clientWidth,
      active: false, resume: !film.paused
    };
  });
  screen.addEventListener('pointermove', event => {
    if (event.pointerId !== drag?.id) return;
    const dx = event.clientX - drag.x;
    if (!drag.active) {
      if (Math.abs(dx) < 6 || Math.abs(dx) < Math.abs(event.clientY - drag.y)) return;
      drag.active = true;
      film.pause();
      screen.classList.add('seeking');
    }
    // A first swipe in either direction can browse the shelf from rest.
    const distance = drag.time === 0 ? Math.abs(dx) : dx;
    seek(drag.time + distance / drag.width * 16);
  });
  function release(event) {
    if (event.pointerId !== drag?.id) return;
    const { active, resume, x, y } = drag;
    drag = null;
    screen.classList.remove('seeking');
    if (active && resume) start();
    if (!active && event.type === 'pointerup' && Math.hypot(event.clientX - x, event.clientY - y) < 10) toggle();
  }
  for (const event of ['pointerup', 'pointercancel', 'lostpointercapture']) screen.addEventListener(event, release);
  for (const event of ['loadedmetadata', 'seeked']) film.addEventListener(event, applySeek);
  for (const event of ['playing', 'pause', 'timeupdate', 'seeked', 'waiting']) film.addEventListener(event, render);
  film.addEventListener('ended', () => {
    finished = true;
    film.currentTime = 0;
    render();
  });
  film.addEventListener('error', failed);
  window.addEventListener('pagehide', () => film.pause());
  document.addEventListener('visibilitychange', () => { if (document.hidden) film.pause(); });

  if (film.error || !film.canPlayType('video/mp4')) return failed();
  screen.classList.add('interactive');
  render();
  play.hidden = false;
})();
