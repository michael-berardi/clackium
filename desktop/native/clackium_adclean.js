// SPDX-License-Identifier: Apache-2.0
// Clackium ad cleaner. Removes what is left after ad requests are blocked: empty slots and their
// wrappers, ad labels, recommendation widgets, sponsored cards, and sticky bars. Own work: no filter
// list or code from another blocker. Every mark is reversible: content that arrives later shows.
// Generated into clackium_adclean.h by scripts/gen_adclean.cl; edit this file, not the header.
function ckAdClean(env) {
  var MARK = 'data-ck-ad', SLACK = 'data-ck-slack', FILL = 'data-ck-fill', SHARE = 'data-ck-share',
    HIDE = '[' + MARK + ']{display:none!important}[' + SLACK + ']{min-height:0!important}[' + SLACK + '="height"]{height:auto!important}[' + FILL + ']{width:100%!important;max-width:100%!important;box-sizing:border-box!important;grid-column:1/-1!important}[' + SHARE + '="item"]{flex:1 1 0!important;width:auto!important;max-width:none!important}[' + SHARE + '="fit"]{width:100%!important;max-width:100%!important;height:auto!important}';
  var doc = document, roots = new Map(), queue = new Set(), timer = 0, spent = 0, settle = false;

  // Class, id and test-id words that name an ad slot. camelCase is split first, so "loading",
  // "header", "gradient" and "download" never match.
  var WORD = /(?:^|[^a-z])(?:ads?|adv|adverts?|advertisements?|advertising|adslots?|adunits?|adwrap(?:per)?|adcontainer|adbox|adbanner|adspace|adspot|adzone|adblock|adsense|adsbygoogle|adhesion|adrail|admodule|adtech|dfp|gpt|gam|mpu|skyscraper|sponsored|billboard|leaderboard|taboola|outbrain|revcontent|mgid|dianomi|zergnet|nativo|ntv|connatix|cnx|primis|teads|vidazoo|anyclip|aniview|insticator|freestar|mediavine|raptive|adthrive|ezoic|pubmatic|prebid)(?:$|[^a-z])/;
  var ROUGH = ['ad', 'Ad', 'AD', 'dfp', 'gpt', 'gam', 'mpu', 'skyscraper', 'ponsored', 'illboard', 'eaderboard', 'taboola', 'outbrain', 'OUTBRAIN', 'revcontent', 'mgid', 'dianomi', 'zergnet', 'ntv', 'connatix', 'cnx', 'primis', 'teads', 'vidazoo', 'insticator', 'prebid'];
  var CAND = ROUGH.map(function (w) { return '[class*="' + w + '"],[id*="' + w + '"]'; }).join(',') +
    ',[data-testid*="ad" i],[data-component*="ad" i],[data-module*="ad" i],[data-ad],[data-ad-slot],[data-ad-unit],[data-ad-type],[data-adunit],[data-ads],[data-block-type="ad"],[data-slot-type],[aria-label="advertisement" i],[aria-label="ad" i],[title="advertisement" i]';
  // Elements that only ad technology creates. They go whatever they hold.
  var VENDOR = 'ins.adsbygoogle,[id^="google_ads_iframe"],[id^="div-gpt-ad"],[data-google-query-id],amp-ad,amp-embed[type="taboola"],amp-embed[type="outbrain"],amp-sticky-ad,' +
    '[id^="taboola-"],.taboola,.trc_related_container,.trc_rbox_container,.tbl-feed-container,[data-taboola-widget],.OUTBRAIN,.ob-widget,.ob-smartfeed-wrapper,[data-ob-template],' +
    '.rc-widget,[id^="rcjsload"],[data-rc-widget],.revcontent-widget,[id^="M"][id*="ScriptRootC"],.mgbox,.mgline,[class^="dianomi"],[id^="dianomi"],[data-dianomi-context-id],[id^="zergnet-widget"],' +
    '.connatix-container,.cnx-main-container,[id^="cnx-"],[id^="primis_"],.primis-player-container,[id^="primisPlayer"],.teads-inread,.teads-adCall,.teads-player,.ntv-ad,[id^="ntv_"],' +
    '[data-freestar-ad],[data-concert],[data-mos-ad],[data-ad-unit-path],.adthrive-ad,.mv-ad-box,.ezoic-ad,.ezoic-adpicker-ad,.insticator-container,[id^="insticator-container"],#carbonads,.vm-placement,.adsninja-ad-zone,.fs-sticky-footer,[id^="bxc_"],.bx-slab,' +
    'gam-ad,fbs-ad,[data-pogo],[data-tmdatatrack="non-content-unit"][data-tmdatatrack-type="commercial"],[data-spotim-module="pitc"],[data-spmark="ads"],[data-spot-im-module-default-area="ads"]';
  var NEVER = 'html,body,main,form,nav,dialog[open],[role="main"],[role="navigation"],[role="search"],[contenteditable],#root,#app,#__next,#__nuxt';
  var SKIP = /^(?:SCRIPT|STYLE|NOSCRIPT|TEMPLATE|LINK|META|BR|HR|WBR)$/;
  var LABEL = /^(?:[-–—•·|:*\s]*(?:advertisements?|ad|ads|ad feedback|report (?:this |an )?ad|sponsored(?: content| links?| stories| by)?|paid (?:content|post|partnership|for by)|ad feature|promoted(?: content| links?| stories)?|sponsor message|remove ads|why (?:this|am i seeing this) ad\??|ad choices|adchoices|continue reading(?: below)?|(?:article|story|content) continues (?:below|after)(?: (?:this )?(?:ad|advertisement))?|scroll (?:down )?to continue|loading(?: ad)?\.*|close(?: ad)?|x|×|✕|publicité|publicidad|anzeige|werbung|reclame|advertentie|annonce|annons|mainos|pubblicità|реклама|広告|광고|广告)[-–—•·|:*\s]*)*$/i;
  var AD_ONLY = /^[-–—•·|:*\s]*(?:advertisements?|ad feedback|report (?:this |an )?ad|(?:article|story) continues (?:below|after) (?:this )?(?:ad|advertisement)|publicité|publicidad|anzeige|werbung|advertentie|pubblicità|реклама|広告|광고)[-–—•·|:*\s]*$/i;
  var PAID = /^[-–—•·|:*\s]*(?:ad|ad feature|advertisement feature|sponsored(?: content| post| by.{0,40})?|paid (?:content|post|partner content|partnership)|promoted(?: by.{0,40})?|partner content|presented by.{0,40})[-–—•·|:*\s]*$/i;
  var CHUM = /^(?:(?:sponsored|promoted|paid) (?:content|links?|stories|posts)|(?:more |stories |content )?from (?:around|across) the web|around the web|from our (?:partners|sponsors|advertisers)|(?:recommended|powered|content|ads?) by (?:taboola|outbrain|revcontent|mgid|zergnet|dianomi)|by taboola|taboola feed|smartfeed)$/i;

  // Links to stories an advertiser paid for, by the address publishers file them under.
  var PAID_URL = /\/(?:paid-(?:content|post|program|partner-content)|sponsored(?:-(?:content|post|story|stories|article))?|partner-content|advertorials?|brand-?(?:voice|studio|connect|ed-content)|promoted-content)\//i;
  var CHOICES = '[id*="adchoice" i],[class*="adchoice" i],[title="adchoices" i],[aria-label*="adchoices" i],img[src*="adchoice" i],img[alt*="adchoices" i],a[href*="youradchoices.com"],a[href*="optout.aboutads.info"],a[href*="info.evidon.com"]';

  var words = function (el) {
    var c = el.getAttribute('class') || '', s = (el.id || '') + ' ' + c + ' ' + (el.getAttribute('data-testid') || '') + ' ' + (el.getAttribute('data-component') || '') + ' ' + (el.getAttribute('data-module') || '');
    if (s.length > 600) s = s.slice(0, 600);
    return s.replace(/([a-z0-9])([A-Z])/g, '$1-$2').toLowerCase();
  };
  var named = function (el) {
    return WORD.test(words(el)) || el.hasAttribute('data-ad') || el.hasAttribute('data-ad-slot') || el.hasAttribute('data-ad-unit') || el.hasAttribute('data-adunit') || el.hasAttribute('data-ad-type') || el.getAttribute('data-block-type') === 'ad' ||
      /^(?:advertisement|ad)$/i.test(el.getAttribute('aria-label') || el.getAttribute('title') || '');
  };
  var adFrame = function (f) {
    var u = f.getAttribute('src') || f.getAttribute('data-src') || '';
    if (/^(?:https?:)?\/\//.test(u)) return env.blocked(u);
    return /^(?:google_ads|ad[-_]|aswift|__clb)/i.test(f.id || f.name || '');
  };

  // Does this subtree hold anything a reader would miss? Hidden text counts, so a closed menu or a
  // lazy panel is never removed. `slot` is true inside something already named as an ad.
  var holds = function (el, slot) {
    var n = 0, text = '';
    var visit = function (node) {
      if (node.nodeType === 3) { text += node.data; return text.length > 400; }
      if (node.nodeType !== 1 || SKIP.test(node.tagName)) return false;
      if (node !== el && (node.hasAttribute(MARK) || node.matches(VENDOR))) return false;
      if (++n > 250) return true;
      switch (node.localName) {
        case 'input': case 'textarea': case 'select': case 'object': case 'embed': case 'audio': case 'h1':
          return node.type !== 'hidden';
        case 'iframe': return !(adFrame(node) || slot && !/^https?:/.test(node.getAttribute('src') || ''));
        case 'video': return !slot || !!(node.currentSrc || node.src || node.querySelector('source'));
        case 'canvas': return !slot;
        case 'img': {
          var u = node.currentSrc || node.getAttribute('src') || node.getAttribute('data-src') || node.getAttribute('srcset') || '';
          if (!u || env.blocked(u)) return false;
          var w = node.naturalWidth || +node.getAttribute('width') || 0;
          return !(node.complete && w > 0 && w <= 2) && !(slot && /adchoices|ad[-_]?choices|close|transparent|spacer|pixel/i.test(u));
        }
        case 'svg': return !slot && !node.closest('button') && node.getBoundingClientRect().width > 40;
      }
      if (node.style && /url\(/.test(node.style.backgroundImage || '')) return true;
      if (node.shadowRoot && !slot) for (var s of node.shadowRoot.childNodes) if (visit(s)) return true;
      for (var c = node.firstChild; c; c = c.nextSibling) if (visit(c)) return true;
      return false;
    };
    if (visit(el)) return true;
    return !LABEL.test(text.replace(/\s+/g, ' ').trim());
  };

  // Ad-block detectors plant tiny or off-screen bait. Hiding it is what they look for.
  var bait = function (el) {
    var r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && (r.right < 0 || r.bottom + scrollY < 0) || el.parentNode === doc.body && r.height > 0 && r.height <= 2;
  };
  var hide = function (el, why) {
    if (el.hasAttribute(MARK)) return;
    el.setAttribute(MARK, why); env.hit(1);
  };
  var up = function (el) { return el.parentElement || (el.getRootNode().host || null); };

  // Climb while the parent exists only to hold what was just removed.
  var climb = function (el) {
    for (var i = 0, p = up(el); p && i < 10; i++, p = up(p)) {
      if (p.matches(NEVER) || p.hasAttribute(MARK) || p.childElementCount > 40) return;
      if (holds(p, named(p))) return;
      hide(p, 'wrap');
    }
  };

  var checkNamed = function (el) {
    if (el.hasAttribute(MARK) || el.matches(NEVER) || el.closest('[' + MARK + ']')) return;
    if (el.matches(VENDOR)) { if (!bait(el)) { hide(el, 'vendor'); climb(el); } return; }
    if (!named(el) || holds(el, true) || bait(el)) return;
    // A badge that says a story is paid for goes with the story or not at all: never hide only the notice.
    var s = el.textContent.replace(/\s+/g, ' ').trim();
    if (s && PAID.test(s) && !AD_ONLY.test(s)) {
      var c = card(el);
      if (c) { hide(c, 'sponsored'); climb(c); return; }
      if (!/^ads?$/i.test(s)) return;
    }
    hide(el, 'slot'); climb(el);
  };
  // The small "AdChoices" mark of an ad that is gone. The opt-out links in a footer or menu stay.
  var checkChoices = function (el) {
    if (el.closest('[' + MARK + '],footer,nav,[role="contentinfo"],[role="navigation"],[role="menu"],[role="dialog"],[class*="footer" i],[id*="footer" i],[class*="sidebar" i],[class*="menu" i],[class*="legal" i],p,li')) return;
    var r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1 || r.width > 160 || r.height > 60) return;
    hide(el, 'choices'); climb(el);
  };
  var checkPaidLink = function (a) {
    if (a.closest('[' + MARK + '],nav,header:not(article header),footer:not(article footer)') || !PAID_URL.test(a.pathname || '') || PAID_URL.test(location.pathname)) return;
    var c = card(a);
    if (c) { hide(c, 'sponsored'); climb(c); }
  };

  // Height a site keeps open with CSS stays open after the ad in it is gone. Let such a box shrink to
  // what it still holds. Nothing is hidden, and it is undone if an ad box turns out to hold content.
  var spare = function (el) {
    var g = doc.createRange(); g.selectNodeContents(el);
    var c = g.getBoundingClientRect(), b = el.getBoundingClientRect(), cs = getComputedStyle(el);
    if (!c.height) return 0;
    return b.height - Math.max(0, c.bottom - b.top) - (parseFloat(cs.paddingBottom) || 0) - (parseFloat(cs.borderBottomWidth) || 0);
  };
  var minimum = function (el) { var m = getComputedStyle(el).minHeight; return /px$/.test(m) ? parseFloat(m) : 0; };
  var shrink = function (el, how, least) {
    var before = el.offsetHeight; el.setAttribute(SLACK, how);
    if (before - el.offsetHeight < least) el.removeAttribute(SLACK);
  };
  var tighten = function (el) {
    for (var i = 0, p = up(el); p && i < 7; i++, p = up(p)) {
      if (p.matches('html,body,#root,#app,#__next,#__nuxt,main,dialog')) break;
      if (p.hasAttribute(MARK) || p.hasAttribute(SLACK) || p.offsetHeight < 80 || spare(p) < 50) continue;
      if (minimum(p) >= 80) shrink(p, 'min', 40);
      else if (i < 3) shrink(p, 'height', 50);
    }
    // Rails give every widget a long runway so that the ads between them stay on screen.
    var row = el.parentElement;
    if (row && row.childElementCount < 60) for (var b of row.children) {
      if (b.hasAttribute(MARK) || b.hasAttribute(SLACK) || minimum(b) < 300 || spare(b) < 150) continue;
      if (Array.from(b.children).some(function (k) { return k.offsetHeight > 1 && getComputedStyle(k).position === 'sticky'; })) shrink(b, 'min', 100);
    }
  };
  // An ad column that is gone leaves its share of the row white. Let the one column that is left take it.
  var widen = function (el) {
    var p = el.parentElement;
    if (!p || p.hasAttribute(FILL) || p.offsetWidth < 700 || p.childElementCount > 20) return;
    var pc = getComputedStyle(p), grid = /grid/.test(pc.display) && pc.gridTemplateColumns.split(' ').length > 1;
    var mate = null, own = getComputedStyle(el);
    if (!grid) {
      // In a float row the neighbour is the box next to it in the source, if the two fit side by side.
      if (own.float === 'none') return;
      for (mate = el.previousElementSibling; mate && mate.offsetHeight < 2; mate = mate.previousElementSibling);
      if (!mate) for (mate = el.nextElementSibling; mate && mate.offsetHeight < 2; mate = mate.nextElementSibling);
      if (!mate || mate.offsetWidth + (parseFloat(own.width) || 180) > p.clientWidth + 40) return;
    }
    var left = p.getBoundingClientRect().left, right = left + p.clientWidth - (parseFloat(pc.paddingRight) || 0), edge = null, far = 0, kids = [];
    for (var k of p.children) {
      if (k.offsetHeight < 2 || /absolute|fixed/.test(getComputedStyle(k).position)) continue;
      var r = k.getBoundingClientRect();
      if (mate && k !== mate) { var b = mate.getBoundingClientRect(); if (r.top < b.bottom - 4 && r.bottom > b.top + 4) return; continue; }
      if (edge !== null && Math.abs(r.left - edge) > 5) return;
      edge = r.left; far = Math.max(far, r.right); kids.push(k);
    }
    if (!kids.length || right - far < 180 || edge - left > 80 || kids.some(function (k) { return k.matches('h1') || k.querySelector('h1'); })) return;
    var tall = p.offsetHeight, over = p.scrollWidth, set = [];
    // Inner boxes are often given the same fixed width, so widen those too.
    var grow = function (k, w, n) {
      set.push(k);
      if (n < 5) for (var c of k.children) if (c.offsetHeight > 1 && c.offsetWidth >= w - 24 && !/^(?:IMG|PICTURE|VIDEO|IFRAME|CANVAS|A|H\d|P)$/.test(c.tagName) && getComputedStyle(c).position !== 'absolute') grow(c, c.offsetWidth, n + 1);
    };
    kids.forEach(function (k) { grow(k, k.offsetWidth, 0); });
    set.forEach(function (k) { k.setAttribute(FILL, ''); });
    if (p.scrollWidth > over + 2 || p.offsetHeight > tall * 1.8) set.forEach(function (k) { k.removeAttribute(FILL); });
  };
  // A row of cards beside that column can keep its old fixed card widths. Share the freed space among them.
  var share = function (el) {
    var p = el.parentElement, tries = 0;
    if (!p || p.offsetWidth < 700 || getComputedStyle(el).float === 'none') return;
    for (var row of p.querySelectorAll('ul,ol,div')) {
      if (++tries > 200) return;
      if (row.childElementCount < 2 || row.childElementCount > 8 || row.offsetWidth < 700 || row.closest('[' + MARK + ']')) continue;
      var rc = getComputedStyle(row);
      if (rc.display !== 'flex' || !/^row$/.test(rc.flexDirection) || !/^(?:normal|flex-start|start|left)$/.test(rc.justifyContent)) continue;
      var items = Array.from(row.children).filter(function (k) { return k.offsetHeight > 1; }), box = row.getBoundingClientRect();
      if (items.length < 2 || items[0].hasAttribute(SHARE)) continue;
      var a = items[0].getBoundingClientRect(), z = items[items.length - 1].getBoundingClientRect();
      if (box.right - z.right < 180 || a.left - box.left > 40 || !items.every(function (k) { var r = k.getBoundingClientRect(); return Math.abs(r.width - a.width) < 3 && Math.abs(r.top - a.top) < 3 && r.width > 100 && k.querySelector('a[href]'); })) continue;
      var tall = row.offsetHeight, over = row.scrollWidth, set = [];
      items.forEach(function (k) {
        k.querySelectorAll('*').forEach(function (c) { if (c.offsetWidth >= a.width - 3 && c.offsetHeight > 1 && !/absolute|fixed/.test(getComputedStyle(c).position) && /^(?:IMG|PICTURE|A|DIV|FIGURE)$/.test(c.tagName)) set.push(c); });
      });
      items.forEach(function (k) { k.setAttribute(SHARE, 'item'); });
      set.forEach(function (c) { c.setAttribute(SHARE, 'fit'); });
      if (row.scrollWidth > over + 2 || row.offsetHeight > tall * 1.8) items.concat(set).forEach(function (c) { c.removeAttribute(SHARE); });
    }
  };
  var tightenAll = function () {
    var n = 0;
    roots.forEach(function (_, r) { for (var el of r.querySelectorAll('[' + MARK + ']')) if (n < 400 && el.parentElement && !el.parentElement.closest('[' + MARK + ']')) { n++; tighten(el); widen(el); share(el); } });
  };

  // Space reserved for an ad under an anonymous class name. The box itself is empty and big enough to
  // see, and some attribute on it, inside it, or on the empty boxes around it says what it was for.
  var speaks = function (el) {
    if (el.outerHTML.length > 6000) return false;
    var all = [el].concat(Array.from(el.querySelectorAll('*')));
    for (var e of all) {
      for (var a of e.attributes) {
        if (a.name === 'style' || a.name === 'href' || a.name === 'src' || a.name === MARK) continue;
        if (WORD.test(a.name) || a.value.length < 200 && WORD.test(a.value.replace(/([a-z0-9])([A-Z])/g, '$1-$2').toLowerCase())) return true;
      }
      if (e.localName === 'script' && e.type && !/javascript|module|json/.test(e.type) && /sponsored/i.test(e.textContent)) return true;
    }
    return false;
  };
  var checkReserved = function () {
    var found = [];
    for (var el of doc.querySelectorAll('div,section,aside,li,ins,span,p')) {
      if (el.childElementCount > 2 || el.textContent.length > 4000 || el.hasAttribute(MARK) || el.matches(NEVER)) continue;
      if (el.offsetHeight < 60 || el.offsetWidth < 120 || holds(el, false)) continue;
      found.push(el);
    }
    for (var f of found) {
      if (f.hasAttribute(MARK) || !f.isConnected || f.closest('[' + MARK + ']')) continue;
      var pos = getComputedStyle(f).position;
      if (pos === 'absolute' && f.parentElement && holds(f.parentElement, false)) continue;
      var rail = f.offsetHeight >= 250 && f.offsetWidth <= 420 && /(?:^|[^a-z])(?:rail|sidebar)(?:$|[^a-z])/.test(words(f));
      // Only ad code uses <ins> as a block with nothing in it.
      if (rail || f.localName === 'ins' || speaks(f)) { if (!bait(f)) { hide(f, 'slot'); climb(f); } }
    }
  };

  // Text labels. The word alone is not proof: "Advertisement" goes, and takes an empty box with it.
  // "Sponsored" takes its card only when that card is one item of a list and is not the page's story.
  var targets = function (x) { return Array.from(x.querySelectorAll('a[href]'), function (a) { return a.href.split(/[?#]/)[0]; }); };
  // Is another story next to this one? Then the box around both is a list, not a card.
  var hasNeighbour = function (c) {
    var mine = targets(c);
    return Array.from(c.parentElement ? c.parentElement.children : []).some(function (s) {
      if (s === c || s.localName !== c.localName || !(s.querySelector('img,picture,h2,h3,h4') || s.textContent.trim().length > 30)) return false;
      var t = targets(s); return t.length > 0 && !t.some(function (u) { return mine.indexOf(u) >= 0; });
    });
  };
  var card = function (el) {
    for (var i = 0, p = el, best = null; p && i < 9; i++, p = up(p)) {
      if (best && hasNeighbour(best) || p.matches(NEVER) || p.querySelector('h1') || p.matches('header,footer') && !p.closest('article')) break;
      var a = p.querySelectorAll('a[href]');
      if (a.length > 6 || p.textContent.length > 900) break;
      if (a.length) {
        var sib = p.parentElement ? p.parentElement.children : [], same = 0;
        for (var s of sib) if (s !== p && s.localName === p.localName && s.querySelector('a[href]')) same++;
        if (same) best = p;
      }
    }
    return best;
  };
  // A heading that says "Sponsored" or "Around the web" owns the block of links under it.
  var block = function (el, s) {
    for (var i = 0, p = el; p && i < 8; i++, p = up(p)) {
      if (p.matches(NEVER) || p.matches('article,header,footer') || p.textContent.length > 4000) return null;
      if (p.textContent.trim().slice(0, s.length) !== s) return null;
      if (p.querySelector('h1') && !el.closest('h1')) return null;
      if (p.querySelectorAll('a[href]').length >= 2) return p;
      var n = p.nextElementSibling, q = up(p);
      // Two sections built the same way are separate: an emptied paid one says nothing about the next.
      if (n && n.localName === p.localName && p.classList.length && p.classList[0] === n.classList[0]) {
        if (!p.querySelector('a[href],img,video,iframe,input')) hide(p, 'label');
        return null;
      }
      if (n && q && !q.textContent.trim().startsWith(s) && n.querySelectorAll('a[href]').length >= 2 && !n.querySelector('h1') && !n.matches('article,footer,main') && n.textContent.length < 4000) { hide(p, 'label'); return n; }
    }
    return null;
  };
  var checkText = function (t) {
    var s = t.data; if (s.length > 90) return;
    s = s.trim(); if (s.length < 2) return;
    var el = t.parentElement;
    if (!el || el.closest('[' + MARK + '],nav,footer:not(article footer),[contenteditable],button,select,pre,code')) return;
    if (el.textContent.trim().length > s.length + 24) return;
    if (AD_ONLY.test(s)) { if (!el.closest('a[href]')) { hide(el, 'label'); climb(el); } return; }
    if (PAID.test(s) && !/^ad$/i.test(s) || PAID.test(s) && !el.closest('p,h1')) {
      var c = el.closest('h1,h2,h3,h4,h5,[role="heading"]') ? block(el, s) : card(el);
      if (c) { hide(c, 'sponsored'); climb(c); }
      return;
    }
    if (CHUM.test(s)) {
      for (var i = 0, p = el; p && i < 6; i++, p = up(p)) {
        if (p.matches(NEVER) || p.matches('article,header,footer') || p.querySelector('h1,article p + p')) return;
        var links = p.querySelectorAll('a[href]'), away = 0;
        for (var a of links) if (a.hostname && a.hostname !== location.hostname && !a.hostname.endsWith('.' + env.host)) away++;
        if (links.length >= 2) { if (away * 2 >= links.length) { hide(p, 'widget'); climb(p); } return; }
      }
    }
  };

  // A bar or floating player pinned to the screen that holds nothing but an ad.
  var checkPinned = function () {
    if (!doc.elementsFromPoint || !doc.body) return;
    var w = innerWidth, h = innerHeight, seen = new Set();
    for (var pt of [[w / 2, h - 12], [w / 2, h - 60], [w - 40, h - 40], [40, h - 40], [w / 2, 12]])
      for (var e of doc.elementsFromPoint(pt[0], pt[1])) {
        for (var p = e; p && p !== doc.body; p = up(p)) {
          if (seen.has(p)) break; seen.add(p);
          var pos = getComputedStyle(p).position;
          if (pos !== 'fixed' && pos !== 'sticky') continue;
          if (!p.matches(NEVER) && !p.hasAttribute(MARK) && !holds(p, named(p)) && (named(p) || p.querySelector('[' + MARK + '],iframe,' + CAND))) hide(p, 'pinned');
          break;
        }
      }
  };

  // Give back anything that turned out to hold content.
  var recheckAll = function () {
    roots.forEach(function (_, r) { r.querySelectorAll('[' + MARK + '="slot"],[' + MARK + '="wrap"],[' + MARK + '="pinned"]').forEach(recheck); });
  };
  var recheck = function (el) {
    for (var m = el.closest('[' + MARK + ']'); m; m = up(m) && up(m).closest('[' + MARK + ']')) {
      var why = m.getAttribute(MARK);
      if (why !== 'slot' && why !== 'wrap' && why !== 'pinned') continue;
      if (holds(m, why === 'slot')) { m.removeAttribute(MARK); for (var q = up(m); q; q = up(q)) q.removeAttribute(SLACK); if (m.parentElement) m.parentElement.querySelectorAll('[' + FILL + '],[' + SHARE + ']').forEach(function (f) { f.removeAttribute(FILL); f.removeAttribute(SHARE); }); }
    }
  };

  var scan = function (node) {
    if (!node.isConnected) return;
    if (node.nodeType === 3) { checkText(node); return; }
    if (node.nodeType !== 1 && node.nodeType !== 11) return;
    if (node.nodeType === 1) {
      if (SKIP.test(node.tagName)) return;
      if (node.matches(CAND) || node.matches(VENDOR)) checkNamed(node);
    }
    node.querySelectorAll(CAND + ',' + VENDOR).forEach(checkNamed);
    if (node.nodeType === 1 && node.matches(CHOICES)) checkChoices(node);
    node.querySelectorAll(CHOICES).forEach(checkChoices);
    if (node.localName === 'a') checkPaidLink(node);
    node.querySelectorAll('a[href]').forEach(checkPaidLink);
    var frames = node.querySelectorAll('iframe');
    for (var f of node.localName === 'iframe' ? [node] : frames) if (!f.hasAttribute(MARK) && adFrame(f)) { hide(f, 'frame'); climb(f); }
    var walk = doc.createTreeWalker(node, 4), t;
    while ((t = walk.nextNode())) checkText(t);
  };

  var flush = function () {
    timer = 0; if (env.off()) return;
    var t0 = performance.now(), list = Array.from(queue); queue.clear();
    // Too much changed to follow node by node: look at the whole page, hidden parts included.
    if (list.length > 200) { recheckAll(); list = Array.from(roots.keys(), function (r) { return r === doc ? doc.documentElement : r; }); }
    for (var n of list) {
      try { if (n.nodeType === 1 && n.closest('[' + MARK + ']')) recheck(n); scan(n); } catch (_) {}
    }
    try { checkPinned(); if (settle) { settle = false; recheckAll(); checkReserved(); doc.querySelectorAll(CHOICES).forEach(checkChoices); tightenAll(); } } catch (_) {}
    spent = performance.now() - t0;
    if (queue.size) later();
  };
  // Back off on pages that mutate constantly: never more than about 5% of the main thread.
  var later = function () { if (!timer) timer = setTimeout(flush, Math.min(2000, Math.max(60, spent * 20))); };

  var watch = function (root) {
    if (roots.has(root)) return;
    if (root !== doc) { var st = doc.createElement('style'); st.textContent = HIDE; root.appendChild(st); }
    var mo = new MutationObserver(function (list) {
      for (var m of list) {
        if (m.type === 'attributes') { if (m.target.nodeType === 1) queue.add(m.target); continue; }
        if (m.type === 'characterData') { queue.add(m.target); if (m.target.parentElement) queue.add(m.target.parentElement); continue; }
        for (var n of m.addedNodes) if (n.nodeType === 1 || n.nodeType === 3) queue.add(n);
        if (m.target.nodeType === 1 && m.target.closest('[' + MARK + ']')) queue.add(m.target);
        else if (m.removedNodes.length && m.target.nodeType === 1 && m.target.matches(CAND)) queue.add(m.target);
      }
      if (queue.size) later();
    });
    mo.observe(root, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ['id', 'class', 'src', 'data-ad-slot', 'data-google-query-id'] });
    roots.set(root, mo);
    queue.add(root === doc ? doc.documentElement : root); later();
  };
  var shadows = function (node) { if (node.shadowRoot) watch(node.shadowRoot); };

  var css = function () {
    var st = doc.createElement('style'); st.textContent = HIDE;
    (doc.head || doc.documentElement).appendChild(st);
  };
  var again = function (delays) {
    delays.forEach(function (ms) { setTimeout(function () { settle = true; queue.add(doc.documentElement); later(); }, ms); });
  };
  var begin = function () {
    if (env.off() || !doc.documentElement) return;
    css(); watch(doc); doc.querySelectorAll('*').forEach(shadows);
    // Some pages never fire load: one ad request that hangs is enough. Do not wait for it.
    again([1200, 3500]);
  };
  try {
    var attach = Element.prototype.attachShadow;
    Element.prototype.attachShadow = function () {
      var r = attach.apply(this, arguments);
      if (r.mode === 'open') setTimeout(function () { try { watch(r); } catch (_) {} }, 0);
      return r;
    };
  } catch (_) {}
  // Some ad vendors ship a script tag whose error handler wipes the page when the script is blocked.
  // Swallow that error before the handler sees it. Short handlers are the site's own fallback and still run.
  addEventListener('error', function (e) {
    var t = e.target;
    if (!t || t.localName !== 'script' || !t.src || env.off() || !env.blocked(t.src)) return;
    if (!t.hasAttribute('data-sdk') && (t.getAttribute('onerror') || '').length < 800) return;
    e.stopImmediatePropagation(); t.removeAttribute('onerror'); env.hit(1);
  }, true);
  // Ads load late and on scroll. Look again after the page settles.
  addEventListener('load', function () { again([400, 1500, 4000]); });
  addEventListener('scroll', function () { settle = true; later(); }, { passive: true, capture: true });
  addEventListener('resize', function () { settle = true; later(); });
  addEventListener('pagehide', function () { roots.forEach(function (mo) { mo.disconnect(); }); roots.clear(); clearTimeout(timer); timer = 0; queue.clear(); });
  addEventListener('pageshow', function (e) { if (e.persisted) begin(); });
  if (doc.readyState === 'loading') doc.addEventListener('DOMContentLoaded', begin, { once: true }); else begin();
}
