// Carry a language choice across the site without storing anything on the device.
const page = document.documentElement;
const requested = new URLSearchParams(location.search).get('lang');
const defaultLanguage = page.dataset.language ||
  (navigator.language.toLowerCase().startsWith('zh') ? 'zh' : 'en');
const language = ['zh', 'en'].includes(requested) ? requested : defaultLanguage;
const localized = (zh, en) => language === 'zh' ? zh : en;
page.lang = localized('zh-Hans', 'en');
page.dataset.language = language;

document.addEventListener('DOMContentLoaded', () => {
  const heading = document.querySelector('h1[lang="' + page.lang + '"], article[lang="' + page.lang + '"] h1');
  if (heading) {
    document.title = heading.textContent + ' · Side.A';
  } else if (language === 'en') {
    document.title = 'Side.A · A CD shelf for Apple Music';
    document.querySelector('meta[name="description"]').content = 'Browse your Apple Music library by cover, open a CD case and listen to an album from start to finish.';
  }
  // Carry only explicit choices so each page can use its own default.
  if (requested !== language) return;
  document.querySelectorAll('a[href$="index.html"]').forEach(link => {
    link.search = '?lang=' + language;
  });
});
