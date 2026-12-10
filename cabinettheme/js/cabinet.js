/* Theme Avocat - dashboard Nextcloud avec compteurs en direct
   Fichier : custom_apps/cabinettheme/js/cabinet.js
   Les compteurs viennent directement des API deja exposees par les applications :
   aucun service supplementaire. Une app indisponible n'affiche simplement pas de badge.
   v2.3 : en-tete d'accueil (date du jour), chiffres cles cliquables, recherche d'application. */
(function () {
  'use strict';

  var CABINET = { titre: 'مكتب المحامي', sousTitre: 'Avocat' };

  var PERIODE = 15000;        // rafraichissement toutes les 15 s

  /* k : compteur affiche ; type : couleur fixe ; alerte : compteur qui passe le badge en rouge */
  var SECTIONS = [
    {
      titre: 'الحرفاء والقضايا', ton: 'bleu',
      apps: [
        { t:'المعطيات الشخصية للحرفاء', s:'بيانات الحرفاء الشخصية', href:'/clients-perso/', ic:'user' },
        { t:'معطيات القضايا',            s:'بيانات ومراجع القضايا',   href:'/fiche-client/',  ic:'brief',  k:'fiche_client' },
        { t:'ملفات القضايا',             s:'الملفات والوثائق',        href:'/apps/files/files?dir=/Affaires%20juridiques', ic:'folder' },
        { t:'طور القضايا',               s:'قضايا جارية',             href:'/tawer-qadaya/',  ic:'chart',  k:'tawer' }
      ]
    },
    {
      titre: 'الجلسات والعدول', ton: 'sable',
      apps: [
        { t:'أجندة الجلسات', s:'الجلسات القادمة',          href:'/agenda-jalsat/',    ic:'cal',   k:'agenda', alerte:'agenda_today' },
        { t:'قائمة العدول',  s:'دليل العدول المنفذين',     href:'/huissiers/',        ic:'scale', k:'huissiers' },
        { t:'مهام العدول',   s:'مهام في الانتظار',         href:'/taches-huissiers/', ic:'flag',  k:'taches_huissiers', type:'warn' },
        { t:'مهامي',         s:'مهام جديدة',               href:'/mes-taches/',       ic:'check', k:'tasks', type:'crit' },
        { t:'الشكايات',      s:'تسجيل ومتابعة الشكايات',   href:'/shakayat/',         ic:'doc' }
      ]
    },
    {
      titre: 'الأرشيف والإدارة', ton: 'ardoise',
      apps: [
        { t:'المكتبة القانونية', s:'مكتبة رقمية + OCR',     href:'/maktaba-qanouniya/', ic:'book' },
        { t:'الأرشيف',           s:'أرشفة رقمية للملفات',    href:'/archive/',           ic:'archive', k:'archive' },
        { t:'الفوترة',           s:'فواتير وعروض أسعار',     href:'/facturation/',       ic:'invoice' },
        { t:'سجل التعديلات',     s:'عمليات اليوم',          href:'/audit/',             ic:'clock',   k:'audit_today' },
        { t:'البريد الإلكتروني', s:'صندوق الوارد',          href:'/apps/mail/',         ic:'mail' }
      ]
    }
  ];

  /* Chiffres cles du haut : k = compteur, c = couleur, alerte = passe en rouge si > 0 */
  var CHIFFRES = [
    { k:'agenda_today',     l:'جلسات اليوم',        href:'/agenda-jalsat/',    ic:'cal',   c:'#3E7FD1', alerte:true },
    { k:'agenda',           l:'الجلسات القادمة',    href:'/agenda-jalsat/',    ic:'cal',   c:'#2C65AE' },
    { k:'tasks',            l:'مهام جديدة',         href:'/mes-taches/',       ic:'check', c:'#C25B4A', alerte:true },
    { k:'taches_huissiers', l:'مهام العدول المنتظرة', href:'/taches-huissiers/', ic:'flag',  c:'#B5862B' },
    { k:'tawer',            l:'قضايا جارية',        href:'/tawer-qadaya/',     ic:'chart', c:'#2E9E57' }
  ];

  var ICONS = {
    user:   '<circle cx="12" cy="8" r="3.5"/><path d="M4.5 20a7.5 7.5 0 0 1 15 0"/>',
    brief:  '<rect x="3" y="7" width="18" height="13" rx="2"/><path d="M8 7V5.5A1.5 1.5 0 0 1 9.5 4h5A1.5 1.5 0 0 1 16 5.5V7"/><path d="M3 12h18"/>',
    folder: '<path d="M3 7.5A1.5 1.5 0 0 1 4.5 6h4l2 2.5h9A1.5 1.5 0 0 1 21 10v8a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18Z"/>',
    chart:  '<path d="M4 18V7"/><path d="M9 18V4"/><path d="M14 18v-7"/><path d="M19 18v-3"/><path d="M3 21h18"/>',
    cal:    '<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M3 10h18"/><path d="M8 3v4"/><path d="M16 3v4"/>',
    scale:  '<path d="M12 4v16"/><path d="M7 20h10"/><path d="M4 8h16"/><path d="M4 8 1.5 13h5L4 8Z"/><path d="M20 8l-2.5 5h5L20 8Z"/>',
    flag:   '<path d="M8 4h8a2 2 0 0 1 2 2v13a1 1 0 0 1-1.6.8L12 17l-4.4 2.8A1 1 0 0 1 6 19V6a2 2 0 0 1 2-2Z"/><path d="M9.5 9.5h5"/>',
    check:  '<path d="M9 11.5 11 13.5 15.5 9"/><rect x="4" y="4" width="16" height="16" rx="3"/>',
    doc:    '<path d="M6 4h9l4 4v12a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1Z"/><path d="M14 4v5h5"/><path d="M8.5 14h7"/>',
    book:   '<path d="M5 5h11a2 2 0 0 1 2 2v13H7a2 2 0 0 1-2-2Z"/><path d="M8 5v15"/>',
    archive:'<rect x="3" y="4" width="18" height="5" rx="1.5"/><path d="M5 9v10a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1V9"/><path d="M10 13h4"/>',
    invoice:'<path d="M6 3h12v18l-3-2-3 2-3-2-3 2Z"/><path d="M9.5 8h5"/><path d="M9.5 12h5"/>',
    clock:  '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 1.8"/>',
    mail:   '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="m3.5 7 8.5 6 8.5-6"/>',
    search: '<circle cx="11" cy="11" r="6.5"/><path d="m16 16 4.5 4.5"/>',
    arrow:  '<path d="M14 6 8 12l6 6"/>'
  };

  function svg(name, taille) {
    var t = taille || 19;
    return '<svg width="' + t + '" height="' + t + '" viewBox="0 0 24 24" fill="none" stroke="currentColor" ' +
           'stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
           (ICONS[name] || ICONS.doc) + '</svg>';
  }
  function el(tag, cls, txt) {
    var e = document.createElement(tag);
    if (cls) { e.className = cls; }
    if (txt !== undefined) { e.textContent = txt; }
    return e;
  }

  /* ---- en-tete d'accueil : date du jour + etat du direct ---- */
  function nomUtilisateur() {
    try {
      var u = window.OC && OC.getCurrentUser && OC.getCurrentUser();
      return (u && (u.displayName || u.uid)) || '';
    } catch (e) { return ''; }
  }
  function dateDuJour() {
    try {
      return new Date().toLocaleDateString('ar-TN', { weekday:'long', day:'numeric', month:'long', year:'numeric' });
    } catch (e) { return aujourdhui(); }
  }

  var indicateur = null;
  function buildHero() {
    var hero = el('div', 'avocat-hero');
    hero.setAttribute('dir', 'rtl');

    var g = el('div', 'avocat-hero__txt');
    var nom = nomUtilisateur();
    g.appendChild(el('div', 'avocat-hero__hello', nom ? 'مرحباً ' + nom : 'مرحباً'));
    g.appendChild(el('div', 'avocat-hero__date', dateDuJour()));
    hero.appendChild(g);

    indicateur = el('div', 'avocat-live');
    indicateur.innerHTML = '<span class="avocat-live__dot"></span><span></span>';
    hero.appendChild(indicateur);
    return hero;
  }

  /* ---- chiffres cles ---- */
  function buildChiffres() {
    var wrap = el('div', 'avocat-kpis');
    wrap.setAttribute('dir', 'rtl');
    CHIFFRES.forEach(function (c) {
      var a = el('a', 'avocat-kpi');
      a.href = c.href;
      a.setAttribute('data-kpi', c.k);
      a.style.setProperty('--c', c.c);
      var ic = el('span', 'avocat-kpi__ic'); ic.innerHTML = svg(c.ic, 20);
      var b = el('span', 'avocat-kpi__b');
      b.appendChild(el('span', 'avocat-kpi__n', '—'));
      b.appendChild(el('span', 'avocat-kpi__l', c.l));
      a.appendChild(ic); a.appendChild(b);
      wrap.appendChild(a);
    });
    return wrap;
  }

  /* ---- recherche d'application ---- */
  function normaliser(s) {
    return (s || '').toLowerCase().replace(/[ً-ْـ]/g, '').replace(/[أإآ]/g, 'ا').replace(/ة/g, 'ه').replace(/ى/g, 'ي').trim();
  }
  function filtrer(q) {
    q = normaliser(q);
    var secs = document.querySelectorAll('.avocat-sec');
    var total = 0;
    for (var i = 0; i < secs.length; i++) {
      var vis = 0, tuiles = secs[i].querySelectorAll('.avocat-tile');
      for (var j = 0; j < tuiles.length; j++) {
        var ok = !q || normaliser(tuiles[j].getAttribute('data-txt')).indexOf(q) !== -1;
        tuiles[j].style.display = ok ? '' : 'none';
        if (ok) { vis++; }
      }
      secs[i].style.display = vis ? '' : 'none';
      total += vis;
    }
    var vide = document.querySelector('.avocat-vide');
    if (vide) { vide.style.display = total ? 'none' : ''; }
  }
  function buildRecherche() {
    var box = el('label', 'avocat-search');
    box.setAttribute('dir', 'rtl');
    var ic = el('span', 'avocat-search__ic'); ic.innerHTML = svg('search', 18);
    var inp = el('input');
    inp.type = 'search';
    inp.placeholder = 'ابحث عن تطبيق…';
    inp.setAttribute('aria-label', 'ابحث عن تطبيق');
    inp.autocomplete = 'off';
    inp.addEventListener('input', function () { filtrer(inp.value); });
    inp.addEventListener('keydown', function (e) {
      if (e.key === 'Enter') {           // Entree : ouvre la premiere application visible
        var t = document.querySelector('.avocat-tile:not([style*="display: none"])');
        if (t && inp.value.trim()) { location.href = t.href; }
      } else if (e.key === 'Escape') { inp.value = ''; filtrer(''); }
    });
    box.appendChild(ic); box.appendChild(inp);
    return box;
  }

  /* ---- tuiles des applications ---- */
  function buildApps() {
    var wrap = el('div', 'avocat-apps');
    wrap.setAttribute('dir', 'rtl');
    wrap.appendChild(buildRecherche());

    SECTIONS.forEach(function (sec) {
      var s = el('section', 'avocat-sec avocat-sec--' + sec.ton);
      var head = el('div', 'avocat-sec__head');
      head.appendChild(el('h3', '', sec.titre));
      head.appendChild(el('span', 'avocat-sec__n', String(sec.apps.length)));
      s.appendChild(head);

      var grid = el('div', 'avocat-grid');
      sec.apps.forEach(function (a) {
        var tile = el('a', 'avocat-tile');
        tile.href = a.href;
        tile.setAttribute('data-txt', a.t + ' ' + a.s);
        if (a.k) { tile.setAttribute('data-k', a.k); }

        var ic = el('span', 'avocat-tile__ic'); ic.innerHTML = svg(a.ic, 20);
        var body = el('span', 'avocat-tile__b');
        body.appendChild(el('span', 'avocat-tile__t', a.t));
        body.appendChild(el('span', 'avocat-tile__s', a.s));
        var go = el('span', 'avocat-tile__go'); go.innerHTML = svg('arrow', 16);

        tile.appendChild(ic); tile.appendChild(body); tile.appendChild(go);
        grid.appendChild(tile);
      });
      s.appendChild(grid);
      wrap.appendChild(s);
    });

    var vide = el('div', 'avocat-vide', 'لا يوجد تطبيق بهذا الاسم');
    vide.style.display = 'none';
    wrap.appendChild(vide);
    return wrap;
  }

  /* ---- compteurs en direct ---- */
  var CONF = {};
  SECTIONS.forEach(function (sec) { sec.apps.forEach(function (a) { if (a.k) { CONF[a.k] = a; } }); });
  var precedent = {};

  function pulser(x) {
    x.classList.add('avocat-pulse');
    setTimeout(function () { x.classList.remove('avocat-pulse'); }, 450);
  }

  function appliquer(c) {
    var tuiles = document.querySelectorAll('.avocat-tile[data-k]');
    for (var i = 0; i < tuiles.length; i++) {
      var tile = tuiles[i];
      var k = tile.getAttribute('data-k');
      var conf = CONF[k] || {};
      var n = c[k];
      var p = tile.querySelector('.avocat-pill');
      if (!n) { if (p) { p.remove(); } precedent[k] = n || 0; continue; }
      if (!p) { p = document.createElement('span'); tile.insertBefore(p, tile.querySelector('.avocat-tile__go')); }
      var type = conf.type || '';
      if (conf.alerte && c[conf.alerte] > 0) { type = 'crit'; }
      p.className = 'avocat-pill' + (type ? ' avocat-pill--' + type : '');
      p.textContent = n > 999 ? '999+' : n;
      if (precedent[k] !== undefined && precedent[k] !== n) { pulser(p); }
      precedent[k] = n;
    }
    /* chiffres cles */
    CHIFFRES.forEach(function (ch) {
      var carte = document.querySelector('.avocat-kpi[data-kpi="' + ch.k + '"]');
      if (!carte) { return; }
      var v = c[ch.k];
      var nEl = carte.querySelector('.avocat-kpi__n');
      var txt = (v === undefined || v === null) ? '—' : String(v);
      if (nEl.textContent !== txt) { nEl.textContent = txt; if (txt !== '—') { pulser(nEl); } }
      carte.classList.toggle('avocat-kpi--alerte', !!ch.alerte && v > 0);
      carte.classList.toggle('avocat-kpi--zero', v === 0);
    });
  }

  function majIndicateur(ok) {
    if (!indicateur) { return; }
    indicateur.classList.toggle('avocat-live--on', ok);
    var h = new Date();
    indicateur.lastChild.textContent = ok
      ? 'مباشر — آخر تحديث ' + ('0' + h.getHours()).slice(-2) + ':' + ('0' + h.getMinutes()).slice(-2)
      : 'التحديث المباشر غير متاح';
  }

  /* ---- collecte depuis les API des applications ---- */
  function lire(url) {
    return fetch(url, { credentials: 'same-origin', cache: 'no-store',
                        headers: { 'Accept': 'application/json' } })
      .then(function (r) { return r.ok ? r.json() : null; })
      .catch(function () { return null; });
  }
  function taille(x) { return Array.isArray(x) ? x.length : undefined; }

  function aujourdhui() {
    var d = new Date();
    return d.getFullYear() + '-' + ('0' + (d.getMonth() + 1)).slice(-2) + '-' + ('0' + d.getDate()).slice(-2);
  }

  var SOURCES = {
    fiche_client:     ['/fiche-client/api/clients',   taille],
    huissiers:        ['/huissiers/api/huissiers',    taille],
    archive:          ['/archive/api/archive',        taille],
    tasks:            ['/mes-taches/api/mes-taches',  taille],
    tawer:            ['/tawer-qadaya/api/qadaya',    function (d) {
                          return d && d.counts ? d.counts['جارية'] : undefined; }],
    taches_huissiers: ['/taches-huissiers/api/taches', function (d) {
                          return Array.isArray(d)
                            ? d.filter(function (x) { return x.hala !== 'منجز'; }).length : undefined; }],
    audit_today:      ['/audit/api/stats',            function (d) {
                          if (!d || !d.by_day) { return undefined; }
                          var j = aujourdhui(), n = 0;
                          d.by_day.forEach(function (r) { var v = r.d || r[0]; if (v === j) { n = r['COUNT(*)'] || r[1] || 0; } });
                          return n; }]
  };

  function collecter() {
    var cles = Object.keys(SOURCES);
    var lectures = cles.map(function (k) { return lire(SOURCES[k][0]); });
    lectures.push(lire('/agenda-jalsat/api/jalsat'));
    return Promise.all(lectures).then(function (res) {
      var c = {}, ok = 0;
      cles.forEach(function (k, i) {
        if (res[i] === null) { return; }
        var v = SOURCES[k][1](res[i]);
        if (v !== undefined) { c[k] = v; ok++; }
      });
      var jalsat = res[res.length - 1];
      if (Array.isArray(jalsat)) {
        var j = aujourdhui();
        c.agenda = jalsat.filter(function (x) { return (x.jalsa || '') >= j; }).length;
        c.agenda_today = jalsat.filter(function (x) { return x.jalsa === j; }).length;
        ok++;
      }
      return ok ? c : null;
    });
  }

  var enCours = false;
  function charger() {
    if (enCours || document.hidden || !document.querySelector('.avocat-apps')) { return; }
    enCours = true;
    collecter()
      .then(function (c) {
        if (c) { appliquer(c); majIndicateur(true); } else { majIndicateur(false); }
      })
      .catch(function () { majIndicateur(false); })
      .then(function () { enCours = false; });
  }

  var direct = false;
  function demarrerDirect() {
    if (direct) { return; }
    direct = true;
    charger();
    setInterval(charger, PERIODE);
    document.addEventListener('visibilitychange', function () { if (!document.hidden) { charger(); } });
    window.addEventListener('focus', charger);
  }

  /* ---- titre et montage ---- */
  function brandTitle(root) {
    var h = root.querySelector('.dashboard__title') || root.querySelector('h2');
    if (!h || h.dataset.avocat) { return; }
    h.dataset.avocat = '1';
    h.textContent = CABINET.titre;

    var sub = document.createElement('p');
    sub.className = 'avocat-subtitle';
    sub.textContent = CABINET.sousTitre;

    var rule = document.createElement('div');
    rule.className = 'avocat-rule';

    if (h.parentNode) {
      h.parentNode.insertBefore(sub, h.nextSibling);
      sub.parentNode.insertBefore(rule, sub.nextSibling);
    }
  }

  function mount() {
    var root = document.getElementById('app-dashboard');
    if (!root) { return false; }

    brandTitle(root);
    if (root.querySelector('.avocat-apps')) { return true; }

    var panels = root.querySelector('.dashboard__panels') ||
                 root.querySelector('.panels') ||
                 root.querySelector('.panel');
    if (!panels) { return false; }

    var target = panels.classList.contains('panel') ? panels.parentNode : panels;
    var bloc = el('div', 'avocat-wrap');
    bloc.appendChild(buildHero());
    bloc.appendChild(buildChiffres());
    bloc.appendChild(buildApps());
    target.parentNode.insertBefore(bloc, target);

    demarrerDirect();
    return true;
  }

  function start() {
    if (location.pathname.indexOf('/apps/dashboard') === -1) { return; }   // pas sur le dashboard
    if (mount()) { return; }
    var tries = 0;
    var obs = new MutationObserver(function () {
      tries++;
      if (mount() || tries > 400) { obs.disconnect(); }
    });
    obs.observe(document.body, { childList: true, subtree: true });
    setTimeout(function () { obs.disconnect(); }, 20000);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', start);
  } else {
    start();
  }
})();
